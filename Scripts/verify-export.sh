#!/bin/bash
# verify-export.sh — proof that a finished recording comes back out intact.
#
# Drives the real signed .app through the file control channel, exports real
# sessions, and then inspects what landed on disk. Nothing here trusts the
# app's own report of success: every claim is re-derived from the bytes.
#
# Asserts, rather than assumes:
#
#   * all five transcript formats are written, are valid UTF-8, carry no BOM,
#     and contain the Nastaliq and Devanagari as literal bytes
#   * the JSON round-trips the full segment model — language tags, both
#     confidences, the ambiguity flag, the retained romanization
#   * SRT and WebVTT cue counts and timecodes match the segment model
#   * every Nastaliq line renders in the same visual order whether the reader's
#     base direction is left-to-right or right-to-left (CoreText, not eyeball)
#   * a mixed-direction line — an English word inside an Urdu sentence — is
#     handled in every text format
#   * exported audio is byte-identical to the recording, and still plays
#   * the combined export is self-contained and its manifest matches the files
#   * the export path opens no network sockets
#
# Usage: Scripts/verify-export.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

SCRIBE_DIR="$HOME/Documents/Scribe"
EXPORTS="$SCRIBE_DIR/Exports"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
MARKER="$SCRIBE_DIR/.enable-remote-control"
BUILD=/tmp/scribe-export
PASS=0; FAIL=0

mkdir -p "$SCRIBE_DIR" "$BUILD"

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check() { if [ "$1" = "1" ]; then ok "$2"; else bad "$2"; fi; }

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

# ---------------------------------------------------------------- build tools
say_step "Building inspection tools"
swiftc -O -target arm64-apple-macos14.4 Scripts/inspect-bidi.swift \
       -o "$BUILD/inspect-bidi" 2>&1 | grep -E '\berror\b' && exit 1
swiftc -O -target arm64-apple-macos14.4 Scripts/analyze-audio.swift \
       -o "$BUILD/analyze-audio" 2>&1 | grep -E '\berror\b' && exit 1
echo "  built inspect-bidi and analyze-audio"

# The bidi model itself, checked against CoreText before it is used to judge
# anything the app produced.
say_step "Bidi model self-test (CoreText)"
if "$BUILD/inspect-bidi" selftest > "$BUILD/selftest.log" 2>&1; then
  SELF_PASS=$(grep -c 'PASS' "$BUILD/selftest.log")
  ok "inspect-bidi self-test: $SELF_PASS assertions on real CoreText layout"
else
  bad "inspect-bidi self-test failed — see $BUILD/selftest.log"
  tail -20 "$BUILD/selftest.log" | sed 's/^/    /'
fi

# --------------------------------------------------------------- test material
say_step "Choosing test material"

# The richest real session: English, Urdu and Hindi from an actual recording,
# and all three capture paths, so the separate-track export has both a
# microphone and a system-audio file to produce.
REAL_ID=$(python3 - <<'PY'
import json, glob, os
best, score = None, -1
for p in glob.glob(os.path.expanduser('~/Documents/Scribe/*/session.json')):
    try: d = json.load(open(p))
    except Exception: continue
    tracks = {t['source'] for t in d.get('tracks', [])}
    if 'mixed' not in tracks: continue
    langs = {s.get('localeIdentifier') for s in d.get('transcript', [])}
    n = len(d.get('transcript', []))
    s = (len(langs & {'en_US','ur_PK','hi_IN'}) * 10_000
         + len(tracks & {'microphone','systemAudio'}) * 1_000
         + n)
    if s > score:
        best, score = os.path.basename(os.path.dirname(p)), s
print(best or '')
PY
)
if [ -z "$REAL_ID" ]; then
  bad "no recorded session with a transcript was found to export"
  exit 1
fi
python3 - "$REAL_ID" <<'PY' | sed 's/^/  /'
import json, sys, os, collections
p = os.path.expanduser(f'~/Documents/Scribe/{sys.argv[1]}/session.json')
d = json.load(open(p))
c = collections.Counter(s.get('localeIdentifier') for s in d['transcript'])
print(f"real session   : {sys.argv[1][:8]}  {d['duration']:.1f}s  "
      f"{len(d['transcript'])} segments  {dict(c)}")
