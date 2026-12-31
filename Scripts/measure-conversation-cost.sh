#!/bin/bash
# measure-conversation-cost.sh — what an hour of conversation actually costs.
#
# The 46–52 MB/hour figure this mode was sized against came from test sessions
# of fifteen to twenty seconds. That is the wrong material for the question now
# that a conversation correctly stays open through the parts of a call where
# the user is listening: a real one runs for minutes or hours, and a container's
# fixed overhead amortises over its length, so a short session overstates the
# rate. Retention was sized against that rate, so the rate is worth re-deriving
# rather than assuming.
#
# It measures three things over one long conversation held open by far-end
# speech, which is exactly the shape the change produces:
#
#   * bytes per hour of conversation, from the tracks actually written
#   * CPU while merely listening, which is the cost paid all day
#   * CPU while capturing, which is the cost the recogniser adds
#
# and then projects the retention footprint against the free space there
# actually is.
#
# Usage: Scripts/measure-conversation-cost.sh [conversation-seconds]

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
APP="$REPO_ROOT/Scribe.app"

TALK_SECONDS="${1:-300}"
GAP=20
IDLE_SAMPLE=30

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
note() { printf '       %s\n' "$1"; }
send() { printf '%s\n' "$1" >> "$CMD"; sleep 0.6; }
jget() { python3 -c "
import json
try: d=json.load(open('$STATUS'))
except Exception: print(''); raise SystemExit
v=d.get('$1'); print('' if v is None else v)" 2>/dev/null; }

BASELINE="$(mktemp)"; AFTER="$(mktemp)"; CPULOG="$(mktemp)"
snapshot_sessions() { ls -d "$SCRIBE_DIR"/*/ 2>/dev/null | sort > "$1"; }
new_sessions() { snapshot_sessions "$AFTER"; comm -13 "$BASELINE" "$AFTER"; }

ORIGINAL_VOLUME="$(osascript -e 'output volume of (get volume settings)' 2>/dev/null || echo 45)"
restore_audio() {
  osascript -e 'set volume without output muted' 2>/dev/null || true
  osascript -e "set volume output volume $ORIGINAL_VOLUME" 2>/dev/null || true
}
drop_temp_files() { rm -f "$BASELINE" "$AFTER" "$CPULOG"; }
harness_at_end restore_audio
harness_at_end drop_temp_files

mute()   { osascript -e 'set volume with output muted' 2>/dev/null || true; }
unmute() { osascript -e 'set volume without output muted' 2>/dev/null || true
           osascript -e "set volume output volume 45" 2>/dev/null || true; }

app_pid() { pgrep -f "Scribe.app/Contents/MacOS/Scribe" | head -1; }

# Mean and peak CPU over `seconds`, sampled once a second.
sample_cpu() {
  local seconds="$1" label="$2" pid i=0
  pid="$(app_pid)"
  [ -z "$pid" ] && { note "no app to sample"; return; }
  : > "$CPULOG"
  while [ $i -lt "$seconds" ]; do
    ps -o %cpu= -p "$pid" 2>/dev/null | tr -d ' ' >> "$CPULOG"
    sleep 1
    i=$((i+1))
  done
  python3 - "$label" <<'PY'
import sys, statistics, os
vals=[float(l) for l in open(os.environ['CPULOG']) if l.strip()]
if vals:
    print(f"       {sys.argv[1]}: mean {statistics.fmean(vals):.1f}%  "
          f"median {statistics.median(vals):.1f}%  peak {max(vals):.1f}%  "
          f"({len(vals)} samples)")
PY
}
export CPULOG

harness_begin
snapshot_sessions "$BASELINE"
note "$(wc -l < "$BASELINE" | tr -d ' ') sessions already in the store; none will be touched"

harness_set alwaysListeningEnabled 0
harness_set alwaysListeningSplitSilence "$GAP"

harness_kill_app
unmute
harness_launch_app "$APP" "$STATUS" || { echo "the app never answered"; exit 1; }
sleep 2
send "splitsilence=$GAP"
send "alwayslistening=on"
sleep 3
for _ in $(seq 1 30); do [ "$(jget alwaysListeningMode)" = "listening" ] && break; sleep 2; done
note "mode=$(jget alwaysListeningMode)"

say_step "Cost of doing nothing (${IDLE_SAMPLE}s armed and listening)"
BEFORE_KB="$(du -sk "$SCRIBE_DIR" | awk '{print $1}')"
sample_cpu "$IDLE_SAMPLE" "listening"
AFTER_KB="$(du -sk "$SCRIBE_DIR" | awk '{print $1}')"
note "store grew $((AFTER_KB - BEFORE_KB)) KB while listening"

say_step "One long conversation (${TALK_SECONDS}s), held open by the far end"
unmute
say -r 170 "Right, shall we begin. I will hand over now and let you talk." &
SP=$!; harness_track_pid $SP
sleep 7
kill $SP 2>/dev/null; wait $SP 2>/dev/null
note "mode=$(jget alwaysListeningMode) — a conversation is open"

mute
sleep 1
# The far end, talking continuously with the microphone silent. Relaunched in a
# loop rather than given one enormous string, so `say` is never asked to
# synthesise more than it comfortably can in one go.
(
  while true; do
    say -r 165 "This is the other end of the call speaking continuously. The person recording is listening rather than talking, which is the case this whole change exists for. Their microphone is silent throughout, and the conversation must stay open anyway." 2>/dev/null || break
  done
) &
TALKER=$!; harness_track_pid $TALKER

CPU_SECONDS=$((TALK_SECONDS > 120 ? 120 : TALK_SECONDS))
sample_cpu "$CPU_SECONDS" "capturing"
sleep $((TALK_SECONDS - CPU_SECONDS))

MODE="$(jget alwaysListeningMode)"
note "after ${TALK_SECONDS}s: mode=$MODE mediaElapsed=$(jget mediaElapsed)s"
note "far-end speech counted: $(jget alwaysListeningSystemSpeechSeconds)s"
note "voiced: $(jget alwaysListeningVoicedSeconds)s"

say_step "Letting it close"
kill "$TALKER" 2>/dev/null
pkill -P "$TALKER" 2>/dev/null
pkill -f "^say -r 165" 2>/dev/null
wait "$TALKER" 2>/dev/null
sleep $((GAP + 20))
note "mode=$(jget alwaysListeningMode) kept=$(jget alwaysListeningConversations)"

unmute
send "alwayslistening=off"
sleep 3

say_step "What it cost"
NEW="$(new_sessions)"
python3 - "$NEW" <<'PY'
import json, os, sys, shutil
dirs = [d for d in sys.argv[1].split('\n') if d.strip()]
rows = []
for d in sorted(dirs):
    meta = os.path.join(d, 'session.json')
    if not os.path.exists(meta): continue
    s = json.load(open(meta))
    tracks = s.get('tracks', [])
    audio = sum(t.get('byteCount', 0) for t in tracks)
    onDisk = sum(os.path.getsize(os.path.join(dp, f))
                 for dp, _, fs in os.walk(d) for f in fs)
    dur = s.get('duration') or 0
    rows.append((os.path.basename(d.rstrip('/')), dur, audio, onDisk,
                 [t.get('source') for t in tracks]))

print()
for sid, dur, audio, onDisk, names in rows:
    print(f"  {sid}")
    print(f"    {dur:.1f}s  tracks={names}")
    print(f"    audio {audio} B, whole folder {onDisk} B")
    if dur:
        print(f"    {audio/dur*3600/1e6:.1f} MB/hr of audio, "
              f"{onDisk/dur*3600/1e6:.1f} MB/hr on disk")

longest = max(rows, key=lambda r: r[1], default=None)
if longest and longest[1] > 0:
    sid, dur, audio, onDisk, _ = longest
    rate = onDisk / dur * 3600 / 1e6
    print()
    print(f"  LONGEST CONVERSATION: {dur:.0f}s at {rate:.1f} MB per hour on disk")
    free = shutil.disk_usage(os.path.expanduser('~')).free
    print(f"  free space now: {free/1e9:.1f} GB")
    print()
    print("  RETENTION FOOTPRINT at 10 days")
    print(f"  {'hours of conversation/day':>26}  {'steady-state footprint':>22}")
    for hours in (1, 2, 4, 6, 8):
        gb = rate * hours * 10 / 1000
        print(f"  {hours:>26}  {gb:>19.2f} GB")
    print()
    print("  The reserve is 5 GB, so the mode stops recording before free space")
    print("  drops below it — the footprint only has to fit in what is left.")
PY

say_step "Cleaning up"
for d in $NEW; do
  case "$d" in "$SCRIBE_DIR"/*) rm -rf "$d"; note "removed $(basename "${d%/}")" ;; esac
done
true
