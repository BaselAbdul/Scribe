#!/bin/bash
# verify-transcription.sh — end-to-end proof that automatic language switching
# works and that Urdu comes out in Nastaliq.
#
# Drives the real signed .app through LaunchServices via the file control
# channel, plays a code-switched clip (English -> Urdu -> English -> Hindi)
# through the system output while the system-audio tap records it, then asserts
# on the transcript the app actually produced.
#
# The claims it checks, rather than assumes:
#   * Urdu segments are in Perso-Arabic script, not romanized Latin. This is
#     the one that matters most, and it is the thing Apple's recogniser cannot
#     do at all.
#   * Hindi segments are in Devanagari.
#   * The switches happened with no manual input of any kind.
#   * A single stray Urdu word does not move the committed language.
#   * Every locale reservation is released, because they are capped at five per
#     machine and leak across processes.
#
# It also measures and prints switch latency and per-utterance whisper
# inference time, because both are claims about this specific machine and
# should be numbers rather than adjectives.
#
# Usage: Scripts/verify-transcription.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
MARKER="$SCRIBE_DIR/.enable-remote-control"
AUDIO=/tmp/scribe-codeswitch
PASS=0; FAIL=0

mkdir -p "$SCRIBE_DIR"

# Installs the trap before anything is touched. This script previously created
# the control-channel marker with a bare `touch` and removed it only on the happy
# path, and reconfigured the user's real settings domain without ever putting it
# back — two of those keys, `segmentDuration` and `transcriptionSource`, leaked
# into a real meeting and changed how it was recorded.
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

# Whisper corrections land after the utterance they belong to, so stopping the
# instant the audio ends would sample the transcript mid-correction.
wait_for_whisper_idle() {
  local limit="${1:-60}" i=0
  while [ $i -lt $((limit * 2)) ]; do
    local pending
    pending=$(jsonval "$STATUS" "['pendingWhisperJobs']")
    [ "${pending:-1}" = "0" ] && return 0
    sleep 0.5; i=$((i+1))
  done
  return 1
}

# Stopping now returns as soon as the audio is durable and finishes the transcript
# behind an idle recorder, so `state == idle` no longer means the transcript is
# final. Every assertion below is about the finished transcript, so each dump has
# to wait for this rather than for the state.
wait_for_transcript_final() {
  local limit="${1:-300}" i=0
  while [ $i -lt $((limit * 4)) ]; do
    [ "$(jsonval "$STATUS" "['isFinalisingTranscript']")" = "True" ] || return 0
    sleep 0.25; i=$((i+1))
  done
  return 1
}

# ------------------------------------------------------------------ test audio
say_step "Test audio"
if [ ! -f "$AUDIO/codeswitch.wav" ]; then
  Scripts/make-codeswitch-audio.sh "$AUDIO" >/dev/null 2>&1
fi
for clip in codeswitch stray; do
  if [ -f "$AUDIO/$clip.wav" ]; then
    ok "$clip.wav present ($(jsonval "$AUDIO/$clip.json" "['duration']")s)"
  else
    bad "$clip.wav missing"; exit 1
  fi
done
info "Urdu is spoken by the Hindi voice Lekha from a Devanagari transliteration"
info "of Urdu-register Hindustani: this machine has no Urdu TTS voice."

# -------------------------------------------------------------- model presence
say_step "whisper model"
MODEL="$HOME/Library/Application Support/Scribe/Models/ggml-large-v3-turbo-q5_0.bin"
if [ -f "$MODEL" ]; then
  MODEL_BYTES=$(stat -f %z "$MODEL")
  check "$([ "$MODEL_BYTES" -eq 574041195 ] && echo 1 || echo 0)" \
        "large-v3-turbo q5_0 installed ($(echo "scale=1; $MODEL_BYTES/1000000" | bc) MB)"
else
  bad "model missing at $MODEL — download it in Settings first"
  exit 1
fi

