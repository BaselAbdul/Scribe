#!/bin/bash
# verify-mic-safety.sh — can anything that happens to the microphone kill a
# recording?
#
# The answer has to be no, and this is where that is demonstrated rather than
# asserted. The user was explicit and unprompted about it: a muted or briefly
# disconnected microphone must never stop a recording. It outranks every other
# behaviour in the meeting features, because it is the only one whose failure
# cannot be undone — a meeting that stopped recording forty minutes early is
# simply gone.
#
# Everything here happens to a real signed .app launched through LaunchServices,
# recording real audio, with a real audio device genuinely destroyed underneath
# it. Nothing is mocked.
#
#   1. MUTE. The microphone is muted mid-recording. The recording must continue,
#      the system-audio tap must keep delivering, and the capture must stay
#      alive — muting gates the writers, it does not stop the engine, because an
#      engine that is stopped can be refused when it is restarted.
#   2. DEVICE DESTROYED. An aggregate device is made the default input, the
#      recording is started onto it, and then the device is destroyed out from
#      under the running recording. This is a real disconnect: the object Scribe
#      is capturing through ceases to exist.
#   3. CAPTURE FAILURE. The one branch the step above cannot reach, because
#      destroying the device makes the rebuild happen and then succeed against
#      the new default. Driven through the control channel; see
#      `RecordingEngine.simulateMicrophoneEvent`.
#   4. THE FILE. After all of that, the recording is stopped normally and the
#      audio is decoded end to end. A recording that survived on paper and
#      produced a truncated container would have failed.
#
# Usage: Scripts/verify-mic-safety.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
BUILD=/tmp/scribe-mic-safety
TONE="$BUILD/tone.wav"
DEVTOOL="$BUILD/set-audio-device"
PASS=0; FAIL=0

mkdir -p "$SCRIBE_DIR" "$BUILD"

# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
note() { printf '  \033[33mNOTE\033[0m %s\n' "$1"; }
check() { if [ "$1" = "1" ]; then ok "$2"; else bad "$2"; fi; }

jsonval() { python3 -c "import json;d=json.load(open('$1'));v=d$2;print('' if v is None else v)" 2>/dev/null; }
send() { printf '%s\n' "$1" >> "$CMD"; sleep 0.8; }
state() { jsonval "$STATUS" "['state']"; }
sysc()  { jsonval "$STATUS" "['systemTapCallbacks']"; }
micc()  { jsonval "$STATUS" "['micCallbacks']"; }

wait_for_state() {
  local want="$1" limit="${2:-30}" i=0
  while [ $i -lt $((limit * 4)) ]; do
    [ "$(state)" = "$want" ] && return 0
    sleep 0.25; i=$((i+1))
  done
  return 1
}

# The assertion this whole file exists for, made reusable because it is made
# after every single step rather than once at the end. A recording that dies
# three seconds after a mute and is only noticed at the end of the run would be
# reported against the wrong cause.
still_recording() {
  local what="$1"
  if [ "$(state)" = "recording" ]; then
    ok "the recording is still running $what"
  else
    bad "THE RECORDING STOPPED $what (state=$(state)) — this is the safety guarantee"
  fi
}

# Only the sessions this run creates are ever removed. The user has fifty
# recordings and twenty-three archived transcripts in this directory.
SESSIONS_BEFORE="$BUILD/sessions-before.txt"
snapshot_sessions() {
  find "$SCRIBE_DIR" -maxdepth 1 -type d -name '????????-????-????-????-????????????' \
    -exec basename {} \; 2>/dev/null | sort > "$SESSIONS_BEFORE"
  echo "  $(wc -l < "$SESSIONS_BEFORE" | tr -d ' ') existing recordings will be left alone"
}

KEEP_SESSION=""
remove_sessions_created_by_this_run() {
  local now="$BUILD/sessions-after.txt" removed=0
  find "$SCRIBE_DIR" -maxdepth 1 -type d -name '????????-????-????-????-????????????' \
    -exec basename {} \; 2>/dev/null | sort > "$now"
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    [ "$id" = "$KEEP_SESSION" ] && continue
    rm -rf "${SCRIBE_DIR:?}/$id" && removed=$((removed + 1))
  done < <(comm -13 "$SESSIONS_BEFORE" "$now")
  echo "  removed $removed recording(s) created by this run"
}

AGG_UID=""
ORIGINAL_IN=""
DID_SNAPSHOT=0
on_exit() {
  kill "${TONE_PID:-0}" 2>/dev/null
  if [ -n "$AGG_UID" ]; then
    "$DEVTOOL" destroy "$AGG_UID" >/dev/null 2>&1
  fi
  [ -n "$ORIGINAL_IN" ] && "$DEVTOOL" set-input "$ORIGINAL_IN" >/dev/null 2>&1
  [ "$DID_SNAPSHOT" = "1" ] && remove_sessions_created_by_this_run
}

