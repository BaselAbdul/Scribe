#!/bin/bash
# verify-stay-open.sh — proof that a conversation survives the part of a call
# where the user is listening, and is not held open by a playlist.
#
# The failure this exists to catch is specific and was real: on a call where
# the user listens more than they talk, the microphone goes quiet for longer
# than the split gap while everybody else is still speaking, so the
# conversation closed and reopened when the user next said something. One
# meeting became several fragments, and the parts where they were listening —
# most of it — were not recorded at all.
#
# The fix must not become the opposite failure. Holding a conversation open
# whenever system audio is *audible* would keep one running through music, a
# film or a notification sound, and quietly fill the disk with a recording of a
# playlist. So both directions are tested here, and the second matters as much
# as the first.
#
# ## How the two sources are told apart
#
# `say` played out loud reaches the microphone *and* the system-audio tap, which
# would make every assertion below ambiguous. Muting the output separates them:
# measured on this machine, a muted output still delivers the tap full-scale
# audio (systemLevel 0.60) while the microphone drops to its noise floor
# (1.2e-07). Volume is applied downstream of the tap. So:
#
#   * unmuted `say`  -> microphone hears it, and opens a conversation
#   * muted `say`    -> only the tap hears it, and it must hold one open
#   * muted music    -> only the tap hears it, and it must NOT hold one open
#
# The script asserts that separation before relying on it, because if it ever
# stops holding, every result below silently becomes meaningless.
#
# Usage: Scripts/verify-stay-open.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
APP="$REPO_ROOT/Scribe.app"
MUSIC="$REPO_ROOT/build/music.wav"

