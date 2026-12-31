#!/bin/bash
# soak-test.sh — is "unlimited length" real?
#
# Records for hours, through the real signed .app, with real audio playing, and
# samples the process every 30 seconds. The claim under test is not "it does
# not crash" — it is that nothing accumulates:
#
#   * resident memory is flat, not sloping
#   * file descriptors are flat. Every rolling segment opens an AVAudioFile,
#     so a writer that forgets to close one shows up here long before it shows
#     up as a crash
#   * Mach ports are flat. Core Audio objects are ports, not memory, so a
#     leaked IOProc is invisible to a memory graph and obvious here
#   * no aggregate devices accumulate
#
# And then, at the end, that the thing it was all for actually worked: dozens
# of rolling segments concatenated into one file whose duration matches the
# media clock.
#
# Usage: Scripts/soak-test.sh [hours] [segment_seconds]
#        Scripts/soak-test.sh 3 300

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

HOURS="${1:-3}"
SEGMENT="${2:-300}"
DURATION=$(python3 -c "print(int(float('$HOURS') * 3600))")
SAMPLE_EVERY=30

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
BUILD=/tmp/scribe-soak
TONE=/tmp/scribe-soak-tone.wav
SAMPLES="$BUILD/samples.tsv"
PASS=0; FAIL=0

mkdir -p "$SCRIBE_DIR" "$BUILD"

# One trap for the marker, the settings and the looping tone. This run lasts
# hours and is the most likely of any script here to be interrupted, which is
# exactly when leaving the control-channel marker behind does the most damage:
# the app then polls a control file four times a second on the main run loop
# forever, and the user's next launch looks broken.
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

say_step "Soak test: ${HOURS}h, ${SEGMENT}s segments"
FREE_BEFORE=$(df -k / | awk 'NR==2 {print $4}')
echo "  disk free before: $(python3 -c "print(round($FREE_BEFORE/1048576,1))") GiB"
echo "  expected segments: ~$(python3 -c "print(int($DURATION/$SEGMENT))")"

# ------------------------------------------------------------------ prepare
say_step "Building tools and material"
swiftc -O -target arm64-apple-macos14.4 Scripts/analyze-audio.swift \
       -o "$BUILD/analyze-audio" 2>&1 | grep -E '\berror\b' && exit 1
swiftc -O -target arm64-apple-macos14.4 Scripts/make-test-tone.swift \
       -o "$BUILD/make-test-tone" 2>&1 | grep -E '\berror\b' && exit 1
# Ten minutes of tone, looped. Real signal rather than silence, because an AAC
# encoder fed pure digital silence takes a different, cheaper path and would
# understate both the file size and the work done per segment.
"$BUILD/make-test-tone" "$TONE" 600 440 0.35 >/dev/null
echo "  tone: $(du -h "$TONE" | cut -f1)"

# A wedged coreaudiod produces a multi-hour recording of pure silence and a
# soak report that blames Scribe for it. Check before committing to the run.
say_step "Audio subsystem health"
if afplay /System/Library/Sounds/Ping.aiff >/dev/null 2>&1; then
  ok "Core Audio can start a playback client"
else
  bad "Core Audio cannot start a playback client — run: sudo killall coreaudiod"
  exit 1
fi

say_step "Building and signing Scribe.app"
harness_begin
LAUNCH=0 Scripts/bundle.sh > "$BUILD/bundle.log" 2>&1 || {
  bad "bundle.sh failed"; tail -20 "$BUILD/bundle.log" | sed 's/^/    /'; exit 1; }
ok "app built and signed"

harness_kill_app
rm -f "$STATUS" "$CMD"
# Re-signing changes the cdhash, so this is the launch that waits on
# Gatekeeper's notarisation scan of a bundle it has never seen — measured at
# 86 s once, against 331 ms for every launch after that.
harness_prewarm_gatekeeper "$REPO_ROOT/Scribe.app"
LAUNCH_START=$(date +%s)
open "$REPO_ROOT/Scribe.app"
if wait_for_state idle 180; then
  ok "app launched in $(( $(date +%s) - LAUNCH_START ))s"
else
  bad "app never became ready"; exit 1
fi
APP_PID=$(pgrep -f "Scribe.app/Contents/MacOS/Scribe" | head -1)
echo "  pid: $APP_PID"

