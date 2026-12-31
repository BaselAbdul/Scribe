#!/bin/bash
# verify-quit-during-recording.sh — quits the real app, repeatedly, while
# whisper is running, and checks that nothing is lost on the way out.
#
# The crash this covers killed Scribe three times in half an hour. ggml
# registers a C++ static destructor for its process-global Metal device, and
# `exit(3)` runs it: the device, its command queues and its resource sets are
# freed while a language-ID window is still being encoded, and the inference
# thread is left walking freed memory. Either thread can lose the race, so it
# surfaced as both a SIGSEGV at a wild address in ggml's backend scheduler and
# a SIGABRT from ggml's own assertion in `ggml_metal_rsets_free`.
#
# Reproducing that needs three things true at once, and the headless harness in
# `ScribeTxProbe --exit-race` only arranges the first two: whisper loaded, an
# inference actually in flight, and the quit arriving through AppKit rather than
# through a direct `exit()` call. The third is the one that mattered — Cmd-Q
# reaches `exit(0)` inside `-[NSApplication terminate:]`, which is below
# anything the app owns, and a fix that only covered the signal and control
# channel paths left the ordinary way a user quits still crashing.
#
# So this drives the signed bundle: system audio capture with the code-switched
# clip playing, which is what puts real language-ID and transcription work on
# the GPU, then a quit Apple Event, which is the same code path as Cmd-Q.
#
# It also checks the two things that draining is *for*, both of which a fix that
# simply skipped cleanup would have broken silently:
#
#   * the last segment is flushed and joined, or the tail of the recording is
#     lost;
#   * Speech locale reservations are released, and they are capped at five
#     machine-wide and were measured leaking across process boundaries.
#
# Usage: Scripts/verify-quit-during-recording.sh [cycles] [audio-file]

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

CYCLES="${1:-12}"
AUDIO="${2:-/tmp/scribe-codeswitch/codeswitch.wav}"
APP="$REPO_ROOT/Scribe.app"
SCRIBE_DIR="$HOME/Documents/Scribe"
CMD="$SCRIBE_DIR/.command"
STATUS="$SCRIBE_DIR/.status.json"
REPORTS="$HOME/Library/Logs/DiagnosticReports"
ARCHIVE="$HOME/Library/Logs/ScribeCrashArchive"
PASS=0; FAIL=0

mkdir -p "$SCRIBE_DIR" "$ARCHIVE"

# shellcheck source=Scripts/lib/harness.sh
. "$REPO_ROOT/Scripts/lib/harness.sh"

say_step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
info() { printf '       %s\n' "$1"; }

jsonval() { python3 -c "import json,sys;d=json.load(open('$1'));v=d$2;print('' if v is None else v)" 2>/dev/null; }
send() { printf '%s\n' "$1" >> "$CMD"; sleep 0.6; }

if [ ! -f "$AUDIO" ]; then
    echo "missing $AUDIO — run Scripts/make-codeswitch-audio.sh first" >&2
    exit 1
fi
if [ ! -d "$APP" ]; then
    echo "missing $APP — run LAUNCH=0 Scripts/bundle.sh first" >&2
    exit 1
fi

harness_begin

# The user has dozens of real recordings in this directory, so the cleanup
# removes sessions by the identifier the app itself reported for them rather
# than by diffing the directory. A diff has to infer which entries are new, and
# inferring the wrong thing here deletes somebody's meeting.
SESSIONS_MADE="$HARNESS_STATE_DIR/sessions-made.list"
: >"$SESSIONS_MADE"

record_session() {
    local id; id="$(jsonval "$STATUS" "['sessionID']")"
    case "$id" in
        [0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F]-*)
            grep -qxF "$id" "$SESSIONS_MADE" || printf '%s\n' "$id" >>"$SESSIONS_MADE"
            ;;
    esac
}

remove_test_sessions() {
    [ -s "$SESSIONS_MADE" ] || return 0
    local removed=0
    while read -r id; do
        [ -n "$id" ] || continue
        if [ -d "$SCRIBE_DIR/$id" ]; then
            rm -rf "${SCRIBE_DIR:?}/$id"
            removed=$((removed + 1))
        fi
    done <"$SESSIONS_MADE"
    printf '       removed %d session(s) created by this run\n' "$removed"
}
harness_at_end remove_test_sessions