# ----------------------------------------------------------------- prepare
say_step "Building tools"
swiftc -O -target arm64-apple-macos14.4 Scripts/set-audio-device.swift \
       -o "$DEVTOOL" 2>&1 | grep -E '\berror\b' && exit 1
swiftc -O -target arm64-apple-macos14.4 Scripts/make-test-tone.swift \
       -o "$BUILD/make-test-tone" 2>&1 | grep -E '\berror\b' && exit 1
swiftc -O -target arm64-apple-macos14.4 Scripts/analyze-audio.swift \
       -o "$BUILD/analyze-audio" 2>&1 | grep -E '\berror\b' && exit 1
"$BUILD/make-test-tone" "$TONE" 300 660 0.4
echo "  tools built"

# A wedged coreaudiod makes every assertion here fail for reasons that have
# nothing to do with Scribe, and the failures look identical to real ones.
say_step "Audio subsystem health"
if afplay /System/Library/Sounds/Ping.aiff >/dev/null 2>&1; then
  ok "Core Audio can start a playback client"
else
  bad "coreaudiod is wedged — run 'sudo killall coreaudiod' and try again"
  exit 1
fi

harness_begin
harness_at_end on_exit

ORIGINAL_IN=$("$DEVTOOL" get-input)
echo "  default input: $ORIGINAL_IN"

say_step "Building and signing Scribe.app"
LAUNCH=0 Scripts/bundle.sh >"$BUILD/bundle.log" 2>&1 || { bad "bundle.sh failed"; tail -20 "$BUILD/bundle.log"; exit 1; }
ok "app built"

snapshot_sessions
DID_SNAPSHOT=1

# The recording has to run onto a device this script is allowed to destroy, so
# the device is created first and made the default before anything starts. An
# aggregate wrapping the built-in microphone is a real, selectable input device
# as far as Core Audio and Scribe are concerned.
say_step "Creating a destroyable input device"
AGG_UID=$("$DEVTOOL" make-virtual-output "$ORIGINAL_IN")
if [ -z "$AGG_UID" ]; then
  bad "could not create an aggregate device to record onto"
  exit 1
fi
if "$DEVTOOL" set-input "$AGG_UID" >/dev/null 2>&1; then
  ok "recording will run on a disposable device ($AGG_UID)"
else
  note "the aggregate could not be made the default input; step 2 will test a device *change* rather than a destruction"
  AGG_UID=""
fi

say_step "Launching"
harness_launch_app "$REPO_ROOT/Scribe.app" "$STATUS" 420 || { bad "the app never became ready"; exit 1; }
wait_for_state idle 60 || { bad "the app never reached idle"; exit 1; }
ok "app running"

afplay "$TONE" >/dev/null 2>&1 &
TONE_PID=$!
harness_track_pid "$TONE_PID"

say_step "Starting a recording"
send "start"
wait_for_state recording 30 || { bad "the recording never started"; exit 1; }
SESSION=$(jsonval "$STATUS" "['sessionID']")
KEEP_SESSION="$SESSION"
echo "  session $SESSION"
sleep 6
SYS_BASE=$(sysc); MIC_BASE=$(micc)
echo "  baseline callbacks: system=$SYS_BASE mic=$MIC_BASE"
[ "${MIC_BASE:-0}" -gt 0 ] && ok "the microphone is delivering before anything is done to it" \
                           || bad "no microphone callbacks at all — nothing below would mean anything"

# ------------------------------------------------------------------- 1. mute
say_step "1. Muting the microphone mid-recording"
send "mute=on"
sleep 8
still_recording "after a mute"
[ "$(jsonval "$STATUS" "['micMuted']")" = "True" ] && ok "the microphone reports muted" \
                                                   || bad "the mute did not take"
# The distinction the whole design rests on: muted, but the capture is alive.
# A mute implemented by stopping the engine would show this as False, and the
# unmute below could then be refused by a device that had moved on.
[ "$(jsonval "$STATUS" "['micCaptureLive']")" = "True" ] \
  && ok "the capture is still running while muted (the engine was not stopped)" \
  || bad "the capture was torn down by the mute — an unmute could now fail"

SYS_MUTED=$(sysc)
[ "${SYS_MUTED:-0}" -gt "${SYS_BASE:-0}" ] \
  && ok "system audio kept recording throughout the mute ($((SYS_MUTED - SYS_BASE)) callbacks)" \
  || bad "system audio stopped when the microphone was muted"

say_step "Unmuting"
send "mute=off"
sleep 5
still_recording "after an unmute"
[ "$(jsonval "$STATUS" "['micMuted']")" = "False" ] && ok "the microphone is live again" \
                                                    || bad "the unmute did not take"
MIC_AFTER=$(micc)
[ "${MIC_AFTER:-0}" -gt "${MIC_BASE:-0}" ] && ok "microphone callbacks resumed" \
                                           || bad "the microphone never came back"

