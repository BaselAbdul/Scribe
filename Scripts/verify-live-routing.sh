#!/bin/bash
# verify-live-routing.sh — proves the *live* acoustic language-ID path works on
# real meeting audio, and measures how long stopping takes.
#
# Why this exists as a separate script. Every language-ID number in this tree was
# measured either by the headless probe or by verify-transcription.sh's
# synthesised clips. Both feed the windower exact contiguous 0.5 s blocks. A live
# recording does not: audio arrives on a realtime callback into a 48 kHz
# interleaved ring, is resampled by AVAudioConverter, and is handed over at
# whatever granularity the drain loop's 100 ms tick produced. A fault that lives
# in that difference is invisible to everything else here — which is exactly what
# happened on a real 7:25 meeting, where the router produced no usable votes.
#
# It also measures stop-to-usable, because "the audio is safe" and "the app has
# given the user control back" are different moments and only the first was ever
# checked.
#
# Usage: Scripts/verify-live-routing.sh [audio-file] [seconds]
#
# Defaults to the code-switched synthetic clip so it can run unattended; pass a
# real recording to exercise real speech.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
PASS=0; FAIL=0

AUDIO="${1:-/tmp/scribe-codeswitch/codeswitch.wav}"
PLAY_SECONDS="${2:-0}"

mkdir -p "$SCRIBE_DIR"

# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check() { if [ "$1" = "1" ]; then ok "$2"; else bad "$2"; fi; }
info() { printf '       %s\n' "$1"; }

jsonval() { python3 -c "import json,sys;d=json.load(open('$1'));v=d$2;print('' if v is None else v)" 2>/dev/null; }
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

if [ ! -f "$AUDIO" ]; then
  say_step "Test audio"
  bad "no audio at $AUDIO"
  exit 1
fi