# Short enough to keep the run under a few minutes, long enough to be well past
# any detector latency. The production default is 25 s; the gap is a setting
# precisely so that it can be driven.
GAP=12
PASS=0; FAIL=0

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check() { if [ "$1" = "1" ]; then ok "$2"; else bad "$2"; fi; }
note() { printf '       %s\n' "$1"; }
send() { printf '%s\n' "$1" >> "$CMD"; sleep 0.6; }
jget() { python3 -c "
import json
try: d=json.load(open('$STATUS'))
except Exception: print(''); raise SystemExit
v=d.get('$1'); print('' if v is None else v)" 2>/dev/null; }

# Long enough to talk over any phase below.
LONG_TEXT=""
i=0
while [ $i -lt 30 ]; do
  LONG_TEXT="$LONG_TEXT Sentence $i, spoken so that the other end of this call is clearly still talking while nobody at this end says anything at all."
  i=$((i+1))
done

BASELINE="$(mktemp)"; AFTER="$(mktemp)"
snapshot_sessions() { ls -d "$SCRIBE_DIR"/*/ 2>/dev/null | sort > "$1"; }
new_sessions() { snapshot_sessions "$AFTER"; comm -13 "$BASELINE" "$AFTER"; }

ORIGINAL_VOLUME="$(osascript -e 'output volume of (get volume settings)' 2>/dev/null || echo 45)"
restore_audio() {
  osascript -e 'set volume without output muted' 2>/dev/null || true
  osascript -e "set volume output volume $ORIGINAL_VOLUME" 2>/dev/null || true
}
drop_temp_files() { rm -f "$BASELINE" "$AFTER"; }
harness_at_end restore_audio
harness_at_end drop_temp_files

mute()   { osascript -e 'set volume with output muted' 2>/dev/null || true; }
unmute() { osascript -e 'set volume without output muted' 2>/dev/null || true
           osascript -e "set volume output volume 45" 2>/dev/null || true; }

# Watches the mode for `seconds`, printing nothing, and reports every distinct
# mode it saw. Asserting on a single reading at the end would miss a
# conversation that closed and reopened in the middle — which is precisely the
# fragmenting failure being tested for.
modes_during() {
  local seconds="$1" seen="" m i=0
  while [ $i -lt $((seconds * 2)) ]; do
    m="$(jget alwaysListeningMode)"
    case " $seen " in *" $m "*) ;; *) seen="$seen $m" ;; esac
    sleep 0.5
    i=$((i+1))
  done
  printf '%s' "$(echo "$seen" | xargs)"
}

say_step "Rendering the music clip"
if [ ! -f "$MUSIC" ]; then
  mkdir -p "$REPO_ROOT/build"
  BIN="$REPO_ROOT/build/make-music-clip"
  swiftc -O -target arm64-apple-macos14.4 "$REPO_ROOT/Scripts/make-music-clip.swift" \
      -o "$BIN" 2>/dev/null || { echo "could not build make-music-clip"; exit 1; }
  "$BIN" "$MUSIC" 120 || { echo "could not render music"; exit 1; }
fi
note "$(basename "$MUSIC") $(du -h "$MUSIC" | awk '{print $1}')"

harness_begin
snapshot_sessions "$BASELINE"
note "$(wc -l < "$BASELINE" | tr -d ' ') sessions already in the store; none will be touched"

harness_set alwaysListeningEnabled 0
harness_set alwaysListeningSplitSilence "$GAP"

harness_kill_app
unmute
harness_launch_app "$APP" "$STATUS" || { bad "the app never answered"; exit 1; }
sleep 2

say_step "Arming"
send "splitsilence=$GAP"
send "alwayslistening=on"
sleep 3
for _ in $(seq 1 30); do [ "$(jget alwaysListeningMode)" = "listening" ] && break; sleep 2; done
check "$([ "$(jget alwaysListeningMode)" = "listening" ] && echo 1 || echo 0)" \
      "armed and listening (got '$(jget alwaysListeningMode)')"

# ---------------------------------------------------------------------------
say_step "1. The microphone opens a conversation"
unmute
say -r 170 "Right, let us get started, I will hand over in a moment." &
SP=$!; harness_track_pid $SP
sleep 7
kill $SP 2>/dev/null; wait $SP 2>/dev/null
M="$(jget alwaysListeningMode)"
check "$([ "$M" = "capturing" ] && echo 1 || echo 0)" "speech opened a conversation (mode=$M)"
note "state=$(jget state) watchRunning=$(jget systemSpeechWatchRunning) watchError=$(jget systemSpeechWatchError)"
check "$([ "$(jget systemSpeechWatchRunning)" = "True" ] && echo 1 || echo 0)" \
      "a speech watch is running over system audio"

# ---------------------------------------------------------------------------
say_step "2. The user goes quiet; the other end keeps talking"
mute
sleep 1
MIC_BEFORE="$(jget micLevel)"
say -r 165 "$LONG_TEXT" &
SP=$!; harness_track_pid $SP
sleep 3
note "with the output muted: micLevel=$(jget micLevel) systemLevel=$(jget systemLevel)"
# The separation the whole test rests on.
SEP="$(python3 -c "
m=float('$(jget micLevel)' or 0); s=float('$(jget systemLevel)' or 0)
print(1 if (s > 0.02 and m < 0.005) else 0)")"
check "$SEP" "the microphone hears nothing while the tap hears the far end"

WATCH="$((GAP * 2 + 6))"
note "watching for ${WATCH}s — more than twice the ${GAP}s gap, with the microphone silent"
SEEN="$(modes_during $WATCH)"
kill $SP 2>/dev/null; wait $SP 2>/dev/null
note "modes seen: $SEEN"
note "far-end speech counted: $(jget alwaysListeningSystemSpeechSeconds)s"
note "speech watch: $(jget systemSpeechDetections) results with text of $(jget systemSpeechResults) total"
check "$([ "$SEEN" = "capturing" ] && echo 1 || echo 0)" \
      "the conversation stayed open the whole time (modes: $SEEN)"
DET="$(jget systemSpeechDetections)"
check "$([ "${DET:-0}" -gt 0 ] 2>/dev/null && echo 1 || echo 0)" \
      "the watch recognised words in the system audio ($DET results with text)"
SS="$(jget alwaysListeningSystemSpeechSeconds)"
check "$(python3 -c "print(1 if float('${SS:-0}') > $GAP else 0)")" \
      "more far-end speech was counted than the gap itself (${SS}s > ${GAP}s)"

# ---------------------------------------------------------------------------
say_step "3. Both go quiet, and it closes"
note "silence on both sources for $((GAP + 14))s"
sleep $((GAP + 14))
M="$(jget alwaysListeningMode)"
check "$([ "$M" = "listening" ] && echo 1 || echo 0)" \
      "the conversation closed once both sources went quiet (mode=$M)"
KEPT="$(jget alwaysListeningConversations)"
check "$([ "${KEPT:-0}" -ge 1 ] 2>/dev/null && echo 1 || echo 0)" \
      "it was kept, not discarded as empty ($KEPT kept)"

# ---------------------------------------------------------------------------
say_step "4. Music alone does not hold a conversation open"
unmute
say -r 170 "One more thing before we finish, then I will stop talking." &
SP=$!; harness_track_pid $SP
sleep 7
kill $SP 2>/dev/null; wait $SP 2>/dev/null
M="$(jget alwaysListeningMode)"
check "$([ "$M" = "capturing" ] && echo 1 || echo 0)" "a second conversation opened (mode=$M)"

mute
sleep 1
DET_BEFORE="$(jget systemSpeechDetections)"
RES_BEFORE="$(jget systemSpeechResults)"
SS_BEFORE="$(jget alwaysListeningSystemSpeechSeconds)"
note "playing music with the output muted — the tap hears it, the room does not"
afplay "$MUSIC" &
MP=$!; harness_track_pid $MP
sleep 3
note "while the music plays: systemLevel=$(jget systemLevel) micLevel=$(jget micLevel)"
MUSIC_AUDIBLE="$(python3 -c "print(1 if float('$(jget systemLevel)' or 0) > 0.02 else 0)")"
check "$MUSIC_AUDIBLE" "the music is actually reaching the tap"

note "watching for $((GAP + 14))s — the conversation should close despite the music"
CLOSED_AT=""
i=0
while [ $i -lt $(((GAP + 14) * 2)) ]; do
  M="$(jget alwaysListeningMode)"
  if [ "$M" = "listening" ]; then CLOSED_AT="$((i / 2))"; break; fi
  sleep 0.5
  i=$((i+1))
done
DET_AFTER="$(jget systemSpeechDetections)"
RES_AFTER="$(jget systemSpeechResults)"
kill $MP 2>/dev/null; wait $MP 2>/dev/null

check "$([ -n "$CLOSED_AT" ] && echo 1 || echo 0)" \
      "music did not hold the conversation open (closed after ${CLOSED_AT:-never}s)"
note "during the music the watch produced $((RES_AFTER - RES_BEFORE)) results, of which $((DET_AFTER - DET_BEFORE)) carried text"
# The honest form of the claim. What matters is that the music did not sustain
# recognised words for a whole gap, not that it could never produce one — sung
# words are words, and this clip is instrumental.
check "$([ "$((DET_AFTER - DET_BEFORE))" -eq 0 ] && echo 1 || echo 0)" \
      "no words were recognised in the music ($((DET_AFTER - DET_BEFORE)) results with text)"

# ---------------------------------------------------------------------------
say_step "Turning it off"
unmute
send "alwayslistening=off"
sleep 3
check "$([ "$(jget alwaysListeningMode)" = "off" ] && echo 1 || echo 0)" "mode is off"
check "$([ "$(jget alwaysListeningMicOpen)" = "False" ] && echo 1 || echo 0)" "the microphone is closed"

say_step "What landed on disk"
NEW="$(new_sessions)"
python3 - "$NEW" <<'PY'
import json, os, sys
dirs = [d for d in sys.argv[1].split('\n') if d.strip()]
total_bytes = total_dur = 0
for d in sorted(dirs):
    meta = os.path.join(d, 'session.json')
    if not os.path.exists(meta): continue
    s = json.load(open(meta))
    tracks = s.get('tracks', [])
    audio = sum(t.get('byteCount', 0) for t in tracks)
    dur = s.get('duration') or 0
    total_bytes += audio; total_dur += dur
    print(f"  {os.path.basename(d.rstrip('/'))}: origin={s.get('origin')} "
          f"{dur:.1f}s {audio} bytes"
          + (f" = {audio/dur*3600/1e6:.1f} MB/hr" if dur else ""))
if total_dur:
    print(f"\n  {total_bytes} bytes over {total_dur:.1f}s "
          f"= {total_bytes/total_dur*3600/1e6:.1f} MB per hour of conversation")
PY

say_step "Cleaning up the sessions this run created"
for d in $NEW; do
  case "$d" in "$SCRIBE_DIR"/*) rm -rf "$d"; note "removed $(basename "${d%/}")" ;; esac
done

printf '\n\033[1m%d passed, %d failed\033[0m\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