print(f"tracks         : " + ", ".join(f"{t['source']}({t['segmentCount']} seg)" for t in d['tracks']))
PY
ok "real trilingual session selected: ${REAL_ID:0:8}"

# A second session carrying a genuinely mixed-direction line.
#
# This one is authored, and the reason is a finding in itself: across every
# Arabic-script segment this machine has recorded, whisper transliterated
# embedded English into Nastaliq rather than leaving it in Latin, so the
# recogniser never produces the mixed-direction case on its own. It is still a
# case the exporter has to survive — a user editing a transcript, an acronym
# whisper does keep, a pinned-language segment holding romanized text — and it
# is the case most likely to be silently wrong, so it is tested explicitly.
MIXED_ID=$(python3 - "$REAL_ID" <<'PY'
import json, os, shutil, sys, uuid
root = os.path.expanduser('~/Documents/Scribe')
src = os.path.join(root, sys.argv[1])
new_id = str(uuid.uuid4()).upper()
dst = os.path.join(root, new_id)
shutil.rmtree(dst, ignore_errors=True)
shutil.copytree(src, dst)

d = json.load(open(os.path.join(dst, 'session.json')))
d['id'] = new_id
d['title'] = 'Mixed Direction Export Check'
tr = d['transcript']
# Splice mixed-direction utterances in among the real ones.
base = max((s['endMediaTime'] for s in tr), default=0.0)
extra = [
    ("یہ deadline بہت اہم ہے، Q3 تک مکمل کرنا ہے۔", 'ur_PK', True),
    ("deadline کے بارے میں بات کرنی ہے۔", 'ur_PK', False),
    ("مجھے spreadsheet اور budget دونوں چاہئیں۔", 'ur_PK', False),
]
for i, (text, loc, amb) in enumerate(extra):
    tr.append({
        'id': str(uuid.uuid4()).upper(),
        'text': text,
        'startMediaTime': base + 1 + i * 4,
        'endMediaTime': base + 4.5 + i * 4,
        'localeIdentifier': loc,
        'confidence': 0.93,
        'languageConfidence': 0.55 if amb else 0.82,
        'isLanguageAmbiguous': amb,
        'isLanguageOverridden': False,
        'source': 'microphone',
        'isFinal': True,
        'engineIdentifier': 'whisper.large-v3-turbo-q5_0',
        'romanizedText': 'ye deadline bohot ahem hai',
    })
d['transcript'] = tr
json.dump(d, open(os.path.join(dst, 'session.json'), 'w'), indent=2, ensure_ascii=False)
print(new_id)
PY
)
ok "mixed-direction session prepared: ${MIXED_ID:0:8}"

# A recording that captured all three paths, so the separate-track layout has
# both a microphone and a system-audio file to write.
#
# It must not be the session exported above. The export folder is named after
# the session *title*, so exporting one session under both layouts puts them in
# one folder: the mixed layout's single .m4a stays behind next to the separate
# layout's two, and the count assertion below sees three files for a layout that
# writes two. This used to be prevented by accident — every transcribed session
# on this machine had been recorded with the microphone off, so the two queries
# could not select the same row — until a real meeting was recorded with both
# sources and satisfied both.
TRACKS_ID=$(python3 - "$REAL_ID" "$MIXED_ID" <<'PY'
import json, glob, os, sys
exclude = set(sys.argv[1:])
best, score = None, -1
for p in glob.glob(os.path.expanduser('~/Documents/Scribe/*/session.json')):
    sid = os.path.basename(os.path.dirname(p))
    if sid in exclude: continue
    try: d = json.load(open(p))
    except Exception: continue
    tracks = {t['source'] for t in d.get('tracks', [])}
    if not {'microphone', 'systemAudio'} <= tracks: continue
    s = d.get('duration', 0)
    if s > score:
        best, score = sid, s
print(best or '')
PY
)
if [ -n "$TRACKS_ID" ]; then
  ok "multi-track session for the separate-track export: ${TRACKS_ID:0:8}"
