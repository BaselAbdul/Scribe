#!/bin/bash
# verify-timer-and-tcc.sh — the two checks that need their own app lifecycle.
#
#  1. Auto-stop timer: set a short limit, start, and confirm the recording
#     stops on its own with the timer as the recorded reason.
#  2. TCC grant survival: rebuild and re-sign (which changes the cdhash), then
#     relaunch and confirm the microphone still records without re-prompting.
#     That is the entire point of signing with a fixed certificate instead of
#     ad-hoc, so it is worth asserting rather than assuming.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
PRODUCT="${PRODUCT:-ScribeVerify}"
PASS=0; FAIL=0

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
relaunch() {
  pkill -f "Scribe.app/Contents/MacOS/Scribe" >/dev/null 2>&1 && sleep 2
  rm -f "$STATUS" "$CMD"
  # Both relaunches here follow a re-sign, so both are guaranteed to be the
  # launch that waits on Gatekeeper's notarisation scan of a bundle it has never
  # seen. Measured at over a minute on a slow network; `spctl --assess` asks
  # syspolicyd the same question up front instead of inside the wait below.
  spctl --assess --type execute "$REPO_ROOT/Scribe.app" >/dev/null 2>&1 || true
  open "$REPO_ROOT/Scribe.app"
  wait_for_state idle 180
}

touch "$SCRIBE_DIR/.enable-remote-control"

# ============================================================ 1. timer
say_step "Auto-stop timer"
LAUNCH=0 PRODUCT="$PRODUCT" Scripts/bundle.sh >/dev/null 2>&1 || { echo "build failed"; exit 1; }
relaunch || { bad "app did not launch"; exit 1; }

send "segment=60"
send "timer=8"
LIMIT=$(jsonval "$STATUS" "['segmentDuration']")
send start
if wait_for_state recording 15; then ok "started with an 8s timer"; else bad "did not start"; fi

REMAINING_EARLY=$(jsonval "$STATUS" "['remaining']")
check "$(python3 -c "print(1 if 0 < $REMAINING_EARLY <= 8.5 else 0)")" \
      "remaining time is counting down (${REMAINING_EARLY}s)"

START_TS=$(date +%s)
if wait_for_state idle 40; then
  ELAPSED=$(( $(date +%s) - START_TS ))
  ok "recording auto-stopped without being told (after ~${ELAPSED}s)"
  check "$(python3 -c "print(1 if $ELAPSED <= 20 else 0)")" \
        "auto-stop happened near the 8s limit, not at some later point"
else
  bad "recording never auto-stopped"
fi

NEWEST=$(ls -td "$SCRIBE_DIR"/*/ 2>/dev/null | head -1)
if [ -f "$NEWEST/session.json" ]; then
  REASON=$(python3 -c "import json;print(json.load(open('$NEWEST/session.json')).get('stopReasonDescription',''))")
  DUR=$(python3 -c "import json;print(json.load(open('$NEWEST/session.json')).get('duration',0))")
  echo "  session stopReason : $REASON"
  echo "  session duration   : $DUR s"
  check "$(python3 -c "print(1 if 'Timer' in '''$REASON''' else 0)")" \
        "stop reason recorded as the timer elapsing"
  check "$(python3 -c "print(1 if 6 <= $DUR <= 12 else 0)")" \
        "recorded duration ~8s as the timer specified (${DUR}s)"
else
  bad "no session written by the timer run"
fi

# The auto-stop limit is a budget of *recorded* time, so pausing must not eat
# into it. This regressed once: the timer was scheduled against the wall clock
# from a media-time budget and pause left it armed, firing it early by exactly
# the pause duration.
say_step "Pausing does not consume the timer budget"
send "timer=12"
send start
if wait_for_state recording 15; then
  sleep 4
  send pause
  wait_for_state paused 10 >/dev/null
  sleep 7                              # longer than the remaining 8s budget
  STILL=$(state)
  check "$(python3 -c "print(1 if '''$STILL''' == 'paused' else 0)")" \
        "still paused after idling past the wall-clock deadline (state=$STILL)"
  send resume
  if wait_for_state recording 10; then
    MED=$(jsonval "$STATUS" "['mediaElapsed']")
    echo "  media elapsed at resume: ${MED}s of a 12s budget"
    if wait_for_state idle 40; then
      NEW=$(ls -td "$SCRIBE_DIR"/*/ 2>/dev/null | head -1)
      D=$(python3 -c "import json;print(json.load(open('$NEW/session.json')).get('duration',0))")
      R=$(python3 -c "import json;print(json.load(open('$NEW/session.json')).get('stopReasonDescription',''))")
      echo "  recorded duration: ${D}s   reason: $R"
      check "$(python3 -c "print(1 if $D >= 10.5 else 0)")" \
            "recorded the full ~12s budget despite a 7s pause (${D}s)"
    else
      bad "never auto-stopped after resume"
    fi
  else
    bad "did not resume"
  fi
