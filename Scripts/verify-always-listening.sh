#!/bin/bash
# verify-always-listening.sh — proof that the mode records conversations and
# not silence.
#
# Drives the real signed .app through the file control channel and re-derives
# every claim from what landed on disk. The three things worth proving are the
# ones that cannot be checked by reading the code:
#
#   * quiet listening writes nothing at all — no session, no bytes
#   * speech opens a conversation, and a gap of silence closes it and saves it
#   * a second stretch of speech becomes a second, separate session
#
# and then the number that decides whether the mode is usable at all: measured
# bytes per hour of conversation, taken from the tracks it actually wrote.
#
# Retention is checked against the store rather than by waiting days: the rule
# itself is unit-tested, so what matters here is that the sessions this run
# created are tagged as always-listening and the user's own are not.
#
# Cleanup is the harness's, which matters more than usual for this script. A
# leftover marker has broken the user's app twice, so the marker is created and
# removed by a trap that fires on success, on failure and on interrupt, and
# never by a bare touch.
#
# Usage: Scripts/verify-always-listening.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
PASS=0; FAIL=0

# The gap that ends a conversation, shortened for the test. The production
# default is 25 s; waiting that out three times over would make this script
# take minutes for no extra confidence, and the gap is a setting precisely so
# that it can be driven.
GAP=8

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check() { if [ "$1" = "1" ]; then ok "$2"; else bad "$2"; fi; }
note() { printf '       %s\n' "$1"; }