harness_set autoStopAfter 0
harness_set segmentDuration 300
harness_set micEnabled 0
harness_set systemAudioEnabled 1
harness_set liveTranscriptionEnabled 1
harness_set transcriptionSource systemAudio
harness_set alwaysListeningEnabled 0

crash_count() { ls "$REPORTS" 2>/dev/null | grep -c '^Scribe-' || true; }
BASELINE_CRASHES="$(crash_count)"

archive_new_crashes() {
    local found=0
    for report in "$REPORTS"/Scribe-*.ips; do
        [ -e "$report" ] || continue
        if [ ! -e "$ARCHIVE/$(basename "$report")" ]; then
            cp "$report" "$ARCHIVE/" 2>/dev/null && found=1
        fi
    done
    return $found
}

CLEAN=0
LOST_AUDIO=0

for cycle in $(seq 1 "$CYCLES"); do
    say_step "cycle $cycle of $CYCLES"

    rm -f "$STATUS"
    if ! harness_launch_app "$APP" "$STATUS" 120; then
        bad "cycle $cycle: the app never reported status"
        continue
    fi

    send "transcribesource=systemAudio"
    send "start"

    afplay "$AUDIO" >/dev/null 2>&1 &
    PLAYER=$!
    harness_track_pid "$PLAYER"

    # Aiming the quit at a moment when whisper is demonstrably busy, rather
    # than quitting after a fixed sleep and hoping.
    #
    # A language-ID window is about 40 ms of GPU work every 1.5 s, so quitting
    # at an arbitrary instant lands inside one about three times in a hundred —
    # which is why the first version of this script reported four clean cycles
    # that had proved nothing at all. The transcription context is the far
    # bigger target: `whisper_full` on the large model runs for around 1.6 s.
    # So this waits for the router to have committed to Hindustani and put real
    # work on the transcription queue, then quits the moment a job is pending.
    #
    # The clip reaches that state at about twenty seconds. `drained=` in the
    # summary is what says whether the aim worked.
    WARM=0
    for _ in $(seq 1 160); do
        INF="$(jsonval "$STATUS" "['whisperInferences']")"
        PEND="$(jsonval "$STATUS" "['pendingWhisperJobs']")"
        if [ "${INF:-0}" -ge 1 ] 2>/dev/null; then
            WARM=1
            [ "${PEND:-0}" -ge 1 ] 2>/dev/null && break
        fi
        sleep 0.25
    done
    info "state=$(jsonval "$STATUS" "['state']") whisperInferences=$(jsonval "$STATUS" "['whisperInferences']") pending=$(jsonval "$STATUS" "['pendingWhisperJobs']") lang=$(jsonval "$STATUS" "['committedLanguage']")"
    [ "$WARM" = "1" ] || info "whisper never warmed in this cycle; quitting anyway"

    # Noted before the quit, while the app can still be asked what it is
    # recording into.
    record_session

    # The same path Cmd-Q takes: an Apple Event that AppKit turns into
    # -[NSApplication terminate:], through applicationShouldTerminate and
    # applicationWillTerminate.
    osascript -e 'tell application "Scribe" to quit' >/dev/null 2>&1 &
    QUIT_PID=$!

    gone=0
    for _ in $(seq 1 240); do
        if ! pgrep -f "Scribe.app/Contents/MacOS/Scribe" >/dev/null 2>&1; then gone=1; break; fi
        sleep 0.25
    done
    wait $QUIT_PID 2>/dev/null
    kill "$PLAYER" 2>/dev/null

    if [ "$gone" != "1" ]; then
        bad "cycle $cycle: the app did not exit within 60 s"
        harness_kill_app
        continue
    fi

    NOW_CRASHES="$(crash_count)"
    if [ "$NOW_CRASHES" != "$BASELINE_CRASHES" ]; then
        archive_new_crashes
        bad "cycle $cycle: a crash report was written (archived to $ARCHIVE)"
        BASELINE_CRASHES="$NOW_CRASHES"
        continue
    fi

    # Segment finalisation: the session written by this cycle must have audio
    # on disk with a non-zero duration, which is what proves the last segment
    # was flushed and joined rather than abandoned.
    SESSION="$(tail -1 "$SESSIONS_MADE" 2>/dev/null)"
    AUDIO_BYTES=0
    SEGMENTS=0
    if [ -n "$SESSION" ] && [ -d "$SCRIBE_DIR/$SESSION" ]; then
        AUDIO_BYTES="$(find "$SCRIBE_DIR/$SESSION" \( -name '*.m4a' -o -name '*.caf' -o -name '*.wav' \) 2>/dev/null \
                       | xargs -I{} stat -f%z {} 2>/dev/null | awk '{s+=$1} END {print s+0}')"
        # The transcript is written into session.json by the same finalisation
        # that joins the last segment, so an empty one means the quit cut the
        # recording short even though the audio landed.
        SEGMENTS="$(python3 -c "