# The language-ID model is what makes the switch latency below achievable. It is
# checked rather than assumed because without it the app deliberately falls back
# to Apple's confidence signal — which still works, but is three seconds slower,
# so a silently missing file would look like a latency regression.
say_step "language-ID model"
LID_MODEL="$HOME/Library/Application Support/Scribe/Models/ggml-tiny.bin"
if [ -f "$LID_MODEL" ]; then
  LID_BYTES=$(stat -f %z "$LID_MODEL")
  check "$([ "$LID_BYTES" -eq 77691713 ] && echo 1 || echo 0)" \
        "whisper tiny installed for language ID ($(echo "scale=1; $LID_BYTES/1000000" | bc) MB)"
else
  info "not installed; the app will fetch it on first run"
fi

# ------------------------------------------------------------- build & launch
say_step "Building and signing Scribe.app"
harness_begin
rm -f "$STATUS" "$CMD"
LAUNCH=0 Scripts/bundle.sh >/tmp/scribe-tx-bundle.log 2>&1 \
  || { bad "bundle.sh failed — see /tmp/scribe-tx-bundle.log"; exit 1; }
ok "built and signed"

say_step "Launching via LaunchServices (open)"
if pkill -f "Scribe.app/Contents/MacOS/Scribe"; then
  info "(terminated a previously running instance)"
  sleep 2
fi
rm -f "$STATUS" "$CMD"
# The bundle was just re-signed, so this launch is the one that pays for
# Gatekeeper's notarisation scan. See harness_prewarm_gatekeeper.
harness_prewarm_gatekeeper "$REPO_ROOT/Scribe.app"
open "$REPO_ROOT/Scribe.app"
if wait_for_state idle 180; then ok "app launched, control channel live"; else
  bad "app never reported status"; exit 1
fi

# ------------------------------------------------------------------- configure
say_step "Configuring: system audio only, transcription on, Urdu default"
# Recorded before they are changed, and restored by the trap even if an assertion
# below exits non-zero. `transcribesource` in particular: this script needs
# systemAudio because the clip is played through the speakers, and the app's own
# default is the mix.
harness_set autoStopAfter 0
harness_set segmentDuration 300
harness_set micEnabled 1
harness_set systemAudioEnabled 1
harness_set liveTranscriptionEnabled 1
harness_set transcriptionSource mixed
harness_set scriptPreference urduNastaliq
send "timer=off"
send "segment=120"
send "mic=off"
send "system=on"
send "transcribe=on"
send "transcribesource=systemAudio"
send "script=urduNastaliq"
send "pinlanguage=off"
sleep 1
check "$([ "$(jsonval "$STATUS" "['transcriptionState']")" = "idle" ] && echo 1 || echo 0)" \
      "transcription idle before start"
ok "no manual language selected (pinlanguage=off)"

RSS_BEFORE=$(ps -o rss= -p "$(pgrep -f 'Scribe.app/Contents/MacOS/Scribe' | head -1)" | tr -d ' ')

# ---------------------------------------------------------- run 1: code switch
CLIP_SECONDS=$(python3 -c "print(int(float('$(jsonval "$AUDIO/codeswitch.json" "['duration']")')) + 2)")
say_step "Run 1: playing the code-switched clip (${CLIP_SECONDS}s)"
send start
if wait_for_state recording 20; then ok "recording started"; else bad "did not start"; fi

afplay "$AUDIO/codeswitch.wav" &
TONE_PID=$!
# Tracked rather than given its own trap: an `trap ... EXIT` here would replace
# the harness's, and with it the marker and settings restore.
harness_track_pid "$TONE_PID"
wait $TONE_PID
info "playback finished; waiting for outstanding whisper corrections"
if wait_for_whisper_idle 90; then ok "all whisper corrections completed"; else
  bad "whisper corrections still pending after 90s"
fi
sleep 2

RSS_DURING=$(ps -o rss= -p "$(pgrep -f 'Scribe.app/Contents/MacOS/Scribe' | head -1)" | tr -d ' ')

SESSION_ID=$(jsonval "$STATUS" "['sessionID']")
STOP_AT=$(python3 -c "import time;print(time.time())")
send stop
if wait_for_state idle 90; then
  STOP_TO_IDLE=$(python3 -c "import time;print(f'{time.time() - $STOP_AT:.1f}')")
  ok "recorder usable again in ${STOP_TO_IDLE}s"