send() { printf '%s\n' "$1" >> "$CMD"; sleep 0.6; }
jget() { python3 -c "
import json,sys
try: d=json.load(open('$STATUS'))
except Exception: print(''); sys.exit()
v=d.get('$1')
print('' if v is None else v)
" 2>/dev/null; }

# Session directories present before this run, so nothing else is ever touched.
BASELINE="$(mktemp)"
AFTER="$(mktemp)"

# A function, not a command string: harness_end word-splits its hook list and
# runs each entry as a single command, so anything with arguments in it would
# arrive as four broken commands.
drop_temp_files() { rm -f "$BASELINE" "$AFTER"; }
harness_at_end drop_temp_files

snapshot_sessions() { ls -d "$SCRIBE_DIR"/*/ 2>/dev/null | sort > "$1"; }

# Sessions this run created, and only those.
new_sessions() {
  snapshot_sessions "$AFTER"
  comm -13 "$BASELINE" "$AFTER"
}

# Speaks for roughly the requested number of seconds, out loud, so the
# microphone has something real to hear.
speak_for() {
  local seconds="$1" text="" i=0
  while [ $i -lt "$seconds" ]; do
    text="$text This is a test conversation for the always listening mode, sentence $i."
    i=$((i+1))
  done
  say -r 170 "$text" &
  local pid=$!
  harness_track_pid $pid
  sleep "$seconds"
  kill $pid 2>/dev/null
  wait $pid 2>/dev/null
  true
}

harness_begin
snapshot_sessions "$BASELINE"
note "$(wc -l < "$BASELINE" | tr -d ' ') sessions already in the store; none will be touched"

APP="$REPO_ROOT/Scribe.app"

# The mode has to be off at launch, or restore-on-launch would arm it before
# the test has set the gap it wants.
harness_set alwaysListeningEnabled 0
harness_set alwaysListeningSplitSilence "$GAP"
harness_remember alwaysListeningRetentionDays

harness_kill_app
harness_launch_app "$APP" "$STATUS" || { bad "the app never answered the control channel"; exit 1; }
sleep 2

say_step "The app is up and scriptable"
check "$([ -f "$STATUS" ] && echo 1 || echo 0)" "status file is being written"
note "state=$(jget state) alwaysListening=$(jget alwaysListeningMode)"

say_step "Arming the mode"
send "splitsilence=$GAP"
send "alwayslistening=on"
sleep 3
check "$([ "$(jget alwaysListeningMicOpen)" = "True" ] && echo 1 || echo 0)" \
      "the microphone is open"

# Settle before measuring. Room noise above the absolute speech floor can open
# a conversation the moment the mode arms — which is a real finding and is
# reported as one below — so the quiet measurement waits for the gate to be
# genuinely idle rather than asserting against whatever the room was doing at
# the instant the switch flipped.
OPENED_ON_ARMING=0
for _ in $(seq 1 40); do
  M="$(jget alwaysListeningMode)"
  [ "$M" = "listening" ] && break
  [ "$M" = "capturing" ] && OPENED_ON_ARMING=1
  sleep 2
done
MODE="$(jget alwaysListeningMode)"
check "$([ "$MODE" = "listening" ] && echo 1 || echo 0)" "mode settles to listening (got '$MODE')"
check "$([ "$(jget state)" = "idle" ] && echo 1 || echo 0)" \
      "the recorder itself is idle — listening is not recording"
if [ "$OPENED_ON_ARMING" = "1" ]; then
  note "NOTE: room noise opened a conversation on arming; it had to close before"
  note "      the quiet measurement could start. noiseFloor=$(jget alwaysListeningNoiseFloor)"
  note "      threshold=$(jget alwaysListeningSpeechThreshold) — the absolute floor is"
  note "      dominating the adaptive one, so the bar is not being set by this room."
fi
# Only the sessions from this settling phase, discarded or kept, are the mode's
# own doing rather than the test's; re-baseline so the counts below are clean.
snapshot_sessions "$BASELINE"
send "alwayslistening=off"
sleep 2
send "alwayslistening=on"
sleep 4

say_step "Quiet listening writes nothing"
QUIET_SECONDS=40
BEFORE_BYTES="$(du -sk "$SCRIBE_DIR" | awk '{print $1}')"
sleep "$QUIET_SECONDS"
AFTER_BYTES="$(du -sk "$SCRIBE_DIR" | awk '{print $1}')"
GREW=$((AFTER_BYTES - BEFORE_BYTES))
note "store grew ${GREW} KB over ${QUIET_SECONDS}s of quiet"
# A few KB of status-file churn is expected; audio is orders of magnitude more.
check "$([ "$GREW" -lt 200 ] && echo 1 || echo 0)" \
      "no audio written while quiet (${GREW} KB, and a conversation would be megabytes)"
check "$([ -z "$(new_sessions)" ] && echo 1 || echo 0)" "no session was created while quiet"
check "$([ "$(jget alwaysListeningConversations)" = "0" ] && echo 1 || echo 0)" \
      "no conversations captured yet"
note "noise floor=$(jget alwaysListeningNoiseFloor) threshold=$(jget alwaysListeningSpeechThreshold)"

say_step "First conversation: speech opens it"
speak_for 9 &
SPEAK=$!
sleep 5
MID_MODE="$(jget alwaysListeningMode)"
MID_STATE="$(jget state)"
note "while speaking: mode=$MID_MODE state=$MID_STATE micLevel=$(jget micLevel)"
check "$([ "$MID_MODE" = "capturing" ] && echo 1 || echo 0)" \
      "speech opened a conversation (mode=$MID_MODE)"
check "$([ "$MID_STATE" = "recording" ] && echo 1 || echo 0)" \
      "the recorder is recording (state=$MID_STATE)"
wait $SPEAK 2>/dev/null

say_step "Going quiet closes it and saves it"
sleep $((GAP + 12))
FIRST_COUNT="$(jget alwaysListeningConversations)"
note "conversations=$FIRST_COUNT discarded=$(jget alwaysListeningDiscarded) mode=$(jget alwaysListeningMode)"
check "$([ "$FIRST_COUNT" -ge 1 ] 2>/dev/null && echo 1 || echo 0)" \
      "one conversation was kept"
check "$([ "$(jget alwaysListeningMode)" = "listening" ] && echo 1 || echo 0)" \
      "back to listening, ready for the next one"

say_step "Second conversation: a separate session"
speak_for 9
sleep $((GAP + 12))
SECOND_COUNT="$(jget alwaysListeningConversations)"
note "conversations=$SECOND_COUNT"
check "$([ "$SECOND_COUNT" -ge 2 ] 2>/dev/null && echo 1 || echo 0)" \
      "the second stretch of speech became a second conversation"

say_step "Turning it off"
send "alwayslistening=off"
sleep 2
check "$([ "$(jget alwaysListeningMode)" = "off" ] && echo 1 || echo 0)" "mode is off"
check "$([ "$(jget alwaysListeningMicOpen)" = "False" ] && echo 1 || echo 0)" \
      "the microphone is closed"

say_step "What landed on disk"
NEW="$(new_sessions)"
COUNT="$(printf '%s' "$NEW" | grep -c . )"
note "$COUNT new session(s)"
check "$([ "$COUNT" -ge 2 ] 2>/dev/null && echo 1 || echo 0)" \
      "two or more distinct sessions on disk"

python3 - "$NEW" <<'PY'
import json, os, sys
dirs = [d for d in sys.argv[1].split('\n') if d.strip()]
total_bytes = total_dur = 0
print()
for d in sorted(dirs):
    meta = os.path.join(d, 'session.json')
    if not os.path.exists(meta):
        print(f"  {os.path.basename(d.rstrip('/'))}: no session.json")
        continue
    s = json.load(open(meta))
    tracks = s.get('tracks', [])
    names = [t.get('source') for t in tracks]
    audio = sum(t.get('byteCount', 0) for t in tracks)
    dur = s.get('duration') or 0
    total_bytes += audio; total_dur += dur
    print(f"  {os.path.basename(d.rstrip('/'))}")
    print(f"    origin={s.get('origin')} duration={dur:.1f}s profile={s.get('captureProfile')}")
    print(f"    tracks={names} bytes={audio}")
    if dur:
        print(f"    rate={audio/dur*3600/1e6:.1f} MB/hr")
if total_dur:
    print(f"\n  MEASURED: {total_bytes} bytes over {total_dur:.1f}s "
          f"= {total_bytes/total_dur*3600/1e6:.1f} MB per hour of conversation")
PY

say_step "Retention scoping, against the real store"
python3 - "$NEW" <<'PY'
import json, glob, os, sys
new = {os.path.basename(d.rstrip('/')) for d in sys.argv[1].split('\n') if d.strip()}
auto = manual = untagged = 0
bad = []
for p in glob.glob(os.path.expanduser('~/Documents/Scribe/*/session.json')):
    try: s = json.load(open(p))
    except Exception: continue
    sid = os.path.basename(os.path.dirname(p))
    o = s.get('origin')
    if o == 'alwaysListening':
        auto += 1
        if sid not in new: bad.append(sid)
    elif o == 'manual': manual += 1
    else: untagged += 1
print(f"  always-listening: {auto}   manual: {manual}   untagged (pre-existing): {untagged}")
print(f"  every always-listening session belongs to this run: {not bad}")
if bad: print(f"  unexpected: {bad}")
print(f"  {manual + untagged} recording(s) are outside anything retention can select")
PY

say_step "Cleaning up the sessions this run created"
for d in $NEW; do
  case "$d" in
    "$SCRIBE_DIR"/*) rm -rf "$d"; note "removed $(basename "${d%/}")" ;;
  esac
done

printf '\n\033[1m%d passed, %d failed\033[0m\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