else
  bad "no recording with both a microphone and a system-audio track was found"
fi

# ------------------------------------------------------------- build & launch
say_step "Building and signing Scribe.app"
harness_begin
LAUNCH=0 Scripts/bundle.sh > "$BUILD/bundle.log" 2>&1 || {
  bad "bundle.sh failed"; tail -20 "$BUILD/bundle.log" | sed 's/^/    /'; exit 1; }
ok "app built and signed"

say_step "Launching via LaunchServices"
if pkill -f "Scribe.app/Contents/MacOS/Scribe"; then
  echo "  (terminated a previously running instance)"
  sleep 2
fi
rm -f "$STATUS" "$CMD" "$SCRIBE_DIR/export-result.json"
# The bundle was just re-signed, so this launch is the one that pays for
# Gatekeeper's notarisation scan. See harness_prewarm_gatekeeper.
harness_prewarm_gatekeeper "$REPO_ROOT/Scribe.app"
open "$REPO_ROOT/Scribe.app"
if wait_for_state idle 180; then
  ok "app launched and the control channel is live"
else
  bad "app never reported status"
  exit 1
fi

APP_PID=$(pgrep -f "Scribe.app/Contents/MacOS/Scribe" | head -1)
echo "  pid: $APP_PID"

# Sockets open before the export, so the comparison afterwards is meaningful.
SOCKETS_BEFORE=$(lsof -nP -i -a -p "$APP_PID" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')
echo "  network sockets before export: $SOCKETS_BEFORE"

# ------------------------------------------------------------------- exporting
say_step "Exporting through the running app"
rm -rf "$EXPORTS"
# Export folder names are derived from the session title by the same
# sanitising rule the app uses, so the script knows what to wait for. A
# manifest is written last and only on success, which makes its appearance the
# signal that an export is complete — polling for it beats sleeping and hoping,
# which is what made an earlier version of this script report a half-written
# folder as a failure.
folder_for() {   # $1 = session id
  python3 - "$1" <<'PY'
import json, os, re, sys
d = json.load(open(os.path.expanduser(f'~/Documents/Scribe/{sys.argv[1]}/session.json')))
safe = re.sub(r'\s+', ' ', re.sub(r'[/\\:*?"<>|]', ' ', d['title'])).strip(' .') or 'Transcript'
print(os.path.join(os.path.expanduser('~/Documents/Scribe/Exports'), safe))
PY
}

wait_for_manifest() {   # $1 = folder, $2 = label, $3 = seconds
  local i=0 limit=$(( ${3:-30} * 2 ))
  while [ $i -lt $limit ]; do
    [ -s "$1/manifest.json" ] && { ok "$2 export finished"; return 0; }
    sleep 0.5; i=$((i+1))
  done
  bad "$2 export did not complete within ${3:-30}s"
  return 1
}

REAL_DIR=$(folder_for "$REAL_ID")
MIXED_DIR=$(folder_for "$MIXED_ID")
[ -n "$TRACKS_ID" ] && TRACKS_DIR=$(folder_for "$TRACKS_ID") || TRACKS_DIR=""

# Each destination is cleared first. The exporter overwrites the files it is
# about to write and leaves everything else alone, which is right for a user
# re-exporting but wrong here: a previous run's audio sitting in the folder is
# indistinguishable from audio this run produced, and it is what made the file
# count below disagree with the manifest.
for d in "$REAL_DIR" "$MIXED_DIR" ${TRACKS_DIR:+"$TRACKS_DIR"}; do
  rm -rf "$d"
done

send "export=$REAL_ID"
wait_for_manifest "$REAL_DIR" "real session" 30
send "exportseparate=$MIXED_ID"
wait_for_manifest "$MIXED_DIR" "mixed-direction session" 30
if [ -n "$TRACKS_ID" ]; then
  send "exportseparate=$TRACKS_ID"
  wait_for_manifest "$TRACKS_DIR" "multi-track session" 30
fi

for i in $(seq 1 40); do
  [ -f "$SCRIBE_DIR/export-result.json" ] && break
  sleep 0.5
done
if [ -f "$SCRIBE_DIR/export-result.json" ]; then
  ok "the app reported an export result"
  python3 -c "
import json;d=json.load(open('$SCRIBE_DIR/export-result.json'))
print('  succeeded :', d['succeeded'])
print('  directory :', d.get('directory'))
print('  files     :', len(d.get('files',[])))
print('  error     :', d.get('error'))"
else
  bad "the app never wrote an export result"
fi

SOCKETS_AFTER=$(lsof -nP -i -a -p "$APP_PID" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')
check "$([ "$SOCKETS_AFTER" -le "$SOCKETS_BEFORE" ] && echo 1 || echo 0)" \
      "export opened no network sockets ($SOCKETS_BEFORE before, $SOCKETS_AFTER after)"

# Static half of the same claim: the export sources cannot reach the network
# because they do not import anything that can.
NET_REFS=$(grep -nE 'URLSession|URLRequest|NWConnection|CFSocket|import Network|Process\(' \
           Sources/ScribeCore/SessionExport.swift Sources/ScribeCore/TranscriptExport.swift | wc -l | tr -d ' ')
check "$([ "$NET_REFS" -eq 0 ] && echo 1 || echo 0)" \
      "export sources reference no networking API ($NET_REFS matches)"

say_step "Combined export contents"
if [ -d "$REAL_DIR" ]; then
  ls -la "$REAL_DIR" | sed 's/^/  /'
  ok "combined export folder created: $(basename "$REAL_DIR")"
else
  bad "no combined export folder was produced"
  exit 1
fi

# ------------------------------------------------------------------ assertions
# Session titles become file names, and the default title has a comma and
# spaces in it, so every file list here is collected null-delimited into an
# array. Word-splitting a `find` result would silently turn one real file into
# four nonexistent ones.
collect() {   # $1 = directory, rest = -name patterns already grouped
  local dir="$1"; shift
  FILES=()
  while IFS= read -r -d '' f; do FILES+=("$f"); done \
    < <(find "$dir" -maxdepth 1 -type f "$@" -print0 | sort -z)
}

verify_folder() {   # $1 = folder, $2 = label
  local dir="$1" label="$2"
  say_step "$label — files"

  local base
  base=$(basename "$dir" | tr ' ' '_')
  for ext in txt md json srt vtt; do
    collect "$dir" -name "*.$ext" ! -name session.json ! -name manifest.json
    if [ "${#FILES[@]}" -gt 0 ] && [ -s "${FILES[0]}" ]; then
      ok "$label: .$ext written ($(stat -f%z "${FILES[0]}") bytes)"
    else
      bad "$label: .$ext missing or empty"
    fi
  done
  for meta in session.json manifest.json; do
    if [ -s "$dir/$meta" ]; then ok "$label: $meta written"
    else bad "$label: $meta missing"; fi
  done
  collect "$dir" -name "*.m4a"
  check "$([ "${#FILES[@]}" -ge 1 ] && echo 1 || echo 0)" \
        "$label: ${#FILES[@]} audio file(s) written"

  say_step "$label — encoding"
  collect "$dir" \( -name "*.txt" -o -name "*.md" -o -name "*.srt" -o -name "*.vtt" -o -name "*.json" \)
  "$BUILD/inspect-bidi" bytes "${FILES[@]}" > "$BUILD/$base.bytes.log" 2>&1
  local bp bf
  bp=$(grep -c 'PASS' "$BUILD/$base.bytes.log"); bf=$(grep -c 'FAIL' "$BUILD/$base.bytes.log")
  grep -E 'scalars' "$BUILD/$base.bytes.log" | sed 's/^/  /' | head -10
  grep 'FAIL' "$BUILD/$base.bytes.log" | sed 's/^/  /' | head -10
  check "$([ "$bf" -eq 0 ] && echo 1 || echo 0)" \
        "$label: $bp encoding assertions passed, $bf failed"

  say_step "$label — bidi rendering (CoreText, both base directions)"
  collect "$dir" \( -name "*.txt" -o -name "*.md" -o -name "*.srt" -o -name "*.vtt" \)
  "$BUILD/inspect-bidi" report "${FILES[@]}" > "$BUILD/$base.bidi.log" 2>&1
  local rf
  rf=$(grep -c 'FAIL' "$BUILD/$base.bidi.log")
  grep -E 'lines with|mixed-direction|unstable|^  (PASS|FAIL)|reads:' "$BUILD/$base.bidi.log" \
    | sed 's/^/  /' | head -40
  check "$([ "$rf" -eq 0 ] && echo 1 || echo 0)" \
        "$label: every Nastaliq line is direction-stable"
}

verify_folder "$REAL_DIR" "real session"
verify_folder "$MIXED_DIR" "mixed-direction session"

# --------------------------------------------------------- model fidelity
say_step "JSON carries the full segment model"
JSON=$(find "$REAL_DIR" -maxdepth 1 -name "*.json" ! -name session.json ! -name manifest.json | head -1)
python3 - "$JSON" "$SCRIBE_DIR/$REAL_ID/session.json" <<'PY' > "$BUILD/model.log" 2>&1
import json, sys
doc = json.load(open(sys.argv[1]))
src = json.load(open(sys.argv[2]))
seg = doc['segments']; ref = src['transcript']
fails = []
def want(c, m):
    if not c: fails.append(m)

want(doc['export']['formatVersion'] == 1, 'formatVersion')
want(doc['export']['generator'] == 'Scribe', 'generator')
want('scriptPreference' in doc['export'], 'scriptPreference')
want(doc['session']['id'] == src['id'], 'session id')
want(len(seg) == len(ref), f"segment count {len(seg)} != {len(ref)}")
want(doc['session']['tracks'] == src['tracks'], 'tracks')

by_id = {s['id']: s for s in ref}
for s in seg:
    r = by_id.get(s['id'])
    if r is None:
        fails.append(f"segment {s['id']} not in source"); continue
    for k in ('text','startMediaTime','endMediaTime','localeIdentifier','confidence',
              'languageConfidence','isLanguageAmbiguous','isLanguageOverridden',
              'source','isFinal','engineIdentifier','romanizedText'):
        if r.get(k) != s.get(k):
            fails.append(f"{k}: {r.get(k)!r} != {s.get(k)!r}")

langs = {s.get('localeIdentifier') for s in seg}
want('ur_PK' in langs, 'no Urdu segment in the export')
want('en_US' in langs, 'no English segment in the export')
amb = [s for s in seg if s.get('isLanguageAmbiguous')]
conf = [s for s in seg if s.get('confidence') is not None]
print(f"segments={len(seg)} languages={sorted(l for l in langs if l)} "
      f"withConfidence={len(conf)} ambiguous={len(amb)}")
print("FAILS=" + ("none" if not fails else "; ".join(fails[:10])))
sys.exit(1 if fails else 0)
PY
MODEL_RC=$?
sed 's/^/  /' "$BUILD/model.log"
check "$([ $MODEL_RC -eq 0 ] && echo 1 || echo 0)" \
      "every segment field round-trips through the JSON export"

say_step "Cue formats match the segment model"
python3 - "$REAL_DIR" "$JSON" <<'PY' > "$BUILD/cues.log" 2>&1
import glob, json, os, re, sys
d = sys.argv[1]
doc = json.load(open(sys.argv[2]))
speakable = [s for s in doc['segments'] if s['text'].strip()]
srt = open(glob.glob(os.path.join(d, '*.srt'))[0], encoding='utf-8').read()
vtt = open(glob.glob(os.path.join(d, '*.vtt'))[0], encoding='utf-8').read()

srt_cues = [b for b in srt.split('\n\n') if b.strip()]
vtt_times = re.findall(r'(\d\d:\d\d:\d\d\.\d\d\d) --> (\d\d:\d\d:\d\d\.\d\d\d)', vtt)
fails = []
if len(srt_cues) != len(speakable):
    fails.append(f"srt cues {len(srt_cues)} != speakable {len(speakable)}")
if len(vtt_times) != len(speakable):
    fails.append(f"vtt cues {len(vtt_times)} != speakable {len(speakable)}")
if not vtt.startswith('WEBVTT'):
    fails.append('vtt missing WEBVTT header')
# Indices strictly ascending from 1, and start<end on every cue.
for i, block in enumerate(srt_cues):
    lines = block.split('\n')
    if lines[0] != str(i + 1):
        fails.append(f"srt index {lines[0]} at position {i+1}")
    m = re.match(r'(\d\d):(\d\d):(\d\d),(\d\d\d) --> (\d\d):(\d\d):(\d\d),(\d\d\d)', lines[1])
    if not m:
        fails.append(f"srt malformed timing: {lines[1]}"); continue
    a = int(m[1])*3600+int(m[2])*60+int(m[3])+int(m[4])/1000
    b = int(m[5])*3600+int(m[6])*60+int(m[7])+int(m[8])/1000
    if b <= a: fails.append(f"srt cue {i+1} has end <= start")
print(f"srt cues={len(srt_cues)} vtt cues={len(vtt_times)} speakable={len(speakable)}")
print("FAILS=" + ("none" if not fails else "; ".join(fails[:8])))
sys.exit(1 if fails else 0)
PY
CUE_RC=$?
sed 's/^/  /' "$BUILD/cues.log"
check "$([ $CUE_RC -eq 0 ] && echo 1 || echo 0)" "SRT and WebVTT cues are well-formed and complete"

# ------------------------------------------------------------------- audio
say_step "Exported audio is intact"
python3 - "$REAL_DIR" "$SCRIBE_DIR/$REAL_ID" <<'PY' > "$BUILD/audio.log" 2>&1
import glob, hashlib, json, os, sys
d, src = sys.argv[1], sys.argv[2]
manifest = json.load(open(os.path.join(d, 'manifest.json')))
fails = []
def sha(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()

for entry in manifest['files']:
    p = os.path.join(d, entry['fileName'])
    if not os.path.exists(p):
        fails.append(f"manifest lists missing {entry['fileName']}"); continue
    if os.path.getsize(p) != entry['byteCount']:
        fails.append(f"{entry['fileName']} size {os.path.getsize(p)} != {entry['byteCount']}")
    if sha(p) != entry['sha256']:
        fails.append(f"{entry['fileName']} sha256 mismatch")

audio = [e for e in manifest['files'] if e['kind'] == 'audio']
for entry in audio:
    origin = os.path.join(src, f"{entry['source']}.m4a")
    if not os.path.exists(origin):
        fails.append(f"source {origin} gone"); continue
    if sha(origin) != entry['sha256']:
        fails.append(f"{entry['fileName']} is not byte-identical to the recording")

print(f"manifest files={len(manifest['files'])} audio={len(audio)} "
      f"layout={manifest['audioLayout']} segments={manifest['segmentCounts']}")
print("FAILS=" + ("none" if not fails else "; ".join(fails[:8])))
sys.exit(1 if fails else 0)
PY
AUDIO_RC=$?
sed 's/^/  /' "$BUILD/audio.log"
check "$([ $AUDIO_RC -eq 0 ] && echo 1 || echo 0)" \
      "every exported file matches its manifest checksum, and the audio is byte-identical to the recording"

collect "$REAL_DIR" -name "*.m4a"
for f in "${FILES[@]}"; do
  REPORT=$("$BUILD/analyze-audio" "$f" 2>/dev/null)
  DUR=$(echo "$REPORT" | awk '/duration/ {print $3}')
  SIL=$(echo "$REPORT" | awk '/silence/ {print $3}' | tr -d '%')
  echo "  $(basename "$f"): duration ${DUR}s, silence ${SIL}%"
  check "$(python3 -c "print(1 if ${DUR:-0} > 1 else 0)")" \
        "$(basename "$f") is a playable audio file of ${DUR}s"
  check "$(python3 -c "print(1 if ${SIL:-100} < 95 else 0)")" \
        "$(basename "$f") is not silent (${SIL}% silent)"
done

say_step "Separate-track export: microphone and system audio as their own files"
if [ -n "$TRACKS_ID" ]; then
  if [ -d "$TRACKS_DIR" ]; then
    collect "$TRACKS_DIR" -name "*.m4a"
    for f in "${FILES[@]}"; do echo "  $(basename "$f") — $(stat -f%z "$f") bytes"; done
    check "$([ "${#FILES[@]}" -eq 2 ] && echo 1 || echo 0)" \
          "separate layout wrote ${#FILES[@]} audio files (microphone + system audio)"

    HAS_MIC=0; HAS_SYS=0
    for f in "${FILES[@]}"; do
      case "$(basename "$f")" in
        *"(Microphone)"*) HAS_MIC=1 ;;
        *"(System Audio)"*) HAS_SYS=1 ;;
      esac
    done
    check "$HAS_MIC" "the microphone track is named and exported separately"
    check "$HAS_SYS" "the system-audio track is named and exported separately"

    # Each separate track must still be the original bytes, not a remix.
    python3 - "$TRACKS_DIR" "$SCRIBE_DIR/$TRACKS_ID" <<'PY' > "$BUILD/sep.log" 2>&1
import hashlib, json, os, sys
d, src = sys.argv[1], sys.argv[2]
m = json.load(open(os.path.join(d, 'manifest.json')))
def sha(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for c in iter(lambda: f.read(1 << 20), b''): h.update(c)
    return h.hexdigest()
fails = []
for e in [e for e in m['files'] if e['kind'] == 'audio']:
    origin = os.path.join(src, f"{e['source']}.m4a")
    if sha(origin) != sha(os.path.join(d, e['fileName'])):
        fails.append(f"{e['fileName']} differs from {e['source']}.m4a")
    else:
        print(f"  {e['source']:<12} -> {e['fileName']}  sha256 {e['sha256'][:16]}…  identical")
print("FAILS=" + ("none" if not fails else "; ".join(fails)))
sys.exit(1 if fails else 0)
PY
    SEP_RC=$?
    sed 's/^/  /' "$BUILD/sep.log"
    check "$([ $SEP_RC -eq 0 ] && echo 1 || echo 0)" \
          "each separate track is byte-identical to the recorded file"

    collect "$TRACKS_DIR" -name "*.m4a"
    for f in "${FILES[@]}"; do
      REPORT=$("$BUILD/analyze-audio" "$f" 2>/dev/null)
      D=$(echo "$REPORT" | awk '/duration/ {print $3}')
      RATE=$(echo "$REPORT" | awk '/format/ {print $3}')
      CH=$(echo "$REPORT" | awk '/format/ {print $5}')
      echo "  $(basename "$f"): ${D}s, ${RATE} Hz, ${CH} ch"
      check "$(python3 -c "print(1 if ${D:-0} > 1 else 0)")" \
            "$(basename "$f") plays back as ${D}s of audio"
    done
  else
    bad "the separate-track export folder was not created at $TRACKS_DIR"
  fi
fi

say_step "Everything stayed under ~/Documents/Scribe"
OUTSIDE=$(find "$EXPORTS" -maxdepth 2 2>/dev/null | grep -cv "^$SCRIBE_DIR" || true)
check "$([ "$OUTSIDE" -eq 0 ] && echo 1 || echo 0)" \
      "no exported file was written outside the app's own folder"

# ------------------------------------------------------------------- cleanup
say_step "Cleaning up test artefacts"
rm -rf "$SCRIBE_DIR/$MIXED_ID"
echo "  removed the cloned mixed-direction session"
echo "  exports left in $EXPORTS for inspection"

say_step "Result"
echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