DURATION=$(python3 -c "
import subprocess,re
out=subprocess.run(['afinfo','$AUDIO'],capture_output=True,text=True).stdout
m=re.search(r'estimated duration: ([0-9.]+)',out)
print(f'{float(m.group(1)):.0f}' if m else '0')")
[ "$PLAY_SECONDS" = "0" ] && PLAY_SECONDS="$DURATION"

say_step "Audio"
info "$AUDIO (${DURATION}s, playing ${PLAY_SECONDS}s)"

# ------------------------------------------------------------- build & launch
#
# harness_begin installs the trap. Everything after this point can fail, be
# interrupted, or be killed and the marker file and every settings key this
# script touches are still put back.
say_step "Build, launch, and take control"
harness_begin
LAUNCH=0 Scripts/bundle.sh >/tmp/scribe-live-bundle.log 2>&1 \
  || { bad "bundle.sh failed — see /tmp/scribe-live-bundle.log"; exit 1; }
ok "built and signed"

harness_kill_app
rm -f "$STATUS" "$CMD"
harness_prewarm_gatekeeper "$REPO_ROOT/Scribe.app"
open "$REPO_ROOT/Scribe.app"
if wait_for_state idle 180; then ok "app launched, control channel live"; else
  bad "app never reported status"; exit 1
fi

say_step "Configuring"
# Every one of these keys is recorded by harness_set and restored by the trap.
harness_set autoStopAfter 0
harness_set segmentDuration 300
harness_set micEnabled 0
harness_set systemAudioEnabled 1
harness_set liveTranscriptionEnabled 1
harness_set transcriptionSource systemAudio
harness_set scriptPreference urduNastaliq
send "timer=off"
send "segment=300"
send "mic=off"
send "system=on"
send "transcribe=on"
send "transcribesource=systemAudio"
send "script=urduNastaliq"
send "pinlanguage=off"
sleep 1
ok "system audio only, transcription on, 300 s segments"

# ------------------------------------------------------------------- recording
say_step "Recording while the clip plays"
send start
if wait_for_state recording 20; then ok "recording started"; else bad "did not start"; fi
SESSION_ID=$(jsonval "$STATUS" "['sessionID']")
info "session $SESSION_ID"

afplay "$AUDIO" &
PLAY_PID=$!
harness_track_pid "$PLAY_PID"
sleep "$PLAY_SECONDS"
kill "$PLAY_PID" 2>/dev/null
wait "$PLAY_PID" 2>/dev/null

TAP_CALLBACKS=$(jsonval "$STATUS" "['systemTapCallbacks']")
LIVE_SEGMENTS=$(jsonval "$STATUS" "['transcriptSegments']")
LIVE_SWITCHES=$(jsonval "$STATUS" "['languageSwitches']")
info "tap callbacks: ${TAP_CALLBACKS:-0}, live segments: ${LIVE_SEGMENTS:-0}, switches: ${LIVE_SWITCHES:-0}"
check "$([ "${TAP_CALLBACKS:-0}" -gt 100 ] && echo 1 || echo 0)" \
      "system-audio tap delivered audio (${TAP_CALLBACKS:-0} callbacks)"

# ----------------------------------------------------- the number that matters
#
# Two clocks, because they answer different questions. `stop -> idle` is when the
# recorder is usable again. `stop -> transcript settled` is when the transcript
# stopped changing. A recorder that blocks the first on the second looks frozen.
say_step "Stopping (measuring stop-to-usable)"
STOP_AT=$(python3 -c "import time;print(time.time())")
printf 'stop\n' >> "$CMD"
if wait_for_state idle 300; then
  IDLE_AT=$(python3 -c "import time;print(time.time())")
  STOP_TO_IDLE=$(python3 -c "print(f'{$IDLE_AT - $STOP_AT:.1f}')")
  ok "recorder usable again in ${STOP_TO_IDLE}s"
else
  bad "stop never completed within 300s"
  STOP_TO_IDLE="timeout"
fi

# The second clock. Finalisation now runs behind an idle recorder, so it has to
# be waited for explicitly rather than by watching `state`.
i=0
while [ $i -lt 1200 ]; do
  [ "$(jsonval "$STATUS" "['isFinalisingTranscript']")" = "True" ] || break
  sleep 0.25; i=$((i+1))
done
FINAL_AT=$(python3 -c "import time;print(time.time())")
STOP_TO_FINAL=$(python3 -c "print(f'{$FINAL_AT - $STOP_AT:.1f}')")
info "transcript final after ${STOP_TO_FINAL}s"

send "dumptranscript=verify-live-routing"
sleep 3
DUMP="$SCRIBE_DIR/verify-live-routing.json"
if [ ! -f "$DUMP" ]; then bad "transcript dump missing"; exit 1; fi

# ------------------------------------------------------------------ the verdict
say_step "Live acoustic language ID"
python3 - "$DUMP" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
m = d["metrics"]
n = m.get("languageIDWindows", 0)
print(f"  language-ID windows      : {n}")
print(f"  abstentions              : {m.get('languageIDAbstentions', 0)}")
if n:
    print(f"  mean inference           : {m.get('languageIDTotalSeconds',0)/n*1000:.1f} ms")
    print(f"  mean capture-to-vote lag : {m.get('languageIDLagTotalSeconds',0)/n*1000:.0f} ms")
print(f"  windows produced         : {m.get('languageIDWindowsProduced', 0)}")
print(f"  windows dropped unqueued : {m.get('languageIDWindowsDropped', 0)}")
segs = d["segments"]
print(f"  segments                 : {len(segs)}")
print(f"  no acoustic cover at all : {m.get('languageIDUncoveredSegments', 0)}")
print(f"  tagged from a near window: {m.get('languageIDNearbySegments', 0)}")
print(f"  committed switches       : {len(m['switches'])}")
print(f"  whisper inferences       : {m['whisperInferences']}")
print(f"  left romanized           : {sum(1 for s in segs if not s['isInNativeScript'])}")
from collections import Counter
print(f"  scripts                  : "
      + " ".join(f"{k}={v}" for k, v in sorted(Counter(s['script'] for s in segs).items())))
PY

LID_WINDOWS=$(python3 -c "
import json;print(json.load(open('$DUMP'))['metrics'].get('languageIDWindows',0))")
# The coordinator's own count, not a guess from language confidence: a segment can
# legitimately end up at zero confidence for other reasons, and conflating the two
# made this assertion report 40% when the real figure was 4%.
UNCOVERED=$(python3 -c "
import json;print(json.load(open('$DUMP'))['metrics'].get('languageIDUncoveredSegments',0))")
DROPPED=$(python3 -c "
import json;print(json.load(open('$DUMP'))['metrics'].get('languageIDWindowsDropped',0))")
SEGS=$(python3 -c "
import json;print(len(json.load(open('$DUMP'))['segments']))")
ARABIC=$(python3 -c "
import json;d=json.load(open('$DUMP'))
print(sum(1 for s in d['segments'] if s['script']=='arabic'))")
STRAGGLERS=$(python3 -c "
import json;d=json.load(open('$DUMP'))
print(sum(1 for s in d['segments'] if not s['isInNativeScript']))")

# The live path must produce votes at roughly the rate the geometry implies: a
# 0.15 s hop over voiced speech is about six windows a second. Anything near
# zero over minutes of speech means the signal never arrived, which is the
# failure this script was written for.
check "$([ "${LID_WINDOWS:-0}" -gt 0 ] && echo 1 || echo 0)" \
      "the live path produced language-ID votes (${LID_WINDOWS})"
# A dropped window is a permanent hole in the language evidence, and the queue
# used to discard them without counting. Zero is the only acceptable figure.
check "$([ "${DROPPED:-1}" -eq 0 ] && echo 1 || echo 0)" \
      "no window was discarded before inference (${DROPPED})"
if [ "${SEGS:-0}" -gt 0 ]; then
  UNCOVERED_PCT=$(python3 -c "print(int(100*$UNCOVERED/$SEGS))")
  check "$(python3 -c "print(1 if $UNCOVERED_PCT <= 15 else 0)")" \
        "at most 15% of utterances fell back to the committed language (${UNCOVERED}/${SEGS}, ${UNCOVERED_PCT}%)"
fi
check "$([ "${ARABIC:-0}" -ge 1 ] && echo 1 || echo 0)" \
      "Urdu came back in Perso-Arabic script (${ARABIC} segment(s))"
check "$([ "${STRAGGLERS:-1}" -eq 0 ] && echo 1 || echo 0)" \
      "no Hindustani segment was left romanized (${STRAGGLERS})"

say_step "Stop-to-usable"
info "stop -> recorder usable  : ${STOP_TO_IDLE}s"
info "stop -> transcript final : ${STOP_TO_FINAL}s"
if [ "$STOP_TO_IDLE" != "timeout" ]; then
  # The claim is about control, not about the transcript. The transcript takes
  # as long as whisper takes; what must not happen is the user waiting for it.
  check "$(python3 -c "print(1 if $STOP_TO_IDLE <= 10 else 0)")" \
        "control returned within 10s of stop (${STOP_TO_IDLE}s)"
fi
python3 - "$DUMP" <<'PY'
import json, sys
r = [l for l in json.load(open(sys.argv[1]))["routingLog"] if l.startswith("finish ")]
for line in r: print(f"  {line}")
PY

say_step "Result"
echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