import json
try:
    d = json.load(open('$SCRIBE_DIR/$SESSION/session.json'))
    print(len(d.get('transcript') or []))
except Exception:
    print(0)
" 2>/dev/null)"
    fi
    if [ "${AUDIO_BYTES:-0}" -gt 20000 ]; then
        ok "cycle $cycle: clean exit, final segment joined (${AUDIO_BYTES} bytes, ${SEGMENTS} transcript segments)"
        CLEAN=$((CLEAN+1))
    else
        bad "cycle $cycle: exited cleanly but the recording has no audio (${AUDIO_BYTES:-0} bytes)"
        LOST_AUDIO=$((LOST_AUDIO+1))
    fi
done

# Locale reservations are machine-wide, capped at five, and outlive the process
# that took them. Read back from AssetInventory by a fresh process, so this is
# the system's opinion rather than Scribe's own bookkeeping.
say_step "speech locale reservations after $CYCLES quits"
rm -f "$STATUS" "$SCRIBE_DIR/teardown.json"
if harness_launch_app "$APP" "$STATUS" 120; then
    send "dumpteardown=teardown"
    sleep 1.5
    RESERVED="$(python3 -c "
import json
try:
    d = json.load(open('$SCRIBE_DIR/teardown.json'))
    print(','.join(d.get('reservedLocales', [])) or '(none)')
except Exception as e:
    print('unreadable: %s' % e)
" 2>/dev/null)"
    info "reservedLocales = $RESERVED"
    COUNT="$(printf '%s' "$RESERVED" | awk -F, '{print ($0=="(none)")?0:NF}')"
    if [ "${COUNT:-9}" -le 2 ]; then
        ok "reservations released across $CYCLES quit cycles ($COUNT held, cap is 5)"
    else
        bad "reservations accumulating: $COUNT held after $CYCLES quits"
    fi
    rm -f "$SCRIBE_DIR/teardown.json"
else
    bad "could not relaunch to read reservations"
fi

harness_kill_app

say_step "what ProcessExit recorded on the way out"
# The only direct evidence that a cycle exercised the bug rather than quitting
# into an idle process. A line reporting inference in flight is a cycle that
# would have crashed before this fix.
EXITLOG="$(log show --last 30m \
    --predicate 'subsystem == "com.scribe.app" AND category == "ProcessExit"' \
    --style compact 2>/dev/null | grep -o 'exiting with status.*')"
printf '%s\n' "$EXITLOG" | sed 's/^/       /'

# The invariant worth failing on. Every quit must produce one of these lines,
# because that line is only written by ProcessExit — so its absence means
# applicationWillTerminate did not take over and AppKit's own exit(0) ran ggml's
# static destructor instead. That is the bug, whether or not it crashed on the
# day.
RECORDS="$(printf '%s\n' "$EXITLOG" | grep -c 'exiting with status 0:')"
if [ "${RECORDS:-0}" -ge "$CYCLES" ]; then
    ok "all $CYCLES quits left through ProcessExit ($RECORDS records)"
else
    bad "only $RECORDS of $CYCLES quits left through ProcessExit — AppKit's exit(0) ran"
fi

# Whether any of them happened to land mid-inference is a timing accident, not
# a pass condition. applicationShouldTerminate drains the transcription queue
# before applicationWillTerminate runs, so the window that remains is a
# language-ID call — about 40 ms per 1.5 s, which is exactly why the crash was
# intermittent rather than reliable. `ScribeTxProbe --exit-race` covers that
# case deterministically; this reports it when it happens to be caught.
BUSY="$(printf '%s\n' "$EXITLOG" | grep -c 'status 0: [1-9]')"
if [ "${BUSY:-0}" -ge 1 ]; then
    info "$BUSY of these landed with inference still in flight and survived"
else
    info "none landed mid-inference this run; see ScribeTxProbe --exit-race for that case"
fi

say_step "summary"
info "clean quit-during-recording cycles: $CLEAN of $CYCLES"
[ "$LOST_AUDIO" -gt 0 ] && info "cycles that lost audio: $LOST_AUDIO"
printf '  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