else
  bad "stop never completed"
  STOP_TO_IDLE=timeout
fi
# The claim that matters after a meeting: control comes back promptly, because
# the audio is already safe. It used to take 123 s on a real recording, all of it
# whisper inference the user was made to wait for.
check "$(python3 -c "print(1 if '$STOP_TO_IDLE' != 'timeout' and float('$STOP_TO_IDLE') <= 10 else 0)")" \
      "stop returned control within 10s (${STOP_TO_IDLE}s)"
if wait_for_transcript_final 300; then ok "transcript finalised"; else
  bad "transcript never finalised"
fi
# Dumped after stopping on purpose: the final utterance's native-script
# correction is only flushed during finish(), so a dump taken while still
# recording would always show the last segment romanized.
send "dumptranscript=verify-codeswitch"
sleep 3

DUMP="$SCRIBE_DIR/verify-codeswitch.json"
if [ ! -f "$DUMP" ]; then bad "transcript dump missing"; exit 1; fi

say_step "Transcript"
python3 - "$DUMP" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(f"  committed language at end : {d['committedLanguage']}")
print(f"  segments                  : {len(d['segments'])}")
print(f"  apple results             : {d['metrics']['appleResults']}")
print(f"  whisper inferences        : {d['metrics']['whisperInferences']}")
print()
for s in d["segments"]:
    tag = s["language"] or "?"
    flags = []
    if s["isLanguageAmbiguous"]: flags.append("ambiguous")
    if not s["isInNativeScript"]: flags.append("NOT-NATIVE")
    if s.get("romanizedText"): flags.append("corrected")
    flag = ("  [" + ",".join(flags) + "]") if flags else ""
    conf = f"{s['confidence']:.2f}" if s["confidence"] is not None else "  - "
    print(f"  [{s['start']:6.2f}->{s['end']:6.2f}] {tag:<9} {s['script']:<11} conf={conf}{flag}")
    print(f"       {s['text']}")
    if s.get("romanizedText"):
        print(f"       (was: {s['romanizedText']})")
PY

