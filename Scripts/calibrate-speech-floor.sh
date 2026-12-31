#!/bin/bash
# calibrate-speech-floor.sh — measure what this microphone actually does.
#
# `AlwaysListeningTuning.absoluteSpeechFloor` is 0.004, inherited from the
# language router's silence gate, where it is documented as calibrated against
# *synthesised* audio whose silence is exactly zero. That warning was carried
# across with the number and then never acted on. This script acts on it.
#
# It measures three things through the real signed app, the real microphone and
# the real room, because this project has been bitten repeatedly by thresholds
# calibrated on synthetic audio:
#
#   A. a quiet room, through the listening gate — the frames that decide
#      whether the mode records the room all day
#   B. speech at a natural distance, through the mixer's level meter
#   C. the same quiet room through the mixer's level meter
#
# A and C measure the same silence down two different code paths, which is the
# control: the listening gate and a running conversation do not use the same
# measurement, and a floor that is right for one and wrong for the other would
# look correct in any test that only exercised one of them.
#
# B and C are taken inside one conversation, back to back, so the speech and
# the silence it has to be told apart from go through an identical path with
# nothing changed between them but the room.
#
# Speech is produced by `say` through this machine's own speakers, roughly
# 40 cm from the built-in microphone. That is a real acoustic path — speaker,
# air, microphone, preamp — rather than a synthesised waveform, which is the
# property that matters here. It is not a human voice, and the report says so.
#
# Usage: Scripts/calibrate-speech-floor.sh [output-volume-percent]

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
GATE="$SCRIBE_DIR/gate.json"
APP="$REPO_ROOT/Scribe.app"

