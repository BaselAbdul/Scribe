#!/bin/bash
# verify-hardening.sh — does a recording survive the things that actually go
# wrong in a meeting?
#
# Everything here is done to a real signed .app launched through
# LaunchServices, recording real audio. Nothing is mocked.
#
#   1. CRASH RECOVERY. The app is SIGKILLed mid-recording — a real power-cut
#      simulation, with no chance to finalise anything — and then relaunched.
#      The audio written before the kill has to come back.
#   2. OUTPUT DEVICE CHANGE. The system default output is genuinely switched
#      to a second device and back while recording. Scribe's system-audio
#      capture pins the output device inside a private aggregate device, so
#      this must rebuild the whole tap stack or the rest of the meeting is
#      silence.
#   3. INPUT DEVICE CHANGE. The default input is genuinely switched while
#      recording.
#   4. SLEEP AND WAKE. See the note above that section for what is and is not
#      covered, and why.
#   5. TEARDOWN. Locale reservations are capped at five per machine and are
#      known to leak across processes; Core Audio taps and aggregate devices
#      live in coreaudiod and outlive their creator. Both are checked after a
#      clean quit, after SIGTERM, and after SIGKILL.
#
# Usage: Scripts/verify-hardening.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
TEARDOWN="$SCRIBE_DIR/teardown.json"
BUILD=/tmp/scribe-hardening
TONE=/tmp/scribe-test-tone.wav
SEGMENT=8
PASS=0; FAIL=0

mkdir -p "$SCRIBE_DIR" "$BUILD"

# This suite kills the app mid-recording on purpose, so it is the one most
# likely to exit through a path nobody planned. The marker and the settings it
# changes are restored by the harness's trap; the device and session teardown
# this file already had is registered with it below rather than installed as a
# competing `trap ... EXIT`.
# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
note() { printf '  \033[33mNOTE\033[0m %s\n' "$1"; }
check() { if [ "$1" = "1" ]; then ok "$2"; else bad "$2"; fi; }

jsonval() { python3 -c "import json;d=json.load(open('$1'));v=d$2;print('' if v is None else v)" 2>/dev/null; }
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

app_pid() { pgrep -f "Scribe.app/Contents/MacOS/Scribe" | head -1; }

# This suite records half a dozen short sessions and deliberately kills the app
# in the middle of some of them, so it manufactures orphaned recordings as a
# side effect. Left behind they accumulate, and the next run's recovery step
# then has to reassemble all of them — which is how an earlier run timed out
# and cascaded into every later section. Sessions created during a run are
# tracked here and removed at the end; nothing that existed beforehand is
# touched.
SESSIONS_BEFORE="$BUILD/sessions-before.txt"
snapshot_sessions() {
  find "$SCRIBE_DIR" -maxdepth 1 -type d -name '????????-????-????-????-????????????' \
    -exec basename {} \; 2>/dev/null | sort > "$SESSIONS_BEFORE"
  echo "  $(wc -l < "$SESSIONS_BEFORE" | tr -d ' ') existing recordings will be left alone"
}