else
  bad "could not start the pause/timer run"
fi

# Timer off means run indefinitely.
send "timer=off"
send start
if wait_for_state recording 15; then
  sleep 3
  REM=$(jsonval "$STATUS" "['remaining']")
  check "$(python3 -c "print(1 if '''$REM''' == '' else 0)")" \
        "with no timer set, remaining is unset (runs indefinitely)"
  send stop
  wait_for_state idle 60 >/dev/null
else
  bad "could not start the indefinite run"
fi

# ============================================================ 2. TCC survival
say_step "TCC grant survives a rebuild and re-sign"

CDHASH_BEFORE=$(codesign -dvvv "$REPO_ROOT/Scribe.app" 2>&1 | awk -F= '/CandidateCDHash sha256/ {print $2}')
DR_BEFORE=$(codesign -d -r- "$REPO_ROOT/Scribe.app" 2>&1 | grep '^designated')
MIC_BEFORE=$(jsonval "$STATUS" "['micCallbacks']")
echo "  cdhash before : $CDHASH_BEFORE"

# Force a genuinely different bundle. Two things that do NOT work: appending a
# comment to a source file (comments are stripped, SwiftPM output is
# deterministic, cdhash unchanged), and editing a source file belonging to a
# different product than the one being built. Bumping CFBundleVersion is
# product-independent and Info.plist is sealed into the signature, so the
# cdhash must change — and "bump the version and rebuild" is the realistic case.
BUMP="$(date +%s)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUMP" Resources/Info.plist >/dev/null
LAUNCH=0 PRODUCT="$PRODUCT" Scripts/bundle.sh >/dev/null 2>&1
git checkout -- Resources/Info.plist 2>/dev/null || \
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 1" Resources/Info.plist >/dev/null

CDHASH_AFTER=$(codesign -dvvv "$REPO_ROOT/Scribe.app" 2>&1 | awk -F= '/CandidateCDHash sha256/ {print $2}')
DR_AFTER=$(codesign -d -r- "$REPO_ROOT/Scribe.app" 2>&1 | grep '^designated')
echo "  cdhash after  : $CDHASH_AFTER"
echo "  requirement   : $DR_AFTER"

check "$(python3 -c "print(1 if '''$CDHASH_BEFORE''' != '''$CDHASH_AFTER''' else 0)")" \
      "cdhash changed across the rebuild (so an ad-hoc signature would have been orphaned)"
check "$(python3 -c "print(1 if '''$DR_BEFORE''' == '''$DR_AFTER''' else 0)")" \
      "designated requirement is byte-identical across the rebuild"
check "$(python3 -c "print(1 if 'certificate leaf' in '''$DR_AFTER''' else 0)")" \
      "requirement pins the certificate leaf, not the cdhash"

relaunch || bad "rebuilt app did not launch"
READY=$(date +%s)
send "segment=60"
send "timer=off"
send start
if wait_for_state recording 15; then
  ok "rebuilt app started recording"
  sleep 5
  MIC_AFTER=$(jsonval "$STATUS" "['micCallbacks']")
  TAP_AFTER=$(jsonval "$STATUS" "['systemTapCallbacks']")
  echo "  mic callbacks after rebuild : $MIC_AFTER"
  echo "  tap callbacks after rebuild : $TAP_AFTER"
  check "$(python3 -c "print(1 if $MIC_AFTER > 0 else 0)")" \
        "microphone still captures after re-sign — the TCC grant was NOT orphaned"
  check "$(python3 -c "print(1 if $TAP_AFTER > 0 else 0)")" \
        "system audio still captures after re-sign"
  send stop
  wait_for_state idle 60 >/dev/null
else
  bad "rebuilt app could not start (grant may have been lost)"
fi

say_step "Result"
echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