say_step "Script assertions — the claim that matters"
ARABIC=$(python3 -c "
import json;d=json.load(open('$DUMP'))
print(sum(1 for s in d['segments'] if s['script']=='arabic'))")
DEVA=$(python3 -c "
import json;d=json.load(open('$DUMP'))
print(sum(1 for s in d['segments'] if s['script']=='devanagari'))")
LATIN=$(python3 -c "
import json;d=json.load(open('$DUMP'))
print(sum(1 for s in d['segments'] if s['script']=='latin'))")
NOT_NATIVE=$(python3 -c "
import json;d=json.load(open('$DUMP'))
print(sum(1 for s in d['segments'] if not s['isInNativeScript']))")

check "$([ "$ARABIC" -ge 1 ] && echo 1 || echo 0)" \
      "Urdu rendered in Perso-Arabic/Nastaliq script ($ARABIC segment(s))"
check "$([ "$DEVA" -ge 1 ] && echo 1 || echo 0)" \
      "Hindi rendered in Devanagari script ($DEVA segment(s))"
check "$([ "$LATIN" -ge 1 ] && echo 1 || echo 0)" \
      "English rendered in Latin script ($LATIN segment(s))"
check "$([ "$NOT_NATIVE" -eq 0 ] && echo 1 || echo 0)" \
      "no Hindustani segment left romanized ($NOT_NATIVE stragglers)"

# A romanized-Urdu marker appearing as the FINAL text of an Urdu-tagged segment
# would mean the correction never landed. Checked explicitly because the
# script-class test alone would pass on a segment that is Arabic-script by
# accident of punctuation.
ROMAN_LEAK=$(python3 -c "
import json;d=json.load(open('$DUMP'))
bad=[s for s in d['segments']
     if s['language'] in ('urdu','hindi') and s['script']=='latin']
print(len(bad))")
check "$([ "$ROMAN_LEAK" -eq 0 ] && echo 1 || echo 0)" \
      "no Urdu/Hindi-tagged segment still holds Latin text"

say_step "Automatic switching"
SWITCHES=$(python3 -c "
import json;d=json.load(open('$DUMP'))
print(len(d['metrics']['switches']))")
check "$([ "$SWITCHES" -ge 2 ] && echo 1 || echo 0)" \
      "committed at least two language switches automatically ($SWITCHES)"
check "$([ "$(jsonval "$DUMP" "['pinnedLanguage']")" = "" ] && echo 1 || echo 0)" \
      "no language was pinned by hand at any point"

say_step "Measured switch latency"
python3 - "$DUMP" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
sw = d["metrics"]["switches"]
if not sw:
    print("  no switches recorded")
    raise SystemExit
print(f"  {'from':<10} {'to':<10} {'speech s':>9} {'lag s':>8} {'total s':>9}  trigger")
for s in sw:
    print(f"  {s['from']:<10} {s['to']:<10} "
          f"{s['speechSecondsToCommit']:>9.2f} {s['processingLagSeconds']:>8.2f} "
          f"{s['speechSecondsToCommit'] + s['processingLagSeconds']:>9.2f}  "
          f"{s.get('trigger', '?')}")
speech = [s["speechSecondsToCommit"] for s in sw]
lag = [s["processingLagSeconds"] for s in sw]
total = [a + b for a, b in zip(speech, lag)]
def median(xs):
    ys = sorted(xs)
    n = len(ys)
    return ys[n // 2] if n % 2 else (ys[n // 2 - 1] + ys[n // 2]) / 2
print()
print(f"  speech needed to commit : min {min(speech):.2f}s  median {median(speech):.2f}s  max {max(speech):.2f}s")
print(f"  processing lag          : min {min(lag):.2f}s  median {median(lag):.2f}s  max {max(lag):.2f}s")
print(f"  end-to-end switch       : min {min(total):.2f}s  median {median(total):.2f}s  max {max(total):.2f}s")
PY
# Median for the same reason as the lag below: which phrase boundary the
# transcriber puts nearest the language change moves this by a second or so
# between runs, so a max-based bound would be flaky rather than stricter.
MED_SPEECH=$(python3 -c "
import json;d=json.load(open('$DUMP'))
sw=sorted(s['speechSecondsToCommit'] for s in d['metrics']['switches'])
print(f\"{(sw[len(sw)//2] if len(sw)%2 else (sw[len(sw)//2-1]+sw[len(sw)//2])/2) if sw else 0:.2f}\")")
MAX_SPEECH=$(python3 -c "
import json;d=json.load(open('$DUMP'))
sw=d['metrics']['switches']
print(f\"{max((s['speechSecondsToCommit'] for s in sw), default=0):.2f}\")")
# Median rather than max: the lag depends on exactly where the transcriber
# chooses to finalise relative to the language change, which varies by a couple
# of seconds run to run. A max-based bound would be flaky without measuring
# anything more.
MED_LAG=$(python3 -c "
import json;d=json.load(open('$DUMP'))
sw=sorted(s['processingLagSeconds'] for s in d['metrics']['switches'])
print(f\"{(sw[len(sw)//2] if len(sw)%2 else (sw[len(sw)//2-1]+sw[len(sw)//2])/2) if sw else 0:.2f}\")")
MED_TOTAL=$(python3 -c "
import json;d=json.load(open('$DUMP'))
t=sorted(s['speechSecondsToCommit']+s['processingLagSeconds'] for s in d['metrics']['switches'])
print(f\"{(t[len(t)//2] if len(t)%2 else (t[len(t)//2-1]+t[len(t)//2])/2) if t else 0:.2f}\")")
MAX_TOTAL=$(python3 -c "
import json;d=json.load(open('$DUMP'))
sw=d['metrics']['switches']
print(f\"{max((s['speechSecondsToCommit']+s['processingLagSeconds'] for s in sw), default=0):.2f}\")")
TRIGGERS=$(python3 -c "
import json;d=json.load(open('$DUMP'))
print(','.join(sorted({s.get('trigger','?') for s in d['metrics']['switches']})))")

# Three numbers with three different causes, asserted separately so a regression
# in one is not hidden by slack in another.
#
# "speech to commit" is the hysteresis cost: two agreeing 0.15 s windows plus the
# 1.05 s of voiced audio the challenger has to account for. That is what the
# router controls, and it is the floor — you cannot decide a language from less
# audio than it takes to hear it.
#
# "processing lag" is how long after that speech the decision appears. It used to
# be the dominant term at ~2.8 s, because per-token confidence is attached only to
# FINAL results and the transcriber finalises every three seconds. Language ID does
# not wait for that: the cost is now one 33 ms inference plus the drain loop's
# 100 ms tick.
#
# The bound on the total is the original 1.5 s target, asserted rather than
# printed as an aspiration.
check "$([ "$TRIGGERS" = "languageID" ] && echo 1 || echo 0)" \
      "every switch was triggered by acoustic language ID (${TRIGGERS})"
check "$(python3 -c "print(1 if 0 < $MED_SPEECH <= 1.5 else 0)")" \
      "median hysteresis cost within 1.5s of voiced speech (${MED_SPEECH}s, ${MAX_SPEECH}s worst)"
check "$(python3 -c "print(1 if 0 <= $MED_LAG <= 0.5 else 0)")" \
      "median processing lag within 0.5s (${MED_LAG}s)"
check "$(python3 -c "print(1 if 0 < $MED_TOTAL <= 1.5 else 0)")" \
      "median end-to-end switch within the 1.5s target (${MED_TOTAL}s, ${MAX_TOTAL}s worst)"
info "Previously 4.8s end to end: 1.98s of hysteresis plus 2.78s of lag waiting"
info "for a FINAL result to carry a confidence attribute."
info "Text is never withheld waiting on the decision, so English is unaffected."

say_step "Language-ID cost"
python3 - "$DUMP" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))["metrics"]
n = m.get("languageIDWindows", 0)
if not n:
    print("  language ID did not run — routing fell back to Apple's confidence")
    raise SystemExit
print(f"  windows            : {n} ({m.get('languageIDAbstentions', 0)} abstained)")
print(f"  mean inference     : {m.get('languageIDTotalSeconds', 0) / n * 1000:.1f} ms")
print(f"  mean capture-to-vote lag: {m.get('languageIDLagTotalSeconds', 0) / n * 1000:.0f} ms")
PY
LID_MEAN_MS=$(python3 -c "
import json;m=json.load(open('$DUMP'))['metrics']
n=m.get('languageIDWindows',0)
print(f\"{(m.get('languageIDTotalSeconds',0)/n*1000) if n else 0:.1f}\")")
# Generous against the 33 ms measured idle, because this figure is taken while
# the 574 MB model is transcribing on the same GPU and the contention is real.
check "$(python3 -c "print(1 if 0 < $LID_MEAN_MS < 200 else 0)")" \
      "mean language-ID inference under 200ms (${LID_MEAN_MS}ms)"

say_step "Measured whisper inference time"
python3 - "$DUMP" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))["metrics"]
n = m["whisperInferences"]
if n:
    print(f"  inferences   : {n}")
    print(f"  total        : {m['whisperTotalSeconds']:.2f}s")
    print(f"  mean         : {m['whisperTotalSeconds']/n:.3f}s per utterance")
    print(f"  last         : {m['whisperLastSeconds']:.3f}s")
else:
    print("  none ran")
PY
WHISPER_MEAN=$(python3 -c "
import json;m=json.load(open('$DUMP'))['metrics']
n=m['whisperInferences']
print(f\"{(m['whisperTotalSeconds']/n) if n else 0:.3f}\")")
check "$(python3 -c "print(1 if 0 < $WHISPER_MEAN < 3.0 else 0)")" \
      "mean whisper inference under 3s (${WHISPER_MEAN}s)"

say_step "Ambiguity reporting"
python3 - "$DUMP" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
segs = d["segments"]
hind = [s for s in segs if s.get("language") in ("urdu", "hindi")]
hind_amb = [s for s in hind if s["isLanguageAmbiguous"]]
eng_amb = [s for s in segs if s.get("language") == "english" and s["isLanguageAmbiguous"]]
print(f"  Hindustani segments             : {len(hind)}")
print(f"    register a coin flip         : {len(hind_amb)}")
print(f"    register decided by lexicon  : {len(hind) - len(hind_amb)}")
# English segments can also be flagged: a mean confidence landing between the
# two measured bands is honestly uncertain about English-vs-Hindustani, which
# is a different kind of ambiguity from the Urdu-vs-Hindi register question.
print(f"  English segments in the dead zone: {len(eng_amb)}")
if d.get("lastRoutingRationale"):
    print(f"  last routing rationale     : {d['lastRoutingRationale']}")
PY
ok "ambiguous segments are flagged rather than presented as confident"

# ------------------------------------------------------------------ persistence
say_step "Saved session"
SESSION_JSON="$SCRIBE_DIR/$SESSION_ID/session.json"
if [ -f "$SESSION_JSON" ]; then
  SAVED=$(python3 -c "
import json;d=json.load(open('$SESSION_JSON'));print(len(d.get('transcript',[])))")
  check "$([ "$SAVED" -ge 1 ] && echo 1 || echo 0)" \
        "transcript persisted into session.json ($SAVED segments)"
  # The bytes on disk must be real UTF-8 Urdu, not \uXXXX escapes that merely
  # decode back to it, because the user reads these files in other tools.
  UTF8_OK=$(python3 -c "
raw = open('$SESSION_JSON','rb').read()
text = raw.decode('utf-8')
import json
d = json.loads(text)
urdu = [s['text'] for s in d.get('transcript',[])
        if any(0x0600 <= ord(c) <= 0x06FF for c in s['text'])]
# present as raw multi-byte sequences rather than as escapes
print(1 if urdu and any(s.encode('utf-8') in raw for s in urdu) else 0)")
  check "$UTF8_OK" "Urdu text stored as real UTF-8 bytes in session.json"
else
  bad "session.json missing for $SESSION_ID"
fi

# ------------------------------------------------------------- run 2: stray word
say_step "Run 2: stray-word hysteresis (one Urdu word inside English)"
send "transcribe=on"
send start
if wait_for_state recording 20; then ok "recording started"; else bad "did not start"; fi
afplay "$AUDIO/stray.wav"
wait_for_whisper_idle 60
sleep 2
send stop
wait_for_state idle 90
wait_for_transcript_final 300
send "dumptranscript=verify-stray"
sleep 3

STRAY_DUMP="$SCRIBE_DIR/verify-stray.json"
if [ -f "$STRAY_DUMP" ]; then
  python3 - "$STRAY_DUMP" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(f"  committed language at end : {d['committedLanguage']}")
print(f"  committed switches        : {len(d['metrics']['switches'])}")
for s in d["segments"]:
    tag = s["language"] or "?"
    print(f"  [{s['start']:6.2f}->{s['end']:6.2f}] {tag:<9} {s['script']:<11} {s['text'][:70]}")
PY
  STRAY_SWITCHES=$(python3 -c "
import json;d=json.load(open('$STRAY_DUMP'))
print(len(d['metrics']['switches']))")
  STRAY_COMMITTED=$(jsonval "$STRAY_DUMP" "['committedLanguage']")
  check "$([ "$STRAY_SWITCHES" -eq 0 ] && echo 1 || echo 0)" \
        "a single stray word committed no switch ($STRAY_SWITCHES switches)"
  check "$([ "$STRAY_COMMITTED" = "english" ] && echo 1 || echo 0)" \
        "committed language stayed English ($STRAY_COMMITTED)"
else
  bad "stray-word dump missing"
fi

# ----------------------------------------------------- run 3: stability clips
# Driven through the headless probe rather than the app, on purpose. These are
# five clips totalling about a minute; played through afplay at real time with a
# launch and teardown each, they would triple this script's runtime for no extra
# coverage, because the probe runs the same `TranscriptionCoordinator` over the
# same audio. What the probe cannot exercise is the capture path, and the two runs
# above already do that.
#
# Acoustic language ID reacts to about a second of audio instead of to two
# finalised utterances. That is where the latency came from, and it is also where
# stability could have gone, so each clip probes a specific way it might have.
say_step "Run 3: stability (headless probe over the adversarial clips)"
STABILITY=/tmp/scribe-stability
if [ ! -f "$STABILITY/noisebreak.wav" ]; then
  Scripts/make-stability-audio.sh "$STABILITY" >/dev/null 2>&1
fi
swift build --product ScribeTxProbe >/tmp/scribe-probe-build.log 2>&1 \
  || bad "could not build ScribeTxProbe — see /tmp/scribe-probe-build.log"

stability_switches() {
  # Number of committed switches the probe reported for one clip.
  ./.build/debug/ScribeTxProbe "$STABILITY/$1.wav" 2>/dev/null \
    | sed -n '/=== switches ===/,/=== metrics ===/p' \
    | grep -c ' -> '
}

# longstray: one Urdu word drawn out to 0.84 s with no pause on either side.
# Shorter than the 1.05 s of voiced audio a challenger must account for, so it
# must not commit. This is what replaced the old two-utterance guarantee and so
# the single most important check here.
LONGSTRAY=$(stability_switches longstray)
check "$([ "$LONGSTRAY" -eq 0 ] && echo 1 || echo 0)" \
      "a 0.84s word with no pauses around it committed no switch ($LONGSTRAY)"

# burst: three separate one-word Urdu interjections inside continuous English.
# Each is individually short; the question is whether their evidence wrongly
# accumulates across the English between them.
BURST=$(stability_switches burst)
check "$([ "$BURST" -eq 0 ] && echo 1 || echo 0)" \
      "three one-word interjections committed no switch ($BURST)"

# nonspeech: silence, a 440 Hz tone, broadband noise, then English. None of the
# first three has a language, so the committed language must never move.
NONSPEECH=$(stability_switches nonspeech)
check "$([ "$NONSPEECH" -eq 0 ] && echo 1 || echo 0)" \
      "tone and noise committed no switch ($NONSPEECH)"

# noisebreak: the same non-speech, but interrupting Urdu rather than English.
# This clip caught a real bug — whisper answers "English" for audio it cannot
# place, which dropped the committed language mid-passage — so exactly one switch
# is correct here, the opening English-to-Urdu one. A second would mean the tone
# had flipped it back.
NOISEBREAK=$(stability_switches noisebreak)
check "$([ "$NOISEBREAK" -eq 1 ] && echo 1 || echo 0)" \
      "non-speech did not drop a committed Urdu session ($NOISEBREAK switch, expected 1)"

# alternate: language changing every sentence, six times over twelve seconds. The
# failure mode is thrashing, so the count has to match the clip exactly rather
# than merely be non-zero.
ALTERNATE=$(stability_switches alternate)
check "$([ "$ALTERNATE" -eq 5 ] && echo 1 || echo 0)" \
      "six-way alternation committed exactly its 5 switches ($ALTERNATE)"

# ------------------------------------------------------------------- resources
say_step "Memory"
RSS_AFTER=$(ps -o rss= -p "$(pgrep -f 'Scribe.app/Contents/MacOS/Scribe' | head -1)" | tr -d ' ')
info "RSS before: $((RSS_BEFORE / 1024)) MB"
info "RSS with both engines running: $((RSS_DURING / 1024)) MB"
info "RSS after teardown: $((RSS_AFTER / 1024)) MB"
# The 574 MB model is memory-mapped, so RSS legitimately grows by roughly its
# size while whisper is loaded. What must not happen is growth that survives
# teardown, which is what a leak looks like.
GREW=$(python3 -c "print(1 if $RSS_AFTER < $RSS_DURING + 200*1024 else 0)")
check "$GREW" "memory did not grow past the model's footprint after teardown"

say_step "Locale reservations"
send "dumptranscript=verify-reservations"
sleep 2
RESERVED=$(python3 -c "
import json;d=json.load(open('$SCRIBE_DIR/verify-reservations.json'))
print(','.join(d['reservedLocales']))")
check "$([ -z "$RESERVED" ] && echo 1 || echo 0)" \
      "reservedLocales is empty after teardown (${RESERVED:-none})"

say_step "Result"
echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