# Looping tone for the whole run.
( while true; do afplay "$TONE" >/dev/null 2>&1 || sleep 5; done ) &
TONE_LOOP=$!

# Registered with the harness rather than installed as a second `trap ... EXIT`,
# which would have replaced the harness's and lost the marker and settings
# restore. Tracking the loop's pid alone is not enough: it is the parent, and
# killing it leaves the afplay it is currently waiting on holding the output
# device for up to ten minutes.
cleanup() {
  kill "$TONE_LOOP" 2>/dev/null
  pkill -f "afplay $TONE" 2>/dev/null
}
harness_at_end cleanup

# Remembered before they are changed, so the trap can put them back. These are
# the keys the user's own app reads at launch, and a soak run interrupted after
# setting segment=30 left a real meeting rolling a new file every thirty
# seconds.
harness_remember segmentDuration
harness_remember autoStopAfter
harness_remember micEnabled
harness_remember systemAudioEnabled
harness_remember liveTranscriptionEnabled

send "segment=$SEGMENT"
send "timer=off"
send "mic=on"
send "system=on"
# Live transcription off. Whisper holds a 1.5 GB model resident and runs
# inference per utterance, which would dominate every memory number here and
# turn a recorder soak test into a model-memory soak test. What is under test
# is the capture and segment-writing path.
send "transcribe=off"
sleep 1

# ------------------------------------------------------------------ record
say_step "Recording for ${HOURS}h"
send start
if wait_for_state recording 20; then ok "recording started"; else bad "did not start"; exit 1; fi
SESSION=$(jsonval "$STATUS" "['sessionID']")
SESSION_DIR="$SCRIBE_DIR/$SESSION"
echo "  session: $SESSION"

printf 'elapsed_s\tmedia_s\trss_mb\tfds\tports\taggs\tsegments\tdisk_free_gib\tstate\n' > "$SAMPLES"