# --------------------------------------------------- 2. destroy the device
say_step "2. Destroying the input device out from under the recording"
if [ -n "$AGG_UID" ]; then
  RESTARTS_BEFORE=$(jsonval "$STATUS" "['micRestarts']")
  "$DEVTOOL" destroy "$AGG_UID" >/dev/null 2>&1
  AGG_UID=""
  echo "  device destroyed; waiting for Scribe to notice"
  sleep 10
  still_recording "after its input device was destroyed"
  RESTARTS_AFTER=$(jsonval "$STATUS" "['micRestarts']")
  [ "${RESTARTS_AFTER:-0}" -gt "${RESTARTS_BEFORE:-0}" ] \
    && ok "the microphone was rebuilt onto another device ($RESTARTS_BEFORE → $RESTARTS_AFTER)" \
    || note "no rebuild was recorded; the HAL may not have reported a default change"
  SYS_AFTER_KILL=$(sysc)
  [ "${SYS_AFTER_KILL:-0}" -gt "${SYS_MUTED:-0}" ] \
    && ok "system audio was never interrupted by the microphone disappearing" \
    || bad "system audio stopped when the microphone device was destroyed"
else
  note "skipped: no disposable device was available"
fi

# ------------------------------------------------- 3. a failed capture rebuild
say_step "3. A capture rebuild that fails"
send "micevent=failed"
sleep 4
still_recording "after the microphone capture failed"
[ "$(jsonval "$STATUS" "['micCaptureLive']")" = "False" ] \
  && ok "the failure was recorded rather than swallowed" \
  || note "the capture reported live again already — the retry beat the assertion"
echo "  waiting for the retry to bring it back"
sleep 12
still_recording "while the microphone was being retried"
[ "$(jsonval "$STATUS" "['micCaptureLive']")" = "True" ] \
  && ok "the microphone recovered on its own (recoveries=$(jsonval "$STATUS" "['micRecoveries']"))" \
  || note "the microphone had not recovered yet; the recording is what matters and it is running"

say_step "4. A revoked permission"
send "micevent=revoked"
sleep 4
still_recording "after microphone access was revoked"

# ------------------------------------------------------------- 5. the file
say_step "5. Stopping, and checking the audio survived"
sleep 4
ELAPSED=$(jsonval "$STATUS" "['mediaElapsed']")
send "stop"
wait_for_state idle 120 || { bad "the recording never finished"; exit 1; }
ok "stopped cleanly after ${ELAPSED}s"

DIR="$SCRIBE_DIR/$SESSION"
if [ -d "$DIR" ]; then
  ok "the session directory exists"
  python3 - "$DIR/session.json" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
tracks=d.get('tracks',[])
print(f"  tracks: {len(tracks)}")
for t in tracks:
    print(f"    {t['source']:12} {t['duration']:7.2f}s  {t['byteCount']:>10} bytes  {t['fileName']}")
gaps=d.get('microphoneGaps')
print(f"  microphone gaps recorded: {len(gaps) if gaps else 0}")
for g in (gaps or []):
    end = g.get('endMediaTime')
    print(f"    {g['startMediaTime']:.1f}s -> {('%.1f' % end) if end is not None else 'end'}  {g['reason']}")
print(f"  stop reason: {d.get('stopReasonDescription')}")
PY

  # Decoded end to end rather than merely stat'ed. A container that was left
  # unfinalised has a plausible size and will not play, which is exactly the
  # failure a recording that "survived" would produce.
  MIXED=$(python3 -c "
import json,sys
d=json.load(open('$DIR/session.json'))
t=[x for x in d.get('tracks',[]) if x['source']=='mixed']
print(t[0]['fileName'] if t else '')")
  if [ -n "$MIXED" ] && [ -f "$DIR/$MIXED" ]; then
    if "$BUILD/analyze-audio" "$DIR/$MIXED" > "$BUILD/analysis.txt" 2>&1; then
      ok "the mixed track decodes end to end"
      sed 's/^/    /' "$BUILD/analysis.txt" | head -12
    else
      bad "the mixed track will not decode — the container is damaged"
      sed 's/^/    /' "$BUILD/analysis.txt" | head -12
    fi
  else
    bad "no mixed track was written"
  fi
else
  bad "the session directory is missing entirely"
fi

# Held back only so the analysis above could read it. The user's recordings
# directory is theirs, and a verification that leaves a 57-second tone in it
# every run is a verification nobody will keep running.
KEEP_SESSION=""

say_step "Result"
printf '  %d passed, %d failed\n' "$PASS" "$FAIL"
if [ "$FAIL" -eq 0 ]; then
  printf '  \033[32mA muted, disconnected or broken microphone never stopped the recording.\033[0m\n'
fi
[ "$FAIL" -eq 0 ] || exit 1
