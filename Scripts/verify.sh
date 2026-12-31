#!/bin/bash
# verify.sh — end-to-end proof that Scribe actually records.
#
# Drives a real signed .app launched through LaunchServices via the file
# control channel, plays a known test tone through the system output while
# recording, exercises pause/resume across several segment boundaries, then
# analyses the resulting files.
#
# Asserts, rather than assumes:
#   * the mixed .m4a exists, is not silent, and has the expected duration
#   * mic and system audio each produced their own non-silent track
#   * the system-audio track contains the exact test-tone frequency
#   * media duration excludes paused time while wall-clock time includes it
#   * more than two segments were stitched together
#
# Usage: Scripts/verify.sh [record_seconds]

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
MARKER="$SCRIBE_DIR/.enable-remote-control"
TONE=/tmp/scribe-test-tone.wav
TONE_HZ=1000
SEGMENT=10
BUILD=/tmp/scribe-verify
PASS=0; FAIL=0

mkdir -p "$SCRIBE_DIR" "$BUILD"

# One trap, installed before anything is touched, that restores the control-channel
# marker and every settings key this script changes — on success, on a failed
# assertion, and on Ctrl-C.
# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check() { if [ "$1" = "1" ]; then ok "$2"; else bad "$2"; fi; }

jsonval() { python3 -c "import json,sys;d=json.load(open('$1'));v=d$2;print('' if v is None else v)" 2>/dev/null; }
# Append, never truncate: the channel polls every 250 ms, so two commands
# issued back-to-back with `>` would lose the first one.
send() { printf '%s\n' "$1" >> "$CMD"; sleep 0.6; }
state() { jsonval "$STATUS" "['state']"; }

wait_for_state() {
  local want="$1" limit="${2:-30}" i=0
  while [ $i -lt $((limit * 4)) ]; do
    [ "$(state)" = "$want" ] && return 0
    sleep 0.25; i=$((i+1))
  done
  return 1
}

# ---------------------------------------------------------------- build tools
say_step "Building verification tools"
swiftc -O -target arm64-apple-macos14.4 Scripts/analyze-audio.swift -o "$BUILD/analyze-audio" 2>&1 | grep error: && exit 1
swiftc -O -target arm64-apple-macos14.4 Scripts/make-test-tone.swift -o "$BUILD/make-test-tone" 2>&1 | grep error: && exit 1
"$BUILD/make-test-tone" "$TONE" 400 "$TONE_HZ" 0.5

# ------------------------------------------------------------- build & launch
say_step "Building and signing Scribe.app"
harness_begin
rm -f "$STATUS" "$CMD"
LAUNCH=0 Scripts/bundle.sh || exit 1

say_step "Launching via LaunchServices (open)"
# `open` on an already-running app just activates the existing instance, so a
# stale process would silently keep serving the previous build. Kill first.
if pkill -f "Scribe.app/Contents/MacOS/Scribe"; then
  echo "  (terminated a previously running instance)"
  sleep 2
fi
rm -f "$STATUS" "$CMD"
# Outside the timed window on purpose: the scan below is the network's latency,
# not the app's, and leaving it inside made the "ready in under 5s" assertion
# fail whenever Apple's notarisation endpoint was slow.
harness_prewarm_gatekeeper "$REPO_ROOT/Scribe.app"
LAUNCH_START=$(date +%s)
open "$REPO_ROOT/Scribe.app"
if wait_for_state idle 180; then
  LAUNCH_MS=$(( $(date +%s) - LAUNCH_START ))
  ok "app launched and control channel is live (${LAUNCH_MS}s to ready)"
  check "$(python3 -c "print(1 if $LAUNCH_MS <= 5 else 0)")" \
        "app became ready in under 5s (took ${LAUNCH_MS}s)"
else
  bad "app never reported status — see /tmp and Console"
  exit 1
fi

# ------------------------------------------------------------------- configure
say_step "Configuring for the test"
harness_set segmentDuration 300
harness_set autoStopAfter 0
harness_set micEnabled 1
harness_set systemAudioEnabled 1
send "segment=$SEGMENT"
send "timer=off"
# Both sources explicitly on rather than assumed. Settings persist in
# UserDefaults across launches, so a previous run of another script that turned
# the microphone off would otherwise make this suite fail on a missing
# microphone track that nothing in this file ever asked for.
send "mic=on"
send "system=on"
sleep 1
ACTUAL_SEG=$(jsonval "$STATUS" "['segmentDuration']")
check "$(python3 -c "print(1 if abs($ACTUAL_SEG - $SEGMENT) < 0.1 else 0)")" \
      "segment length applied (${ACTUAL_SEG}s)"

# --------------------------------------------------------------------- record
RECORD_A="${1:-14}"   # before pause
PAUSE_FOR=5
RECORD_B=22           # after resume

say_step "Recording with tone playing (${RECORD_A}s, pause ${PAUSE_FOR}s, ${RECORD_B}s)"
afplay "$TONE" &
TONE_PID=$!
# Tracked, not given its own trap: `trap ... EXIT` here would replace the
# harness's and with it the marker and settings restore.
harness_track_pid "$TONE_PID"

send start
if wait_for_state recording 15; then ok "state -> recording"; else bad "did not start"; fi
sleep "$RECORD_A"

MEDIA_BEFORE=$(jsonval "$STATUS" "['mediaElapsed']")
send pause
if wait_for_state paused 10; then ok "state -> paused"; else bad "did not pause"; fi
sleep "$PAUSE_FOR"
MEDIA_AFTER_PAUSE=$(jsonval "$STATUS" "['mediaElapsed']")