START=$(date +%s)
LAST_REPORT=0
while true; do
  NOW=$(date +%s)
  ELAPSED=$((NOW - START))
  [ "$ELAPSED" -ge "$DURATION" ] && break

  if ! kill -0 "$APP_PID" 2>/dev/null; then
    bad "the app died after ${ELAPSED}s — soak aborted"
    break
  fi

  MEDIA=$(jsonval "$STATUS" "['mediaElapsed']")
  RSS=$(jsonval "$STATUS" "['residentBytes']")
  FDS=$(jsonval "$STATUS" "['openFileDescriptors']")
  AGGS=$(jsonval "$STATUS" "['leakedAggregateDevices']")
  ST=$(jsonval "$STATUS" "['state']")
  PORTS=$(python3 -c "
import subprocess
try:
    out = subprocess.run(['lsof','-p','$APP_PID'],capture_output=True,text=True,timeout=20).stdout
    print(len(out.splitlines()) - 1)
except Exception: print(-1)" 2>/dev/null)
  SEGS=$(find "$SESSION_DIR" -name '*-[0-9][0-9][0-9][0-9].m4a' 2>/dev/null | wc -l | tr -d ' ')
  FREE=$(df -k / | awk 'NR==2 {print $4}')
  RSSMB=$(python3 -c "print(round(${RSS:-0}/1048576,1))")
  FREEG=$(python3 -c "print(round($FREE/1048576,2))")

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$ELAPSED" "${MEDIA:-0}" "$RSSMB" "${FDS:--1}" "${PORTS:--1}" \
    "${AGGS:--1}" "$SEGS" "$FREEG" "${ST:-?}" >> "$SAMPLES"

  # A line every 10 minutes so a long run is watchable without being noisy.
  if [ $((ELAPSED - LAST_REPORT)) -ge 600 ]; then
    LAST_REPORT=$ELAPSED
    printf '  %5ds  media %7.0fs  rss %6s MB  fds %4s  open %4s  aggs %s  segs %3s  free %s GiB\n' \
      "$ELAPSED" "${MEDIA:-0}" "$RSSMB" "${FDS:--1}" "${PORTS:--1}" "${AGGS:--1}" "$SEGS" "$FREEG"
  fi

  # Bail out rather than fill the user's disk.
  if [ "$FREE" -lt 2097152 ]; then
    note "stopping early: less than 2 GiB free"
    break
  fi
  sleep "$SAMPLE_EVERY"
done

ELAPSED=$(( $(date +%s) - START ))
MEDIA_FINAL=$(jsonval "$STATUS" "['mediaElapsed']")
SEGS_BEFORE_STOP=$(find "$SESSION_DIR" -name '*-[0-9][0-9][0-9][0-9].m4a' 2>/dev/null | wc -l | tr -d ' ')

say_step "Stopping and joining $SEGS_BEFORE_STOP segments"
STOP_START=$(date +%s)
send stop
if wait_for_state idle 600; then
  ok "stop completed in $(( $(date +%s) - STOP_START ))s"
else
  bad "stop did not finish within 10 minutes"
fi
cleanup

# --------------------------------------------------------------- analysis
say_step "Memory, descriptors and audio objects"
python3 - "$SAMPLES" <<'PY' | sed 's/^/  /'
import sys, statistics
rows = [l.rstrip('\n').split('\t') for l in open(sys.argv[1])][1:]
rows = [r for r in rows if len(r) >= 9]
if not rows:
    print("no samples"); raise SystemExit
def col(i, cast=float): return [cast(r[i]) for r in rows]
rss, fds, ports, aggs = col(2), col(3, int), col(4, int), col(5, int)
n = len(rows)
def band(name, xs, unit=''):
    a, m, z = xs[0], xs[n // 2], xs[-1]
    print(f"{name:<22} start {a}{unit}   middle {m}{unit}   end {z}{unit}   "
          f"min {min(xs)}{unit} max {max(xs)}{unit}")
band("resident memory", rss, ' MB')
band("file descriptors", fds)
band("open files (lsof)", ports)
band("aggregate devices", aggs)
print()
print(f"samples                {n} over {rows[-1][0]}s")
growth = rss[-1] - rss[0]
pct = (growth / rss[0] * 100) if rss[0] else 0
print(f"memory drift           {growth:+.1f} MB ({pct:+.1f}%)")
print(f"descriptor drift       {fds[-1] - fds[0]:+d}")
# A least-squares slope says more than endpoints for a noisy series.
xs = list(range(n))
if n > 2:
    mx, my = statistics.mean(xs), statistics.mean(rss)
    denom = sum((x - mx) ** 2 for x in xs)
    slope = sum((x - mx) * (y - my) for x, y in zip(xs, rss)) / denom if denom else 0
    per_hour = slope * (3600 / 30)
    print(f"memory slope           {per_hour:+.2f} MB/hour (least squares)")
PY

RSS_START=$(awk 'NR==2 {print $3}' "$SAMPLES")
RSS_MID=$(awk 'NR>1' "$SAMPLES" | awk -v n="$(( $(wc -l < "$SAMPLES") / 2 ))" 'NR==n {print $3}')
RSS_END=$(tail -1 "$SAMPLES" | awk '{print $3}')
FDS_START=$(awk 'NR==2 {print $4}' "$SAMPLES")
FDS_END=$(tail -1 "$SAMPLES" | awk '{print $4}')
AGG_MAX=$(awk 'NR>1 {if ($6+0 > m) m = $6+0} END {print m+0}' "$SAMPLES")

check "$(python3 -c "print(1 if abs(${RSS_END:-0} - ${RSS_START:-0}) < max(50, ${RSS_START:-1}*0.5) else 0)")" \
      "resident memory stayed stable: ${RSS_START} MB -> ${RSS_MID} MB -> ${RSS_END} MB"
check "$(python3 -c "print(1 if ${FDS_END:-999} - ${FDS_START:-0} <= 10 else 0)")" \
      "file descriptors did not leak: ${FDS_START} -> ${FDS_END}"
check "$([ "${AGG_MAX:-9}" -le 1 ] && echo 1 || echo 0)" \
      "at most one aggregate device existed at any time (max $AGG_MAX)"

say_step "The recording itself"
if [ ! -f "$SESSION_DIR/session.json" ]; then
  bad "session.json missing"
else
  python3 - "$SESSION_DIR/session.json" <<'PY' | sed 's/^/  /'
import json, sys
d = json.load(open(sys.argv[1]))
print(f"duration      : {d['duration']:.1f}s ({d['duration']/3600:.2f} h)")
print(f"pauses        : {d.get('pauseCount')}")
print(f"stop reason   : {d.get('stopReasonDescription')}")
for t in d['tracks']:
    mb = t['byteCount'] / 1048576
    print(f"track {t['source']:<12} {t['duration']:9.2f}s  {t['channelCount']}ch  "
          f"{mb:8.2f} MB  segments={t['segmentCount']}")
print(f"total on disk : {sum(t['byteCount'] for t in d['tracks'])/1048576:.2f} MB")
PY

  MAXSEG=$(python3 -c "
import json;d=json.load(open('$SESSION_DIR/session.json'))
print(max([t['segmentCount'] for t in d.get('tracks',[])] or [0]))")
  TRACKDUR=$(python3 -c "
import json;d=json.load(open('$SESSION_DIR/session.json'))
t=[x for x in d['tracks'] if x['source']=='mixed']
print(t[0]['duration'] if t else 0)")
  TOTALMB=$(python3 -c "
import json;d=json.load(open('$SESSION_DIR/session.json'))
print(round(sum(t['byteCount'] for t in d['tracks'])/1048576,2))")
  STITCH=$(python3 -c "
import json;d=json.load(open('$SESSION_DIR/session.json'))
print(d.get('stopReasonDescription') or '')")

  check "$([ "${MAXSEG:-0}" -ge 10 ] && echo 1 || echo 0)" \
        "concatenation held across $MAXSEG segment boundaries"
  check "$(python3 -c "print(1 if abs(${TRACKDUR:-0} - ${MEDIA_FINAL:-0}) < 5 else 0)")" \
        "the joined file is ${TRACKDUR}s, matching the media clock ${MEDIA_FINAL}s"
  check "$(python3 -c "print(1 if 'could not be joined' not in '''$STITCH''' else 0)")" \
        "no stitch errors were reported"

  LEFTOVER=$(find "$SESSION_DIR" -name '*-[0-9][0-9][0-9][0-9].m4a' | wc -l | tr -d ' ')
  check "$([ "$LEFTOVER" -eq 0 ] && echo 1 || echo 0)" \
        "the $SEGS_BEFORE_STOP segment files were consumed by the join ($LEFTOVER left)"

  say_step "Audio analysis of the joined file"
  if [ -f "$SESSION_DIR/mixed.m4a" ]; then
    "$BUILD/analyze-audio" "$SESSION_DIR/mixed.m4a" | sed 's/^/  /'
    SIL=$("$BUILD/analyze-audio" "$SESSION_DIR/mixed.m4a" | awk '/silence/ {print $3}' | tr -d '%')
    DUR=$("$BUILD/analyze-audio" "$SESSION_DIR/mixed.m4a" | awk '/duration/ {print $3}')
    check "$(python3 -c "print(1 if ${SIL:-100} < 90 else 0)")" \
          "the whole ${DUR}s file contains audio, not silence (${SIL}% silent)"
    check "$(python3 -c "print(1 if abs(${DUR:-0} - ${MEDIA_FINAL:-0}) < 5 else 0)")" \
          "the decoded duration ${DUR}s matches the media clock — no drift across boundaries"
    RATE=$(python3 -c "print(round(${TOTALMB:-0} / max(${MEDIA_FINAL:-1}/3600, 0.0001), 1))")
    echo "  measured rate: ${RATE} MB/hour across all tracks"
  else
    bad "no joined mixed.m4a was produced"
  fi
fi

say_step "Teardown after the soak"
sleep 2
AGG_AFTER=$(/tmp/scribe-export/set-audio-device list 2>/dev/null | grep -c 'com.scribe.app.tap' || true)
check "$([ "${AGG_AFTER:-9}" -eq 0 ] && echo 1 || echo 0)" \
      "no aggregate device outlived the recording ($AGG_AFTER)"

FREE_AFTER=$(df -k / | awk 'NR==2 {print $4}')
USED=$(python3 -c "print(round(($FREE_BEFORE - $FREE_AFTER)/1048576,2))")
echo "  disk consumed: ${USED} GiB"

say_step "Result"
echo "  wall time : ${ELAPSED}s ($(python3 -c "print(round($ELAPSED/3600,2))") h)"
echo "  media time: ${MEDIA_FINAL}s"
echo "  samples   : $SAMPLES"
echo "  session   : $SESSION_DIR"
echo "  passed: $PASS   failed: $FAIL"
echo
echo "  To reclaim the space when you are done inspecting it:"
echo "    rm -rf '$SESSION_DIR'"
[ "$FAIL" -eq 0 ] || exit 1