remove_sessions_created_by_this_run() {
  local now="$BUILD/sessions-after.txt" removed=0
  find "$SCRIBE_DIR" -maxdepth 1 -type d -name '????????-????-????-????-????????????' \
    -exec basename {} \; 2>/dev/null | sort > "$now"
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    # Never remove anything holding a transcript: that would be real work,
    # and this suite never produces one.
    local has
    has=$(python3 -c "
import json,os
p=os.path.join('$SCRIBE_DIR','$id','session.json')
try: print(len(json.load(open(p)).get('transcript',[])))
except Exception: print(0)" 2>/dev/null)
    if [ "${has:-0}" -eq 0 ]; then
      rm -rf "${SCRIBE_DIR:?}/$id" && removed=$((removed + 1))
    fi
  done < <(comm -13 "$SESSIONS_BEFORE" "$now")
  echo "  removed $removed recording(s) created by this run"
}

# Recovery joins every orphan it finds, which is more work the more there are.
# Polling the app's own progress flag beats sleeping a fixed time.
wait_for_recovery() {
  local limit="${1:-240}" i=0
  while [ $i -lt $((limit * 2)) ]; do
    local left busy
    left=$(jsonval "$STATUS" "['recoverableSessions']")
    busy=$(jsonval "$STATUS" "['isRecovering']")
    if [ "${left:-1}" = "0" ] && [ "$busy" = "False" ]; then return 0; fi
    sleep 0.5; i=$((i+1))
  done
  return 1
}

launch_app() {
  rm -f "$STATUS" "$CMD"
  open "$REPO_ROOT/Scribe.app"
  wait_for_state idle "${1:-60}"
}

# The first launch of a newly-signed build is not a measurement of Scribe.
#
# Scribe is self-signed and unnotarized, so the first time Gatekeeper sees a
# given cdhash it performs an online assessment, and for an app with no
# notarization ticket that request runs to its timeout. Measured repeatedly at
# 86–89 s for an 11 MB bundle — it is a network timeout, not a scan of the
# bytes — against ~350 ms for every launch afterwards, because the assessment
# is then cached against the cdhash. Re-signing changes the cdhash, so every
# rebuild pays it once.
#
# This pays it deliberately, up front, so that nothing measured later includes
# it.
warm_up_launch() {
  local start; start=$(date +%s)
  if launch_app 420; then
    echo "  first launch of this build: $(( $(date +%s) - start ))s (Gatekeeper assessment)"
  else
    bad "the app never became ready after the rebuild"
    exit 1
  fi
  pkill -f "Scribe.app/Contents/MacOS/Scribe" 2>/dev/null
  sleep 2
}

kill_app() {   # $1 = signal
  local pid; pid=$(app_pid)
  [ -n "$pid" ] || return 0
  kill "-$1" "$pid" 2>/dev/null
  for _ in $(seq 1 40); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.25
  done
  return 1
}

leaked_aggregates() { /tmp/scribe-export/set-audio-device list 2>/dev/null \
                      | grep -c 'com.scribe.app.tap' || true; }

DEVTOOL=/tmp/scribe-export/set-audio-device

# ----------------------------------------------------------------- prepare
say_step "Building tools"
swiftc -O -target arm64-apple-macos14.4 Scripts/analyze-audio.swift \
       -o "$BUILD/analyze-audio" 2>&1 | grep -E '\berror\b' && exit 1
swiftc -O -target arm64-apple-macos14.4 Scripts/make-test-tone.swift \
       -o "$BUILD/make-test-tone" 2>&1 | grep -E '\berror\b' && exit 1
swiftc -O -target arm64-apple-macos14.4 Scripts/set-audio-device.swift \
       -o "$DEVTOOL" 2>&1 | grep -E '\berror\b' && exit 1
"$BUILD/make-test-tone" "$TONE" 600 1000 0.5
echo "  tools built"

ORIGINAL_OUT=$("$DEVTOOL" get-output)
ORIGINAL_IN=$("$DEVTOOL" get-input)
echo "  default output: $ORIGINAL_OUT"
echo "  default input : $ORIGINAL_IN"
"$DEVTOOL" list | sed 's/^/  /'

# Fail fast on a wedged audio subsystem.
#
# coreaudiod can get into a state where every client fails to start —
# `AudioQueueStart` returns -66681, an AVAudioEngine input tap delivers zero
# frames, and the output device reports `IsRunningSomewhere` with no process
# actually running on it. Nothing in this suite can pass in that state, and the
# failures it produces look exactly like Scribe bugs: silent tracks, zero
# callbacks, empty segments. Detecting it here turns half an hour of misleading
# red into one accurate line.
say_step "Audio subsystem health"
if afplay /System/Library/Sounds/Ping.aiff >/dev/null 2>&1; then
  ok "Core Audio can start a playback client"
else
  bad "Core Audio cannot start a playback client (AudioQueueStart fails)"
  cat <<'WEDGED'

  coreaudiod is wedged. Nothing in this suite can pass until it is restarted,
  and the failures would be attributed to Scribe rather than to the machine.

  Fix, then re-run this script:

      sudo killall coreaudiod

WEDGED
  exit 1
fi

restore_devices() {
  [ -n "$ORIGINAL_OUT" ] && "$DEVTOOL" set-output "$ORIGINAL_OUT" >/dev/null 2>&1
  [ -n "$ORIGINAL_IN" ] && "$DEVTOOL" set-input "$ORIGINAL_IN" >/dev/null 2>&1
}

# This suite's own teardown, in one function, registered with the harness.
#
# Earlier versions re-installed `trap ... EXIT` inside the device-change
# section to add the virtual-device teardown, and in doing so silently dropped
# the session cleanup — so every aborted run left its short test recordings
# behind, and the next run's recovery step then had to reassemble all of them.
# Everything that needs to happen on the way out is registered here instead,
# which is also why this is a hook and not a trap: the harness owns EXIT now,
# and a trap here would drop the marker and settings restore the same way.
CLEANUP_VIRTUAL_UID=""
DID_SNAPSHOT_SESSIONS=0
on_exit() {
  kill ${TONE_PID:-0} 2>/dev/null
  if [ -n "$CLEANUP_VIRTUAL_UID" ]; then
    "$DEVTOOL" set-output "$ORIGINAL_OUT" >/dev/null 2>&1
    "$DEVTOOL" destroy "$CLEANUP_VIRTUAL_UID" >/dev/null 2>&1
  fi
  restore_devices
  [ "$DID_SNAPSHOT_SESSIONS" = "1" ] && remove_sessions_created_by_this_run
}
harness_at_end on_exit

say_step "Building and signing Scribe.app"
harness_begin
# Recorded before the `send` commands below change them. They go through the
# control channel rather than `defaults write`, but the app persists them into
# the same domain the user's own launch reads, so an 8 s segment length escapes
# just as easily either way.
harness_remember segmentDuration
harness_remember autoStopAfter
harness_remember micEnabled
harness_remember systemAudioEnabled
harness_remember liveTranscriptionEnabled
LAUNCH=0 Scripts/bundle.sh > "$BUILD/bundle.log" 2>&1 || {
  bad "bundle.sh failed"; tail -20 "$BUILD/bundle.log" | sed 's/^/    /'; exit 1; }
ok "app built and signed"

pkill -f "Scribe.app/Contents/MacOS/Scribe" 2>/dev/null && sleep 2
warm_up_launch

# ------------------------------------------------------- 0. baseline hygiene
say_step "0. Baseline: nothing leaked from previous runs"
BASE_AGG=$(leaked_aggregates)
check "$([ "$BASE_AGG" -eq 0 ] && echo 1 || echo 0)" \
      "no Scribe aggregate devices exist before launch ($BASE_AGG found)"
snapshot_sessions
DID_SNAPSHOT_SESSIONS=1

# ==========================================================================
say_step "1. CRASH RECOVERY — SIGKILL mid-recording, then relaunch"
# ==========================================================================
if launch_app; then ok "app launched"; else bad "app did not launch"; exit 1; fi

# Start from zero orphans, so the count asserted after the crash is
# unambiguously the one this test created.
PRE_ORPHANS=$(jsonval "$STATUS" "['recoverableSessions']")
if [ "${PRE_ORPHANS:-0}" -gt 0 ]; then
  echo "  clearing $PRE_ORPHANS pre-existing interrupted recording(s) first"
  send "recover"
  wait_for_recovery 240 || note "pre-existing recovery did not finish in time"
fi
PRE_ORPHANS=$(jsonval "$STATUS" "['recoverableSessions']")
check "$([ "${PRE_ORPHANS:-1}" -eq 0 ] && echo 1 || echo 0)" \
      "starting from a clean slate: $PRE_ORPHANS interrupted recording(s)"

send "segment=$SEGMENT"
send "timer=off"
send "mic=on"
send "system=on"
# Transcription off for this one: it holds a locale reservation and loads a
# 1.5 GB model, neither of which is what this section is testing, and both of
# which slow the kill/relaunch cycle down enormously.
send "transcribe=off"
sleep 1

afplay "$TONE" & TONE_PID=$!
send start
if wait_for_state recording 15; then ok "recording started"; else bad "did not start"; fi

# Long enough to roll several 8 s segments, so the recovery has real
# boundaries to stitch across rather than a single file to rename.
sleep 30
CRASH_SESSION=$(jsonval "$STATUS" "['sessionID']")
MEDIA_AT_CRASH=$(jsonval "$STATUS" "['mediaElapsed']")
echo "  session: ${CRASH_SESSION:0:8}   media elapsed at kill: ${MEDIA_AT_CRASH}s"

CRASH_PID=$(app_pid)
kill -9 "$CRASH_PID"
sleep 3
kill ${TONE_PID:-0} 2>/dev/null
check "$(pgrep -f 'Scribe.app/Contents/MacOS/Scribe' >/dev/null && echo 0 || echo 1)" \
      "the app was killed outright (SIGKILL, no cleanup possible)"

say_step "1a. What the crash left behind"
CRASH_DIR="$SCRIBE_DIR/$CRASH_SESSION"
ls -la "$CRASH_DIR" | sed 's/^/  /'
SEG_FILES=$(find "$CRASH_DIR" -name '*-[0-9][0-9][0-9][0-9].m4a' | wc -l | tr -d ' ')
JOINED=$(find "$CRASH_DIR" -maxdepth 1 \( -name 'mixed.m4a' -o -name 'microphone.m4a' \
         -o -name 'systemAudio.m4a' \) | wc -l | tr -d ' ')
check "$([ "$SEG_FILES" -ge 3 ] && echo 1 || echo 0)" \
      "$SEG_FILES unjoined segment files survived the crash"
check "$([ "$JOINED" -eq 0 ] && echo 1 || echo 0)" \
      "no joined track exists — this really is an interrupted recording"

# SIGKILL cannot be caught, so this measures what coreaudiod does about a tap
# whose owning process is gone. Reported either way rather than asserted as a
# Scribe behaviour, because it is not one.
sleep 2
AFTER_KILL_AGG=$(leaked_aggregates)
if [ "$AFTER_KILL_AGG" -eq 0 ]; then
  ok "coreaudiod reaped the aggregate device after SIGKILL ($AFTER_KILL_AGG left)"
else
  note "aggregate device(s) survived SIGKILL: $AFTER_KILL_AGG — not catchable by design"
fi

say_step "1b. Relaunch and recover"
if launch_app; then ok "app relaunched"; else bad "app did not relaunch"; fi
sleep 2
RECOVERABLE=$(jsonval "$STATUS" "['recoverableSessions']")
check "$([ "${RECOVERABLE:-0}" -eq 1 ] && echo 1 || echo 0)" \
      "the app found ${RECOVERABLE:-0} interrupted recording(s) on launch, unprompted"

send "recover"
if wait_for_recovery 240; then
  ok "recovery completed"
else
  bad "recovery did not finish within 240s"
fi
sleep 1

RECOVERED=$(find "$CRASH_DIR" -maxdepth 1 \( -name 'mixed.m4a' -o -name 'microphone.m4a' \
            -o -name 'systemAudio.m4a' \) | wc -l | tr -d ' ')
ls -la "$CRASH_DIR" | sed 's/^/  /'
check "$([ "$RECOVERED" -ge 1 ] && echo 1 || echo 0)" \
      "$RECOVERED track(s) were reassembled from the orphaned segments"

if [ -f "$CRASH_DIR/mixed.m4a" ]; then
  "$BUILD/analyze-audio" "$CRASH_DIR/mixed.m4a" | sed 's/^/  /'
  RDUR=$("$BUILD/analyze-audio" "$CRASH_DIR/mixed.m4a" | awk '/duration/ {print $3}')
  RSIL=$("$BUILD/analyze-audio" "$CRASH_DIR/mixed.m4a" | awk '/silence/ {print $3}' | tr -d '%')
  check "$(python3 -c "print(1 if ${RDUR:-0} > 15 else 0)")" \
        "the recovered mix is ${RDUR}s of audio"
  check "$(python3 -c "print(1 if ${RSIL:-100} < 95 else 0)")" \
        "the recovered mix is real audio, not silence (${RSIL}% silent)"
  # The tail is the one segment that was open when the process died. Losing
  # only that is the whole point of rolling segments, so the recovered length
  # must be close to — not far short of — the media clock at the moment of the
  # kill.
  LOST=$(python3 -c "print(round(${MEDIA_AT_CRASH:-0} - ${RDUR:-0}, 2))")
  echo "  media clock at kill ${MEDIA_AT_CRASH}s, recovered ${RDUR}s, lost ${LOST}s"
  check "$(python3 -c "print(1 if ${LOST} <= $SEGMENT + 2 else 0)")" \
        "loss is bounded by one segment (${LOST}s lost, segment length ${SEGMENT}s)"

  SEGCOUNT=$(python3 -c "
import json;d=json.load(open('$CRASH_DIR/session.json'))
print(max([t['segmentCount'] for t in d.get('tracks',[])] or [0]))")
  check "$([ "${SEGCOUNT:-0}" -ge 2 ] && echo 1 || echo 0)" \
        "the repaired session.json records $SEGCOUNT stitched segments"
  REASON=$(python3 -c "
import json;print(json.load(open('$CRASH_DIR/session.json')).get('stopReasonDescription') or '')")
  echo "  stop reason: $REASON"
  check "$(python3 -c "print(1 if 'Recovered' in '''$REASON''' else 0)")" \
        "the session is labelled as recovered rather than presented as a clean stop"
fi

RECOVERABLE_AFTER=$(jsonval "$STATUS" "['recoverableSessions']")
check "$([ "${RECOVERABLE_AFTER:-1}" -eq 0 ] && echo 1 || echo 0)" \
      "the recovery offer cleared once the segments were joined"

# ==========================================================================
say_step "2. OUTPUT DEVICE CHANGE — switch the default output while recording"
# ==========================================================================
# The only other output device on this machine is a mono virtual loopback that
# Core Audio silently declines to make the default — `AudioObjectSetPropertyData`
# returns noErr and the default does not move. A test built on that would have
# reported a device change that never happened. So a real, selectable output
# device is created for the duration: a public aggregate device wrapping the
# built-in output. As far as the HAL and Scribe are concerned that is a new
# output device appearing, which is exactly the headphones case.
ALT_OUT=$("$DEVTOOL" make-virtual-output "$ORIGINAL_OUT")
if [ -z "$ALT_OUT" ]; then
  note "could not create a second output device; the real switch cannot be performed"
else
  ok "created a second output device for the test: ${ALT_OUT:0:34}…"
  CLEANUP_VIRTUAL_UID="$ALT_OUT"

  echo "  switching $ORIGINAL_OUT -> ${ALT_OUT:0:34}… -> $ORIGINAL_OUT"
  send "segment=30"
  send "transcribe=off"
  afplay "$TONE" & TONE_PID=$!
  send start
  if wait_for_state recording 30; then ok "recording started"; else bad "did not start"; fi
  sleep 6

  CB_BEFORE=$(jsonval "$STATUS" "['systemTapCallbacks']")
  REBUILD_BEFORE=$(jsonval "$STATUS" "['tapRebuilds']")

  "$DEVTOOL" set-output "$ALT_OUT" && ok "system default output switched to the second device"
  sleep 6
  CB_MID=$(jsonval "$STATUS" "['systemTapCallbacks']")
  REBUILD_MID=$(jsonval "$STATUS" "['tapRebuilds']")

  "$DEVTOOL" set-output "$ORIGINAL_OUT" && ok "system default output switched back"
  sleep 8
  CB_AFTER=$(jsonval "$STATUS" "['systemTapCallbacks']")
  REBUILD_AFTER=$(jsonval "$STATUS" "['tapRebuilds']")
  STATE_AFTER=$(state)

  echo "  tap callbacks : $CB_BEFORE -> $CB_MID -> $CB_AFTER"
  echo "  tap rebuilds  : $REBUILD_BEFORE -> $REBUILD_MID -> $REBUILD_AFTER"

  check "$([ "${REBUILD_AFTER:-0}" -gt "${REBUILD_BEFORE:-0}" ] && echo 1 || echo 0)" \
        "the aggregate device was rebuilt ($((REBUILD_AFTER - REBUILD_BEFORE)) times) rather than left pinned to the old device"
  check "$([ "$STATE_AFTER" = "recording" ] && echo 1 || echo 0)" \
        "the recording survived both switches and is still running"
  check "$([ "${CB_AFTER:-0}" -gt "${CB_MID:-0}" ] && echo 1 || echo 0)" \
        "the tap is delivering audio again after the switch back"

  send stop
  wait_for_state idle 60
  kill ${TONE_PID:-0} 2>/dev/null
  DEV_SESSION=$(python3 -c "
import json,glob,os
ds=sorted(glob.glob(os.path.expanduser('~/Documents/Scribe/*/session.json')),
          key=os.path.getmtime)
print(os.path.basename(os.path.dirname(ds[-1])))")
  if [ -f "$SCRIBE_DIR/$DEV_SESSION/mixed.m4a" ]; then
    "$BUILD/analyze-audio" "$SCRIBE_DIR/$DEV_SESSION/mixed.m4a" | sed 's/^/  /'
    DSIL=$("$BUILD/analyze-audio" "$SCRIBE_DIR/$DEV_SESSION/mixed.m4a" \
           | awk '/silence/ {print $3}' | tr -d '%')
    check "$(python3 -c "print(1 if ${DSIL:-100} < 95 else 0)")" \
          "the file recorded across the device change contains audio (${DSIL}% silent)"
  else
    bad "no mixed track was produced across the device change"
  fi

  "$DEVTOOL" set-output "$ORIGINAL_OUT" >/dev/null 2>&1
  "$DEVTOOL" destroy "$ALT_OUT" >/dev/null 2>&1
  CLEANUP_VIRTUAL_UID=""
  ok "the temporary output device was removed"
fi

# ==========================================================================
say_step "3. INPUT DEVICE CHANGE — switch the default input while recording"
# ==========================================================================
# Continuity Capture devices (transport `ccwl`/`ccwr` — an iPhone acting as a
# microphone over the network) are excluded on purpose. They take seconds to
# attach, and they can disappear mid-test when the phone locks or moves, which
# leaves the HAL in a state that looks like a Scribe failure and is not one.
ALT_IN=$("$DEVTOOL" list | awk -F'\t' '$2 ~ /in:[1-9]/ && $3 !~ /^cc/ {print $1}' \
         | grep -v "^$ORIGINAL_IN$" | head -1)
if [ -z "$ALT_IN" ]; then
  note "only one input device on this machine; the real switch cannot be performed"
else
  echo "  switching $ORIGINAL_IN -> $ALT_IN -> $ORIGINAL_IN"
  send "transcribe=off"
  send start
  if wait_for_state recording 30; then ok "recording started"; else bad "did not start"; fi
  sleep 5
  MIC_BEFORE=$(jsonval "$STATUS" "['micCallbacks']")
  IN_CHANGES_BEFORE=$(jsonval "$STATUS" "['inputDeviceChanges']")

  "$DEVTOOL" set-input "$ALT_IN" && ok "system default input switched"
  sleep 6
  "$DEVTOOL" set-input "$ORIGINAL_IN"
  sleep 6

  MIC_AFTER=$(jsonval "$STATUS" "['micCallbacks']")
  IN_CHANGES_AFTER=$(jsonval "$STATUS" "['inputDeviceChanges']")
  STATE_AFTER=$(state)
  echo "  mic callbacks       : $MIC_BEFORE -> $MIC_AFTER"
  echo "  input device changes: $IN_CHANGES_BEFORE -> $IN_CHANGES_AFTER"
  echo "  mic restarts        : $(jsonval "$STATUS" "['micRestarts']")"

  check "$([ "${IN_CHANGES_AFTER:-0}" -gt "${IN_CHANGES_BEFORE:-0}" ] && echo 1 || echo 0)" \
        "the engine observed the input device change"
  check "$([ "$STATE_AFTER" = "recording" ] && echo 1 || echo 0)" \
        "the recording survived the input change"
  check "$([ "${MIC_AFTER:-0}" -gt "${MIC_BEFORE:-0}" ] && echo 1 || echo 0)" \
        "the microphone is still delivering callbacks on the restored device"

  send stop
  wait_for_state idle 60
fi

# ==========================================================================
say_step "4. SLEEP AND WAKE"
# ==========================================================================
# A real machine sleep is deliberately NOT performed. Waking a Mac back up on a
# schedule needs `sudo pmset`, and sudo on this machine requires a password, so
# a genuine `pmset sleepnow` would suspend the host with no programmatic way to
# bring it back — it would strand the run rather than test it.
#
# What is exercised instead is the exact code path a real sleep triggers, by
# posting the same NSWorkspace notifications the system posts, to a real
# recording in the real app: pause on willSleep, then on didWake rebuild the
# tap's aggregate device, restart microphone capture, and resume. The part of
# wake handling that carries the actual risk — that the aggregate device comes
# back silent — is additionally covered for real in section 2, which tears the
# same stack down and rebuilds it around a genuinely different device.
note "real machine sleep not performed: scheduling a wake needs sudo, which requires a password here"

send "transcribe=off"
afplay "$TONE" & TONE_PID=$!
send start
if wait_for_state recording 30; then ok "recording started"; else bad "did not start"; fi
sleep 6
MEDIA_BEFORE_SLEEP=$(jsonval "$STATUS" "['mediaElapsed']")
REBUILDS_BEFORE_SLEEP=$(jsonval "$STATUS" "['tapRebuilds']")

send "simulatesleep"
sleep 2
SLEEP_STATE=$(state)
PAUSED_FOR_SLEEP=$(jsonval "$STATUS" "['isPausedForSleep']")
check "$([ "$SLEEP_STATE" = "paused" ] && echo 1 || echo 0)" \
      "the recording paused itself when the machine announced sleep"
check "$([ "$PAUSED_FOR_SLEEP" = "True" ] && echo 1 || echo 0)" \
      "the pause is marked as a sleep pause, so wake knows to undo it"

MEDIA_DURING_SLEEP=$(jsonval "$STATUS" "['mediaElapsed']")
sleep 4
MEDIA_STILL=$(jsonval "$STATUS" "['mediaElapsed']")
check "$(python3 -c "print(1 if abs(${MEDIA_STILL:-0} - ${MEDIA_DURING_SLEEP:-0}) < 1 else 0)")" \
      "the media clock froze while 'asleep' (${MEDIA_DURING_SLEEP}s -> ${MEDIA_STILL}s)"

send "simulatewake"
sleep 4
WAKE_STATE=$(state)
CYCLES=$(jsonval "$STATUS" "['sleepWakeCycles']")
REBUILDS_AFTER_WAKE=$(jsonval "$STATUS" "['tapRebuilds']")
check "$([ "$WAKE_STATE" = "recording" ] && echo 1 || echo 0)" \
      "the recording resumed on wake"
check "$([ "${CYCLES:-0}" -ge 1 ] && echo 1 || echo 0)" \
      "the engine counted $CYCLES sleep/wake cycle(s)"
check "$([ "${REBUILDS_AFTER_WAKE:-0}" -gt "${REBUILDS_BEFORE_SLEEP:-0}" ] && echo 1 || echo 0)" \
      "the tap's aggregate device was rebuilt on wake rather than trusted"

sleep 6
MEDIA_AFTER=$(jsonval "$STATUS" "['mediaElapsed']")
check "$(python3 -c "print(1 if ${MEDIA_AFTER:-0} > ${MEDIA_BEFORE_SLEEP:-0} + 3 else 0)")" \
      "the media clock is advancing again after wake (${MEDIA_BEFORE_SLEEP}s -> ${MEDIA_AFTER}s)"

SLEEP_SESSION=$(jsonval "$STATUS" "['sessionID']")
send stop
wait_for_state idle 60
kill ${TONE_PID:-0} 2>/dev/null

if [ -f "$SCRIBE_DIR/$SLEEP_SESSION/mixed.m4a" ]; then
  "$BUILD/analyze-audio" "$SCRIBE_DIR/$SLEEP_SESSION/mixed.m4a" | sed 's/^/  /'
  SSIL=$("$BUILD/analyze-audio" "$SCRIBE_DIR/$SLEEP_SESSION/mixed.m4a" \
         | awk '/silence/ {print $3}' | tr -d '%')
  SDUR=$("$BUILD/analyze-audio" "$SCRIBE_DIR/$SLEEP_SESSION/mixed.m4a" \
         | awk '/duration/ {print $3}')
  check "$(python3 -c "print(1 if ${SSIL:-100} < 95 else 0)")" \
        "the file spanning the sleep/wake is a valid, non-silent recording"
  # Media time excludes the pause, so the file must be shorter than wall time
  # by roughly the sleep — the same property pause/resume already guarantees.
  PAUSES=$(python3 -c "
import json;print(json.load(open('$SCRIBE_DIR/$SLEEP_SESSION/session.json')).get('pauseCount',0))")
  check "$([ "${PAUSES:-0}" -ge 1 ] && echo 1 || echo 0)" \
        "the sleep is recorded as a pause in the session ($PAUSES), not as lost time"
  echo "  recovered duration ${SDUR}s across $PAUSES pause(s)"
else
  bad "no file was produced across the sleep/wake cycle"
fi

# ==========================================================================
say_step "5. TEARDOWN — clean quit"
# ==========================================================================
# Transcription back on, because locale reservations are the thing being
# checked and nothing takes one unless the recogniser runs.
send "transcribe=on"
send start
wait_for_state recording 20
sleep 12
send "dumpteardown=teardown"
sleep 2
if [ -f "$TEARDOWN" ]; then
  python3 -m json.tool "$TEARDOWN" | sed 's/^/  /'
  HELD=$(python3 -c "
import json;print(len(json.load(open('$TEARDOWN'))['reservedLocales']))")
  echo "  locale reservations held while recording: $HELD"
else
  note "teardown dump not written while recording"
fi
send stop
wait_for_state idle 90

DURING_AGG=$(leaked_aggregates)
echo "  aggregate devices after stop, before quit: $DURING_AGG"
check "$([ "$DURING_AGG" -eq 0 ] && echo 1 || echo 0)" \
      "stopping a recording destroys its aggregate device"

kill_app TERM >/dev/null 2>&1 || true
QUIT_PID=$(app_pid)
if [ -z "$QUIT_PID" ]; then ok "app exited on SIGTERM"; else bad "app still running after SIGTERM"; fi
sleep 2
AFTER_QUIT_AGG=$(leaked_aggregates)
check "$([ "$AFTER_QUIT_AGG" -eq 0 ] && echo 1 || echo 0)" \
      "no aggregate device survived the quit ($AFTER_QUIT_AGG found)"

say_step "5a. reservedLocales after teardown"
# Read from a fresh process, because the claim is about machine-wide state
# rather than about what the exiting app believed.
if launch_app; then
  send "dumpteardown=teardown-after"
  sleep 3
  AFTER="$SCRIBE_DIR/teardown-after.json"
  if [ -f "$AFTER" ]; then
    python3 -m json.tool "$AFTER" | sed 's/^/  /'
    LEFT=$(python3 -c "import json;print(len(json.load(open('$AFTER'))['reservedLocales']))")
    NAMES=$(python3 -c "
import json;print(', '.join(json.load(open('$AFTER'))['reservedLocales']) or '(none)')")
    check "$([ "${LEFT:-1}" -eq 0 ] && echo 1 || echo 0)" \
          "reservedLocales is empty after teardown — $NAMES"
    LEAKED=$(python3 -c "
import json;print(len(json.load(open('$AFTER'))['leakedAggregateDevices']))")
    check "$([ "${LEAKED:-1}" -eq 0 ] && echo 1 || echo 0)" \
          "no aggregate devices are held by the fresh process ($LEAKED)"
  else
    bad "no teardown dump from the fresh process"
  fi
else
  bad "app did not relaunch for the teardown check"
fi

# ==========================================================================
say_step "6. TEARDOWN — SIGTERM while recording"
# ==========================================================================
send "transcribe=on"
send start
wait_for_state recording 20
sleep 10
BEFORE_TERM_AGG=$(leaked_aggregates)
echo "  aggregate devices while recording: $BEFORE_TERM_AGG"
check "$([ "$BEFORE_TERM_AGG" -ge 1 ] && echo 1 || echo 0)" \
      "a live recording really does hold an aggregate device"

kill_app TERM
sleep 3
TERM_AGG=$(leaked_aggregates)
check "$([ "$TERM_AGG" -eq 0 ] && echo 1 || echo 0)" \
      "SIGTERM mid-recording destroyed the aggregate device ($TERM_AGG left)"

if launch_app; then
  send "dumpteardown=teardown-term"
  sleep 3
  T="$SCRIBE_DIR/teardown-term.json"
  if [ -f "$T" ]; then
    LEFT=$(python3 -c "import json;print(len(json.load(open('$T'))['reservedLocales']))")
    NAMES=$(python3 -c "
import json;print(', '.join(json.load(open('$T'))['reservedLocales']) or '(none)')")
    check "$([ "${LEFT:-1}" -eq 0 ] && echo 1 || echo 0)" \
          "reservedLocales is empty after SIGTERM — $NAMES"
  fi
fi

# ==========================================================================
say_step "7. TEARDOWN — SIGKILL while recording (uncatchable, measured)"
# ==========================================================================
send "transcribe=on"
send start
wait_for_state recording 20
sleep 10
kill -9 "$(app_pid)" 2>/dev/null
sleep 4
KILL_AGG=$(leaked_aggregates)
if [ "$KILL_AGG" -eq 0 ]; then
  ok "coreaudiod reaped the aggregate device after SIGKILL ($KILL_AGG left)"
else
  note "SIGKILL left $KILL_AGG aggregate device(s); no handler can run for SIGKILL"
fi

if launch_app; then
  send "dumpteardown=teardown-kill"
  sleep 3
  K="$SCRIBE_DIR/teardown-kill.json"
  if [ -f "$K" ]; then
    LEFT=$(python3 -c "import json;print(len(json.load(open('$K'))['reservedLocales']))")
    NAMES=$(python3 -c "
import json;print(', '.join(json.load(open('$K'))['reservedLocales']) or '(none)')")
    if [ "${LEFT:-1}" -eq 0 ]; then
      ok "reservedLocales is empty even after SIGKILL — $NAMES"
    else
      note "SIGKILL leaked $LEFT reservation(s): $NAMES — released on the next clean teardown"
    fi
  fi
fi

# ------------------------------------------------------------------- cleanup
say_step "Cleaning up"
restore_devices
echo "  default output restored to $("$DEVTOOL" get-output)"
echo "  default input restored to $("$DEVTOOL" get-input)"
rm -f "$TEARDOWN" "$SCRIBE_DIR/teardown-after.json" \
      "$SCRIBE_DIR/teardown-term.json" "$SCRIBE_DIR/teardown-kill.json"

say_step "Result"
echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