# The whole point of tracking two clocks: media time must not advance while paused.
FROZE=$(python3 -c "print(1 if abs($MEDIA_AFTER_PAUSE - $MEDIA_BEFORE) < 1.0 else 0)")
check "$FROZE" "media clock froze while paused (${MEDIA_BEFORE}s -> ${MEDIA_AFTER_PAUSE}s)"

send resume
if wait_for_state recording 10; then ok "state -> recording (resumed)"; else bad "did not resume"; fi
sleep "$RECORD_B"

MIC_CB=$(jsonval "$STATUS" "['micCallbacks']")
TAP_CB=$(jsonval "$STATUS" "['systemTapCallbacks']")
MEDIA_FINAL=$(jsonval "$STATUS" "['mediaElapsed']")
WALL_FINAL=$(jsonval "$STATUS" "['wallElapsed']")
SESSION_ID=$(jsonval "$STATUS" "['sessionID']")
ERR=$(jsonval "$STATUS" "['lastError']")

send stop
if wait_for_state idle 60; then ok "state -> idle (stop finalised)"; else bad "stop never completed"; fi
kill $TONE_PID 2>/dev/null

# ------------------------------------------------------------------- assertions
say_step "Runtime counters"
echo "  mic callbacks       : $MIC_CB"
echo "  system tap callbacks: $TAP_CB"
echo "  media elapsed       : $MEDIA_FINAL s"
echo "  wall elapsed        : $WALL_FINAL s"
echo "  session             : $SESSION_ID"
[ -n "$ERR" ] && echo "  engine lastError    : $ERR"

check "$(python3 -c "print(1 if $MIC_CB > 0 else 0)")" "microphone delivered callbacks"
check "$(python3 -c "print(1 if $TAP_CB > 0 else 0)")" "system tap delivered callbacks"
# Wall clock must exceed media time by roughly the pause length.
GAP=$(python3 -c "print(round($WALL_FINAL - $MEDIA_FINAL, 2))")
check "$(python3 -c "print(1 if $GAP > $PAUSE_FOR - 2 else 0)")" \
      "wall clock exceeds media clock by the pause (${GAP}s vs ${PAUSE_FOR}s paused)"

SESSION_DIR="$SCRIBE_DIR/$SESSION_ID"
say_step "Session contents: $SESSION_DIR"
ls -la "$SESSION_DIR" 2>/dev/null | sed 's/^/  /'

if [ -f "$SESSION_DIR/session.json" ]; then
  python3 - "$SESSION_DIR/session.json" <<'PY' | sed 's/^/  /'
import json,sys
d=json.load(open(sys.argv[1]))
print("duration      :", round(d.get("duration",0),3))
print("pauseCount    :", d.get("pauseCount"))
print("stopReason    :", d.get("stopReasonDescription"))
print("timeline spans:", len(d.get("timeline",{}).get("spans",[])))
for t in d.get("tracks",[]):
    print(f"track {t['source']:<12} {t['fileName']:<20} "
          f"{t['duration']:.2f}s  {t['channelCount']}ch  "
          f"{t['byteCount']}B  segments={t['segmentCount']}")
PY
  SEGMENTS=$(python3 -c "
import json;d=json.load(open('$SESSION_DIR/session.json'))
print(max([t['segmentCount'] for t in d.get('tracks',[])] or [0]))")
  SPANS=$(python3 -c "
import json;d=json.load(open('$SESSION_DIR/session.json'))
print(len(d.get('timeline',{}).get('spans',[])))")
  check "$(python3 -c "print(1 if $SEGMENTS >= 3 else 0)")" \
        "concatenated $SEGMENTS segments (>=3 means 2+ boundaries crossed)"
  check "$(python3 -c "print(1 if $SPANS == 2 else 0)")" \
        "timeline recorded $SPANS spans (pause split the recording)"
else
  bad "session.json missing"
fi

say_step "Audio analysis"
MIXED="$SESSION_DIR/mixed.m4a"
MIC="$SESSION_DIR/microphone.m4a"
SYS="$SESSION_DIR/systemAudio.m4a"

for f in "$MIXED" "$MIC" "$SYS"; do
  if [ -f "$f" ]; then ok "$(basename "$f") exists"; else bad "$(basename "$f") missing"; fi
done

"$BUILD/analyze-audio" "$MIXED" "$MIC" "$SYS" 2>&1 | sed 's/^/  /'

# The mixed file must be as long as the media clock, not the wall clock: that is
# the observable difference between handling pause correctly and not.
if [ -f "$MIXED" ]; then
  DUR=$("$BUILD/analyze-audio" "$MIXED" | awk '/duration/ {print $3}')
  check "$(python3 -c "print(1 if abs($DUR - $MEDIA_FINAL) < 3 else 0)")" \
        "mixed duration ${DUR}s matches media clock ${MEDIA_FINAL}s (not wall ${WALL_FINAL}s)"
  SIL=$("$BUILD/analyze-audio" "$MIXED" | awk '/silence/ {print $3}' | tr -d '%')
  check "$(python3 -c "print(1 if $SIL < 90 else 0)")" "mixed track is not silent (${SIL}% silent)"
fi

# The system track must contain the exact tone we played.
if [ -f "$SYS" ]; then
  HZ=$("$BUILD/analyze-audio" "$SYS" | awk '/ch0 RMS/ {print $(NF-1)}')
  check "$(python3 -c "print(1 if abs($HZ - $TONE_HZ) < 25 else 0)")" \
        "system-audio track dominant frequency ${HZ} Hz matches the ${TONE_HZ} Hz test tone"
fi

if [ -f "$MIC" ]; then
  SILM=$("$BUILD/analyze-audio" "$MIC" | awk '/silence/ {print $3}' | tr -d '%')
  check "$(python3 -c "print(1 if $SILM < 95 else 0)")" "microphone track is not silent (${SILM}% silent)"
fi

say_step "Result"
echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