VOLUME="${1:-45}"
QUIET_LISTENING=90      # phase A
SPEECH_SECONDS=35       # phase B
QUIET_CAPTURING=45      # phase C

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
note() { printf '       %s\n' "$1"; }
send() { printf '%s\n' "$1" >> "$CMD"; sleep 0.6; }
jget() { python3 -c "
import json,sys
try: d=json.load(open('$STATUS'))
except Exception: print(''); sys.exit()
v=d.get('$1')
print('' if v is None else v)
" 2>/dev/null; }

BASELINE="$(mktemp)"
AFTER="$(mktemp)"
snapshot_sessions() { ls -d "$SCRIBE_DIR"/*/ 2>/dev/null | sort > "$1"; }
new_sessions() { snapshot_sessions "$AFTER"; comm -13 "$BASELINE" "$AFTER"; }

# The output volume is the user's, so it is put back however this ends.
ORIGINAL_VOLUME="$(osascript -e 'output volume of (get volume settings)' 2>/dev/null || echo 50)"
restore_volume() { osascript -e "set volume output volume $ORIGINAL_VOLUME" 2>/dev/null || true; }
drop_temp_files() { rm -f "$BASELINE" "$AFTER"; }
# The dump is kept, in the repo's build directory rather than in the user's
# recordings folder. Re-deriving a threshold from numbers already measured
# should not mean playing speech at somebody for another four minutes.
keep_gate_dump() {
  mkdir -p "$REPO_ROOT/build"
  [ -f "$GATE" ] && mv "$GATE" "$REPO_ROOT/build/gate-$(date +%Y%m%d-%H%M%S).json"
}
harness_at_end keep_gate_dump
harness_at_end restore_volume
harness_at_end drop_temp_files

harness_begin
snapshot_sessions "$BASELINE"

# A gap long enough that the conversation opened in phase B stays open through
# the silence of phase C. Measuring the two conditions inside one conversation
# is the entire point; letting it split would take phase C down the listening
# path instead and destroy the comparison.
harness_set alwaysListeningEnabled 0
harness_set alwaysListeningSplitSilence 600

harness_kill_app
harness_launch_app "$APP" "$STATUS" || { echo "the app never answered"; exit 1; }
sleep 2

say_step "Environment"
note "input device: $(python3 - <<'PY'
import subprocess
try:
    out = subprocess.run(['system_profiler','SPAudioDataType'],capture_output=True,text=True,timeout=20).stdout
    dev = None
    for block in out.split('\n\n'):
        if 'Input Source' in block or 'Input Channels' in block:
            first = [l.strip().rstrip(':') for l in block.splitlines() if l.strip().endswith(':')]
            if first: dev = first[0]; break
    print(dev or 'unknown')
except Exception:
    print('unknown')
PY
)"
note "output volume set to ${VOLUME}% (was ${ORIGINAL_VOLUME}%)"
osascript -e "set volume output volume $VOLUME" 2>/dev/null || true

say_step "Arming"
send "splitsilence=600"
send "alwayslistening=on"
sleep 3
note "mode=$(jget alwaysListeningMode) micOpen=$(jget alwaysListeningMicOpen)"

# Wait for the gate to settle. Room noise above the absolute floor can open a
# conversation the moment the mode arms — that is itself a finding, and it is
# reported below rather than waited away silently.
OPENED_ON_ARMING=0
for _ in $(seq 1 30); do
  M="$(jget alwaysListeningMode)"
  [ "$M" = "listening" ] && break
  [ "$M" = "capturing" ] && OPENED_ON_ARMING=1
  sleep 2
done
[ "$OPENED_ON_ARMING" = "1" ] && note "NOTE: room noise opened a conversation on arming"

say_step "A. Quiet room, through the listening gate (${QUIET_LISTENING}s)"
note "stay quiet — nothing should be recorded"
sleep "$QUIET_LISTENING"
note "mode=$(jget alwaysListeningMode) noiseFloor=$(jget alwaysListeningNoiseFloor) threshold=$(jget alwaysListeningSpeechThreshold)"

say_step "B. Speech at a natural distance (${SPEECH_SECONDS}s)"
TEXT=""
i=0
while [ $i -lt 12 ]; do
  TEXT="$TEXT Sentence $i. This is ordinary conversational speech, spoken at a natural distance from the microphone, to measure the level it actually produces."
  i=$((i+1))
done
say -r 165 "$TEXT" &
SAY_PID=$!
harness_track_pid $SAY_PID
sleep "$SPEECH_SECONDS"
kill $SAY_PID 2>/dev/null
wait $SAY_PID 2>/dev/null
note "mode=$(jget alwaysListeningMode) state=$(jget state) voiced=$(jget alwaysListeningVoicedSeconds)"

say_step "C. The same quiet room, through the mixer (${QUIET_CAPTURING}s)"
sleep "$QUIET_CAPTURING"
note "mode=$(jget alwaysListeningMode) — still capturing, so C goes down the same path as B"

say_step "Reading the frames back"
rm -f "$GATE"
send "dumpgate=gate"
sleep 2
if [ ! -f "$GATE" ]; then
  echo "no gate dump was written"
  send "alwayslistening=off"
  exit 1
fi

send "alwayslistening=off"
sleep 3

python3 - "$GATE" "$QUIET_LISTENING" <<'PY'
import json, sys, statistics

d = json.load(open(sys.argv[1]))
s = d['samples']
absolute = d['absoluteSpeechFloor']
multiple = d['speechFloorMultiple']

listening = [x for x in s if x['phase'] == 'listening']
capturing = [x for x in s if x['phase'] == 'capturing']

def stats(rows, label):
    if not rows:
        print(f"  {label}: no frames")
        return None
    e = sorted(x['energy'] for x in rows)
    n = len(e)
    def pct(p): return e[min(n-1, int(p*n))]
    print(f"  {label}: {n} frames ({n*0.1:.0f}s)")
    print(f"    min {e[0]:.3e}   p05 {pct(.05):.3e}   median {pct(.5):.3e}")
    print(f"    p95 {pct(.95):.3e}   max {e[-1]:.3e}   mean {statistics.fmean(e):.3e}")
    return e

print()
print("A. QUIET ROOM, listening gate")
quiet_listen = stats(listening, "listening frames")

# Split the capturing phase where the speech stopped: the loudest run is B and
# the tail is C. Found by time rather than assumed, so a `say` that finished
# early does not contaminate the silence measurement.
if capturing:
    t0 = capturing[0]['at']
    loud = [x for x in capturing if x['energy'] > absolute]
    speech_end = max((x['at'] for x in loud), default=t0)
    speech = [x for x in capturing if x['at'] <= speech_end]
    # Two seconds of guard after the last loud frame, for the room to settle.
    tail = [x for x in capturing if x['at'] > speech_end + 2.0]
    print()
    print("B. SPEECH, mixer level meter")
    speech_e = stats(speech, "speech frames")
    print()
    print("C. QUIET ROOM, mixer level meter")
    quiet_cap = stats(tail, "quiet frames")
else:
    speech_e = quiet_cap = None

print()
print("VERDICT")
print(f"  absoluteSpeechFloor as shipped: {absolute:.3e}")
if quiet_listen and quiet_cap:
    worst_quiet = max(quiet_listen[-1], quiet_cap[-1])
    p99_quiet = max(quiet_listen[min(len(quiet_listen)-1,int(.99*len(quiet_listen)))],
                    quiet_cap[min(len(quiet_cap)-1,int(.99*len(quiet_cap)))])
    print(f"  loudest quiet frame seen anywhere: {worst_quiet:.3e}"
          f"  ({absolute/worst_quiet:.0f}x below the floor)")
    print(f"  p99 of quiet frames:               {p99_quiet:.3e}")
if speech_e:
    n = len(speech_e)
    q = speech_e[int(.25*n)]
    med = speech_e[int(.5*n)]
    print(f"  median speech frame:               {med:.3e}"
          f"  ({med/absolute:.1f}x the floor)")
    print(f"  p25 speech frame:                  {q:.3e}"
          f"  ({q/absolute:.1f}x the floor)")
    below = sum(1 for x in speech_e if x < absolute)
    print(f"  speech frames below the floor:     {below}/{n} ({100*below/n:.1f}%)")
    print("    (a large share is expected and correct: speech has gaps between"
          " words, and the onset rule needs only 0.3 s of consecutive frames"
          " over the bar)")
if quiet_listen and speech_e:
    print(f"  adaptive floor would set the bar at {multiple}x the measured floor;"
          f" the absolute floor wins whenever the room is below"
          f" {absolute/multiple:.3e}")

# The decisive statistic, and the one percentiles cannot give.
#
# A conversation is not opened by a loud frame; it is opened by 0.3 s of
# *consecutive* frames over the bar, and it is not kept alive by an average but
# by never going a whole split gap without one. So what a candidate floor has to
# be judged on is runs, not levels: the longest run of quiet frames above it
# (which is what would open a recording of an empty room) against the longest
# run of speech frames above it (which is what opens a real conversation).
print()
print("RUN LENGTHS AGAINST CANDIDATE FLOORS")
print("  onset needs 0.3 s — three consecutive frames — over the bar.")
print()
print(f"  {'floor':>10}  {'quiet:over':>10} {'longest':>8}  {'speech:over':>11} {'longest':>8}  {'opens?':>7}")

def runs(rows, bar):
    """(frames over the bar, longest consecutive run in seconds)"""
    over = longest = current = 0
    for x in rows:
        if x['energy'] >= bar:
            over += 1
            current += 1
            longest = max(longest, current)
        else:
            current = 0
    return over, longest * 0.1

quiet_rows = (listening or []) + (tail if capturing else [])
speech_rows = speech if capturing else []

for bar in [5e-4, 1e-3, 2e-3, 3e-3, 4e-3, 6e-3, 8e-3, 1.2e-2]:
    qo, ql = runs(quiet_rows, bar)
    so, sl = runs(speech_rows, bar)
    # A floor is safe if quiet never sustains the onset and speech comfortably
    # does.
    verdict = "FALSE" if ql >= 0.3 else ("deaf" if sl < 0.3 else "ok")
    mark = " <- shipped" if abs(bar - absolute) < 1e-9 else ""
    print(f"  {bar:10.1e}  {qo:10d} {ql:7.1f}s  {so:11d} {sl:7.1f}s  {verdict:>7}{mark}")

print()
print("  FALSE = a stretch of quiet long enough to open a conversation")
print("  deaf  = no stretch of speech long enough to open one")
PY

say_step "Cleaning up what this run recorded"
NEW="$(new_sessions)"
for dir in $NEW; do
  case "$dir" in
    "$SCRIBE_DIR"/*) rm -rf "$dir"; note "removed $(basename "${dir%/}")" ;;
  esac
done
[ -z "$NEW" ] && note "no sessions were created"
true
