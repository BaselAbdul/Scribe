# harness.sh — shared cleanup for the verification scripts. Source, do not run.
#
# The verification scripts drive the real signed app through the file control
# channel, which means they have to touch two pieces of the user's actual
# machine: the `.enable-remote-control` marker in ~/Documents/Scribe, and
# Scribe's own `com.scribe.app` UserDefaults domain. Both leaked.
#
# The marker is the worse of the two. It makes the app poll a control file four
# times a second on the main run loop forever, and one left behind after a failed
# run made subsequent launches take over eighty seconds. It was created with a
# bare `touch` and removed on the happy path only, so any failure, any `exit 1`
# from a failed assertion, and every Ctrl-C left it there.
#
# The settings are the subtler one. A script that sets `segment=30` to make
# rollover testable, or `transcribesource=systemAudio` to record one side of a
# call, is writing into the domain the user's own app reads at launch. Two of
# those leaked into a real meeting: the recording rolled a new file every thirty
# seconds instead of every five minutes, and the user's own microphone was never
# transcribed because transcription was still pointed at system audio only.
#
# So: one trap, installed before anything is touched, that fires on success, on
# failure, and on interrupt. Every key a script changes is remembered before it
# changes and put back afterwards — and put back *after* the app is dead, because
# a running Scribe re-persists its in-memory settings over anything written
# underneath it.

HARNESS_SCRIBE_DIR="${HARNESS_SCRIBE_DIR:-$HOME/Documents/Scribe}"
HARNESS_MARKER="$HARNESS_SCRIBE_DIR/.enable-remote-control"
HARNESS_DOMAIN="${HARNESS_DOMAIN:-com.scribe.app}"
HARNESS_STATE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/scribe-harness.XXXXXX")"
HARNESS_MARKER_WAS_PRESENT=0
HARNESS_ACTIVE=0
HARNESS_PIDS=""
HARNESS_END_HOOKS=""

# Installs the trap and takes control. Call once, before touching anything.
harness_begin() {
    [ "$HARNESS_ACTIVE" = "1" ] && return 0
    HARNESS_ACTIVE=1
    trap harness_end EXIT
    trap 'harness_end; exit 130' INT
    trap 'harness_end; exit 143' TERM

    mkdir -p "$HARNESS_SCRIBE_DIR"
    if [ -f "$HARNESS_MARKER" ]; then
        HARNESS_MARKER_WAS_PRESENT=1
    fi
    # Touched even when it already exists, which is not redundant: the app
    # ignores a marker older than fifteen minutes, because an abandoned one has
    # broken it twice and a run killed with `kill -9` cannot clean up after
    # itself however this trap is written. So a marker left behind by an earlier
    # run is present but no longer honoured, and a script that only created it
    # when absent would find the channel silently dead. Whether it pre-existed
    # is recorded above, and still decides whether it is removed at the end.
    touch "$HARNESS_MARKER"
}

# Remembers a defaults key's current value so the trap can put it back.
#
# Absent and present-but-empty are recorded distinctly: writing an empty string
# back over a key that never existed would leave the domain subtly different from
# how it was found.
harness_remember() {
    local key="$1"
    local file="$HARNESS_STATE_DIR/$key"
    [ -e "$file" ] && return 0            # first value wins; never overwrite
    if defaults read "$HARNESS_DOMAIN" "$key" >"$file.value" 2>/dev/null; then
        printf 'present' >"$file"
    else
        rm -f "$file.value"
        printf 'absent' >"$file"
    fi
}

# Remembers a key and writes a new value to it.
#
# The write matters for a not-yet-launched app, which reads the domain at
# startup. For an already-running one the control channel is what takes effect;
# either way the original is now recorded.
harness_set() {
    local key="$1" value="$2"
    harness_remember "$key"
    defaults write "$HARNESS_DOMAIN" "$key" "$value" 2>/dev/null || true
}

# A child process — usually afplay — to be killed however this run ends.
harness_track_pid() {
    HARNESS_PIDS="$HARNESS_PIDS $1"
}

# Teardown a script needs on top of the marker, the settings and the tracked
# PIDs: putting back a default audio device it repointed, destroying a virtual
# device it created, removing the sessions it recorded.
#
# This exists because `trap ... EXIT` does not compose — a second one silently
# replaces the first. Two scripts here already had their own, and that is the
# whole reason they were never converted: adopting the harness would have
# dropped their device restore, and keeping their trap would have dropped the
# marker and settings restore. verify-hardening.sh had already been bitten by
# exactly this once internally, when a trap re-installed mid-file to add the
# virtual-device teardown took the session cleanup with it.
#
# Hooks run first, in registration order, while the app is still alive and its
# settings are still the test's — which is what the replaced traps did.
harness_at_end() {
    HARNESS_END_HOOKS="$HARNESS_END_HOOKS $1"
}

# Kills the app and waits for it to actually be gone.
#
# The fixed two-second sleep this replaces was not enough, and the failure is
# silent and specific: the settings restore runs after this, and a Scribe that
# is still shutting down writes its in-memory settings out as it goes. That
# write lands after the restore and undoes it. Converting verify-hardening.sh
# to the harness and watching it still leave `segmentDuration` at 8 — behind a
# trap that had demonstrably already put 300 back — is what found this.
harness_kill_app() {
    pkill -f "Scribe.app/Contents/MacOS/Scribe" 2>/dev/null || return 0
    local i=0
    while pgrep -f "Scribe.app/Contents/MacOS/Scribe" >/dev/null 2>&1; do
        [ "$i" -ge 150 ] && break          # 15 s, then stop waiting for it
        sleep 0.1
        i=$((i + 1))
    done
    sleep 1                                # let cfprefsd flush its last write
}

# Pays Gatekeeper's bill before anything is timed.
#
# The first execution of a freshly signed bundle does not start when `open`
# returns. syspolicyd runs `GK performScan` first, and for an app signed with a
# local certificate rather than a notarised one that scan opens a TLS connection
# to Apple and waits for it. Warm, that is under a second. Cold it was measured
# here at thirty seconds once and at over sixty seconds twice, which is longer
# than the forty-second ceiling every suite in this directory used — so a slow
# network read as "the app never reported status" and a whole suite failed at
# step one.
#
# `spctl --assess` asks syspolicyd the same question without running the app, so
# the network round trip happens here instead of inside a measured launch.
harness_prewarm_gatekeeper() {
    spctl --assess --type execute "$1" >/dev/null 2>&1 || true
}

# Launches the app and waits for the control channel to answer.
#
# The ceiling is generous because it is covering the Gatekeeper scan above, not
# the app: once running, the channel writes its first status within a second.
harness_launch_app() {
    local app="$1" status="$2" limit="${3:-180}" i=0
    rm -f "$status"
    harness_prewarm_gatekeeper "$app"
    open "$app" || return 1
    while [ $i -lt $((limit * 4)) ]; do
        [ -f "$status" ] && return 0
        sleep 0.25
        i=$((i + 1))
    done
    return 1
}

# Restores everything. Idempotent, because both the EXIT trap and an explicit
# call can reach it.
harness_end() {
    [ "$HARNESS_ACTIVE" = "1" ] || return 0
    HARNESS_ACTIVE=0
    trap - EXIT INT TERM

    for hook in $HARNESS_END_HOOKS; do
        "$hook" || true
    done

    for pid in $HARNESS_PIDS; do
        kill "$pid" 2>/dev/null || true
    done

    # The marker goes first: while it exists the app keeps polling, and a poll
    # that lands between the kill and the restore would re-persist the settings
    # this is about to undo.
    if [ "$HARNESS_MARKER_WAS_PRESENT" = "0" ]; then
        rm -f "$HARNESS_MARKER"
    fi
    rm -f "$HARNESS_SCRIBE_DIR/.command"

    harness_kill_app

    if [ -d "$HARNESS_STATE_DIR" ]; then
        for file in "$HARNESS_STATE_DIR"/*; do
            [ -e "$file" ] || continue
            case "$file" in *.value) continue ;; esac
            local key state
            key="$(basename "$file")"
            state="$(cat "$file")"
            if [ "$state" = "present" ] && [ -f "$file.value" ]; then
                local want; want="$(cat "$file.value")"
                defaults write "$HARNESS_DOMAIN" "$key" "$want" 2>/dev/null || true
                # Read back and write once more if it did not take. Restoring a
                # setting is the whole point of this file, so it is worth one
                # cheap check rather than trusting that nothing raced us.
                if [ "$(defaults read "$HARNESS_DOMAIN" "$key" 2>/dev/null)" != "$want" ]; then
                    sleep 1
                    defaults write "$HARNESS_DOMAIN" "$key" "$want" 2>/dev/null || true
                fi
            else
                defaults delete "$HARNESS_DOMAIN" "$key" 2>/dev/null || true
            fi
        done
        rm -rf "$HARNESS_STATE_DIR"
    fi
}
