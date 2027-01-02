#!/bin/bash
# ios-install.sh — re-sign Scribe and put it back on the phone, watch included.
#
# This exists because of a deadline rather than for convenience. A free Apple ID
# signs apps with a provisioning profile that expires seven days after it is
# issued, and when it lapses the app does not warn, degrade, or ask for
# anything: tapping the icon shows "Unable to Verify App" and the only way out
# is a rebuild from a machine with the signing identity on it. So this script is
# the seven-day refresh, and it is deliberately one command with no arguments.
#
# What it does, in order:
#
#   1. Resolves the toolchain the same way Scripts/build-ios.sh does, and for
#      the same reason: iOS needs Xcode-beta's SDK, and macOS must stay on
#      whatever xcode-select points at. Neither is disturbed here.
#   2. Sets aside this app's profiles, unless they were made today, and only this app's.
#   3. Rebuilds with -allowProvisioningUpdates, which mints fresh ones. If that fails, the
#      old ones are put back.
#   4. Installs over the existing app and launches it.
#
# The watch app needs no extra step here and that is the point: it is a
# dependency of the same scheme and is embedded in the phone app's bundle, so one
# build signs both and one install carries both. What it does need is checking,
# because its way of failing is to be absent -- see the watch app section below.
#
# Step 2 is what makes this a renewal. Xcode asks Apple for a new profile only when it has
# none that is still valid, so for a long time a run before the last day changed nothing: the
# app was installed again and still stopped working on the same evening.
#
# The version bump in step 3 is not cosmetic either. iOS keeps the installed
# bundle when CFBundleVersion has not moved, so a re-signed build with the same
# version can install "successfully" and leave the expired copy on the home
# screen -- which looks exactly like this script not working.
#
# Usage:
#   Scripts/ios-install.sh                     # re-sign, install, launch
#   Scripts/ios-install.sh --no-launch         # leave the app closed
#   Scripts/ios-install.sh --renew             # new seven days, even if it has them
#   Scripts/ios-install.sh --install-weekly-job # do it by itself, Sundays and Wednesdays
#   SCRIBE_IOS_UDID=... Scripts/ios-install.sh
#
# Signing. An app on an iPhone is signed by whoever puts it there, and Apple lets each
# name be used by one team only. So the team is found in Xcode, and the app gets a name
# made from it. To choose them yourself, put either line in Scripts/signing.local, which
# git ignores:
#   SCRIBE_TEAM_ID=ABCDE12345
#   SCRIBE_BUNDLE_ID=com.example.scribe

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT="iOS/Scribe-iOS.xcodeproj"
SCHEME="ScribeMobile"
CONFIGURATION="Debug"

# shellcheck source=/dev/null
[ -f "$REPO_ROOT/Scripts/signing.local" ] && . "$REPO_ROOT/Scripts/signing.local"

# The team of the certificate Xcode made, or else the first team Xcode knows.
find_team() {
    security find-certificate -c "Apple Development" -p 2>/dev/null \
        | openssl x509 -noout -subject -nameopt multiline 2>/dev/null \
        | awk -F'= *' '/organizationalUnitName/ {print $2; exit}'
}
find_team_in_xcode() {
    defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null \
        | sed -n 's/.*teamID = "\{0,1\}\([A-Z0-9]*\)"\{0,1\};.*/\1/p' | head -1
}
TEAM_ID="${SCRIBE_TEAM_ID:-$(find_team || true)}"
[ -n "$TEAM_ID" ] || TEAM_ID="$(find_team_in_xcode || true)"
if [ -z "$TEAM_ID" ]; then
    cat >&2 <<EOF
error: Xcode does not know who you are yet.

  Open Xcode, choose Settings, then Accounts, and sign in with your Apple ID. A free
  one will do. Then run this again.
EOF
    exit 1
fi
BUNDLE_ID="${SCRIBE_BUNDLE_ID:-com.scribe.t$(printf '%s' "$TEAM_ID" | tr '[:upper:]' '[:lower:]')}"
# The watch app is a second bundle with its own App ID and its own seven-day
# profile, so it has its own way of silently stopping working. It is not a
# second thing to remember: it is embedded in the phone app, builds as a
# dependency of the same scheme, and is re-signed by the same build below. It is
# named here so the expired-profile sweep and the expiry report cover it too --
# a watch app whose profile lapsed while the phone's was renewed would leave the
# remote dead and the phone fine, which is the confusing half of the failure.
WATCH_BUNDLE_ID="$BUNDLE_ID.watchkitapp"
# ".status" and not ".complication", which is what the target and the source
# directory are called. The obvious identifier is registered to another team and
# Apple refuses it outright; an extension's identifier must be prefixed by its
# containing app's, so the last component was the only part free to change. Fixed
# now, and it stays fixed -- churning it costs an App ID out of ten per week.
COMPLICATION_BUNDLE_ID="$BUNDLE_ID.watchkitapp.status"
# The Lock Screen button, the Control and the live timer.
WIDGETS_BUNDLE_ID="$BUNDLE_ID.widgets"
WIDGETS_NAME="ScribeWidgets.appex"
WATCH_APP_NAME="ScribeWatch.app"
COMPLICATION_NAME="ScribeComplication.appex"
# Under /tmp on purpose, and this is not a preference: the volume this repo
# lives on has run out of space mid-build before, and when it does the failure
# arrives as "You can't save the file Provisioning Profiles" rather than as
# anything about disk.
DERIVED="${SCRIBE_IOS_DERIVED_DATA:-/tmp/scribe-ios-dd}"
UDID="${SCRIBE_IOS_UDID:-}"
PROFILE_DIR="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"

LAUNCH=1
SCHEDULED=0
INSTALL_JOB=0
# A profile with less than this left is replaced. They last seven days, so this is every one
# that was not made in the last 24 hours.
RENEW_BELOW_HOURS=144
JOB_LABEL="com.scribe.ios-resign"
JOB_PLIST="$HOME/Library/LaunchAgents/$JOB_LABEL.plist"
JOB_LOG="$HOME/Library/Logs/scribe-ios-resign.log"

for arg in "$@"; do
    case "$arg" in
        --no-launch)         LAUNCH=0 ;;
        --scheduled)         SCHEDULED=1; LAUNCH=0 ;;
        --install-weekly-job) INSTALL_JOB=1 ;;
        --renew)             RENEW_BELOW_HOURS=100000 ;;
        --help|-h)   sed -n '2,35p' "$0"; exit 0 ;;
        *) echo "error: unknown option $arg" >&2; exit 2 ;;
    esac
done

# A scheduled run has nobody watching it, so a failure has to announce itself.
# The whole point of the job is that the app keeps working without anyone
# thinking about it; a job that quietly stopped renewing would be worse than no
# job at all, because the first symptom would be "Unable to Verify App" on a
# morning when the phone was needed.
SET_ASIDE=""
on_exit() {
    status=$?
    # Still valid, and nothing has taken their place.
    if [ -n "$SET_ASIDE" ] && [ -d "$SET_ASIDE" ]; then
        mv -n "$SET_ASIDE"/*.mobileprovision "$PROFILE_DIR"/ 2>/dev/null || true
        rmdir "$SET_ASIDE" 2>/dev/null || true
        echo "==> The old profiles were put back" >&2
    fi
    [ "$status" = "0" ] && return 0
    if [ "$SCHEDULED" = "1" ]; then
        osascript -e 'display notification "Renewing the iPhone app failed. Connect the iPhone and run Scripts/ios-install.sh, or it stops opening when its seven days are over." with title "Scribe" sound name "Basso"' \
            >/dev/null 2>&1 || true
        echo "FAILED with status $status at $(date)" >&2
    fi
}
trap on_exit EXIT

# ------------------------------------------------------- weekly launchd job

if [ "$INSTALL_JOB" = "1" ]; then
    mkdir -p "$(dirname "$JOB_PLIST")" "$(dirname "$JOB_LOG")"
    # Sundays and Wednesdays at 10:00. A profile lasts exactly seven days, so once a week
    # leaves nothing for a day on which the phone is somewhere else; twice leaves three
    # days or more. Calendar entries rather than an interval, because an interval counts
    # from load and drifts across reboots, while an entry that was missed while the Mac was
    # asleep is run once on wake.
    cat > "$JOB_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$JOB_LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$REPO_ROOT/Scripts/ios-install.sh</string>
		<string>--scheduled</string>
	</array>
	<key>StartCalendarInterval</key>
	<array>
		<dict>
			<key>Weekday</key>
			<integer>0</integer>
			<key>Hour</key>
			<integer>10</integer>
			<key>Minute</key>
			<integer>0</integer>
		</dict>
		<dict>
			<key>Weekday</key>
			<integer>3</integer>
			<key>Hour</key>
			<integer>10</integer>
			<key>Minute</key>
			<integer>0</integer>
		</dict>
	</array>
	<key>StandardOutPath</key>
	<string>$JOB_LOG</string>
	<key>StandardErrorPath</key>
	<string>$JOB_LOG</string>
	<key>ProcessType</key>
	<string>Background</string>
</dict>
</plist>
PLIST
    launchctl bootout "gui/$(id -u)/$JOB_LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$JOB_PLIST"
    cat <<EOF
==> Installed. The iPhone app now renews itself.

    Label:  $JOB_LABEL
    Runs:   Sundays and Wednesdays at 10:00
    Log:    $JOB_LOG

    It needs the phone reachable at that moment -- cable, or Wi-Fi with
    "Connect via network" enabled. If it fails it posts a notification rather
    than failing quietly; check the log when you see one.

    Remove it with:
        launchctl bootout gui/$(id -u)/$JOB_LABEL && rm "$JOB_PLIST"
EOF
    exit 0
fi

# ---------------------------------------------------------------- toolchain

BETA_DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"

if [ -n "${DEVELOPER_DIR:-}" ]; then
    echo "==> Using DEVELOPER_DIR from the environment"
elif [ -d "$BETA_DEVELOPER_DIR/Platforms/iPhoneOS.platform" ]; then
    export DEVELOPER_DIR="$BETA_DEVELOPER_DIR"
    echo "==> Using Xcode-beta for iOS (macOS builds stay on xcode-select's Xcode)"
else
    SELECTED="$(xcode-select -p)"
    if [ ! -d "$SELECTED/Platforms/iPhoneOS.platform" ]; then
        echo "error: no toolchain with an iOS platform was found." >&2
        echo "  Install Xcode-beta, or set DEVELOPER_DIR to an Xcode with the iOS SDK." >&2
        exit 1
    fi
    export DEVELOPER_DIR="$SELECTED"
    echo "==> Xcode-beta not found; falling back to $SELECTED"
fi

# ------------------------------------------------------------------ device

# Captured into a variable rather than piped into `grep -q`. Under `pipefail` a
# `grep -q` that matches early closes the pipe, devicectl dies of SIGPIPE, and
# the pipeline reports failure for the one case that was supposed to succeed.
# The one iPhone that is paired with this Mac, unless SCRIBE_IOS_UDID says which. A
# number written into a script goes stale with the next phone.
if [ -z "${SCRIBE_IOS_UDID:-}" ]; then
    FOUND="$(xcrun devicectl list devices --json-output /dev/stdout --quiet 2>/dev/null | python3 -I -c '
import json, sys
try: devices = json.load(sys.stdin).get("result", {}).get("devices", [])
except Exception: sys.exit(0)
phones = [d for d in devices if d.get("hardwareProperties", {}).get("platform") == "iOS" and d.get("hardwareProperties", {}).get("reality", "physical") == "physical"]
phones.sort(key=lambda d: d.get("connectionProperties", {}).get("tunnelState") != "connected")
if phones: print(phones[0].get("hardwareProperties", {}).get("udid", ""))
' 2>/dev/null || true)"
    UDID="${FOUND:-no-iphone}"
fi
DEVICE_LIST="$(xcrun devicectl list devices 2>/dev/null || true)"
case "$DEVICE_LIST" in
    *"$UDID"*) ;;
    *)
    cat >&2 <<EOF
error: no iPhone is reachable${SCRIBE_IOS_UDID:+ ($UDID)}.

  Plug the phone in, unlock it, and make sure it is paired. If it is on the
  same Wi-Fi and "Connect via network" is enabled for it in Xcode's Devices
  and Simulators window, a cable is not required.
EOF
    exit 1
    ;;
esac
echo "==> Device $UDID is reachable"

# ---------------------------------------------------------- old profiles

# Only profiles for this app and its watch app. A blanket sweep would take every other
# project's profile on this machine, which is a rude thing for a script about one app to do.
#
# The match is against the full application-identifier including the closing
# tag, and that precision is needed rather than tidy: "$TEAM_ID.$BUNDLE_ID"
# is a prefix of "$TEAM_ID.$WATCH_BUNDLE_ID", so a substring test
# for the phone app would quietly also match the watch app's profile and report
# it under the wrong name.
OLD_END=0
if [ -d "$PROFILE_DIR" ]; then
    NOW="$(date +%s)"
    for profile in "$PROFILE_DIR"/*.mobileprovision; do
        [ -e "$profile" ] || continue
        plist="$(security cms -D -i "$profile" 2>/dev/null)" || continue
        which=""
        case "$plist" in
            *"<string>$TEAM_ID.$BUNDLE_ID</string>"*) which="phone app" ;;
            *"<string>$TEAM_ID.$WATCH_BUNDLE_ID</string>"*) which="watch app" ;;
            *"<string>$TEAM_ID.$COMPLICATION_BUNDLE_ID</string>"*) which="complication" ;;
            *"<string>$TEAM_ID.$WIDGETS_BUNDLE_ID</string>"*) which="widgets" ;;
            *) continue ;;
        esac
        expiry="$(printf '%s' "$plist" \
            | plutil -extract ExpirationDate raw - 2>/dev/null)" || continue
        ends="$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$expiry" +%s 2>/dev/null)" || continue
        if [ "$ends" -le "$NOW" ]; then
            echo "==> Removing expired $which profile (expired $expiry)"
            rm -f "$profile"
        elif [ $(( (ends - NOW) / 3600 )) -lt "$RENEW_BELOW_HOURS" ]; then
            echo "==> Renewing the $which profile, which had $(( (ends - NOW) / 86400 )) days left"
            [ -n "$SET_ASIDE" ] || SET_ASIDE="$(mktemp -d "${TMPDIR:-/tmp}/scribe-profiles.XXXXXX")"
            mv "$profile" "$SET_ASIDE"/
            [ "$which" != "phone app" ] || OLD_END="$ends"
        else
            echo "==> The $which profile was made today and is valid until $expiry"
        fi
    done
fi

# ------------------------------------------------------------------- build

# Seconds since the epoch, so it is monotonic without a counter file to keep in
# step. CFBundleVersion takes at most three dot-separated integers and each is
# capped well above this, so a bare ten-digit number is the simplest thing that
# is still ordered.
BUILD_NUMBER="$(date +%s)"

# ENABLE_DEBUG_DYLIB splits a debug build into a launcher stub plus
# Foo.debug.dylib, so that Xcode can swap the dylib for SwiftUI previews without
# relinking. Useful in the GUI, worthless here, and it puts two extra dylibs
# inside every nested bundle — including the watch app, which then has to be
# transferred to the watch and validated there. Turning it off keeps the watch
# app a single signed executable, which is what watchOS expects to receive.
# Taken away first. If the build failed, an app left from last week would be installed in
# its place and reported as renewed.
APP="$DERIVED/Build/Products/$CONFIGURATION-iphoneos/Scribe.app"
rm -rf "$APP"

# On a scheduled run nobody is reading this, so what went wrong is also said out loud.
give_up() {
    echo "error: $1" >&2
    if [ "${SCHEDULED:-0}" = "1" ]; then
        osascript -e "display notification \"$1 Plug the phone in and run Scripts/ios-install.sh.\" with title \"Scribe: iPhone app was not renewed\"" >/dev/null 2>&1 || true
    fi
    exit 1
}

BUILD_LOG="$(mktemp "${TMPDIR:-/tmp}/scribe-build.XXXXXX")"
build_app() {
    set +e
    xcodebuild build \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -configuration "$CONFIGURATION" \
        -destination "platform=iOS,id=$UDID" \
        -derivedDataPath "$DERIVED" \
        -allowProvisioningUpdates \
        -allowProvisioningDeviceRegistration \
        CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
        DEVELOPMENT_TEAM="$TEAM_ID" \
        SCRIBE_BUNDLE_ID="$BUNDLE_ID" \
        SCRIBE_WATCH_SHARES="$1" \
        ENABLE_DEBUG_DYLIB=NO \
        > "$BUILD_LOG" 2>&1
    BUILD_STATUS=$?
    set -e
    grep -E "error:|Signing Identity:|Provisioning Profile:|BUILD (SUCCEEDED|FAILED)" "$BUILD_LOG" | sort -u || true
}

echo "==> Building $SCHEME ($CONFIGURATION), CFBundleVersion $BUILD_NUMBER"
WATCH_SHARES=YES
build_app YES
# Apple sometimes answers with a Watch profile that names no App Group although the app has
# one, and Xcode does not notice that the link is missing, so it never mends it. The iPhone
# must not lose its seven days over that. Without the group the Watch still records; its
# watch face says "open Scribe" instead of showing what is going on.
if [ "$BUILD_STATUS" != "0" ] && grep -q "error:.*application-groups" "$BUILD_LOG"; then
    echo "==> Apple left out the Watch's App Group. Building again without it."
    WATCH_SHARES=NO
    build_app NO
fi
rm -f "$BUILD_LOG"
[ "$BUILD_STATUS" = "0" ] || give_up "The app could not be built."
[ -d "$APP" ] || give_up "The build made no app."

# The deployment target is load-bearing: a Mach-O minos above the phone's OS
# makes devicectl refuse the install, and the refusal does not mention minos.
printf '    minos: %s\n' \
    "$(xcrun vtool -show-build-version "$APP/Scribe" 2>/dev/null \
       | sed -n 's/.*minos \([0-9.]*\).*/\1/p' | head -1)"

EXPIRY="$(security cms -D -i "$APP/embedded.mobileprovision" 2>/dev/null \
          | plutil -extract ExpirationDate raw - 2>/dev/null || echo unknown)"

# The new ones are inside the app, so the old ones have nothing left to do.
if [ -n "$SET_ASIDE" ]; then rm -f "$SET_ASIDE"/*.mobileprovision; rmdir "$SET_ASIDE"; SET_ASIDE=""; fi

# Looked at rather than assumed: this script once reported a renewal that was none.
NEW_END="$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$EXPIRY" +%s 2>/dev/null || echo 0)"
if [ "$OLD_END" -gt 0 ] && [ "$NEW_END" -le "$OLD_END" ]; then
    echo "warning: Apple gave the same end date again, so nothing was won." >&2
    [ "$SCHEDULED" != "1" ] || osascript -e 'display notification "The iPhone app was installed again, but its seven days did not start anew." with title "Scribe"' >/dev/null 2>&1 || true
fi
when_here() { date -j -f "%Y-%m-%dT%H:%M:%SZ" -u "$1" +%s 2>/dev/null | xargs -I{} date -r {} "+%A %e %B, %H:%M" 2>/dev/null || echo "$1"; }

# ------------------------------------------------------------- watch app

# Checked rather than assumed, and fatal rather than a warning.
#
# The watch app reaches the watch by riding inside the phone app's bundle, which
# means the way it fails is by not being there: if the Embed Watch Content phase
# does not run, or the watch target fails to sign while the phone target
# succeeds, this build installs perfectly and the watch simply never gets an
# update. Nothing about the phone app looks wrong afterwards, and the remote
# keeps working off the old copy until its profile expires -- at which point the
# symptom arrives a week late and points at the wrong thing.
WATCH_APP="$APP/Watch/$WATCH_APP_NAME"
if [ ! -d "$WATCH_APP" ]; then
    cat >&2 <<EOF
error: the phone app built but contains no watch app at
         Watch/$WATCH_APP_NAME

  The watch app is embedded by the ScribeMobile target's "Embed Watch Content"
  phase and built as a target dependency. If this is missing, the phone app
  would install fine and the watch would keep running whatever it already has
  until that copy's profile expires -- so this is a hard failure rather than a
  warning.
EOF
    exit 1
fi

WATCH_EXPIRY="$(security cms -D -i "$WATCH_APP/embedded.mobileprovision" 2>/dev/null \
                | plutil -extract ExpirationDate raw - 2>/dev/null || echo unknown)"
printf '    watch app: minos %s, profile expires %s\n' \
    "$(xcrun vtool -show-build-version "$WATCH_APP/ScribeWatch" 2>/dev/null \
       | sed -n 's/.*minos \([0-9.]*\).*/\1/p' | head -1)" \
    "$WATCH_EXPIRY"

# The two versions have to agree. watchOS refuses to install a watch app whose
# CFBundleVersion does not match the containing iOS app's, and the refusal
# happens on the phone, out of sight of this script -- the watch just keeps the
# old app. Both targets read CURRENT_PROJECT_VERSION, so this compares what
# actually landed in the two Info.plists rather than trusting that they did.
COMPLICATION="$WATCH_APP/PlugIns/$COMPLICATION_NAME"
if [ ! -d "$COMPLICATION" ]; then
    echo "error: the watch app contains no complication at PlugIns/$COMPLICATION_NAME." >&2
    echo "  Without it the watch face has nothing to show and the only symptom is" >&2
    echo "  a complication the user cannot find in the face editor." >&2
    exit 1
fi

WIDGETS="$APP/PlugIns/$WIDGETS_NAME"
if [ ! -d "$WIDGETS" ]; then
    echo "error: the phone app contains no widgets at PlugIns/$WIDGETS_NAME." >&2
    echo "  Without it there is no Listen button for the Lock Screen or the Action button," >&2
    echo "  and iOS stops a recording that was started from there." >&2
    exit 1
fi

PHONE_VERSION="$(plutil -extract CFBundleVersion raw "$APP/Info.plist" 2>/dev/null || echo '?')"
WATCH_VERSION="$(plutil -extract CFBundleVersion raw "$WATCH_APP/Info.plist" 2>/dev/null || echo '?')"
COMPLICATION_VERSION="$(plutil -extract CFBundleVersion raw "$COMPLICATION/Info.plist" 2>/dev/null || echo '?')"
if [ "$PHONE_VERSION" != "$WATCH_VERSION" ] \
   || [ "$PHONE_VERSION" != "$COMPLICATION_VERSION" ]; then
    echo "error: version mismatch across the nested bundles --" >&2
    echo "  phone $PHONE_VERSION, watch $WATCH_VERSION, complication $COMPLICATION_VERSION." >&2
    echo "  watchOS will refuse the watch app and silently keep the old copy." >&2
    exit 1
fi

# The App Group is the complication's only source of data. If the entitlement is
# missing the complication still installs and still renders -- showing an idle
# recorder for ever, which is exactly the confident wrong answer this app must
# not give -- so its absence is worth catching at build time rather than
# discovering on a wrist.
if [ "$WATCH_SHARES" = "YES" ] && ! codesign -d --entitlements - --xml "$COMPLICATION" 2>/dev/null \
     | plutil -convert xml1 -o - - 2>/dev/null \
     | grep -qF "group.$BUNDLE_ID.watch"; then
    echo "error: the complication is signed without the App Group entitlement." >&2
    echo "  It would render, and it would always say 'not recording'." >&2
    exit 1
fi

# ----------------------------------------------------------------- install

# An install closes the app, and with it a recording. The files say whether one is running; a
# device that does not answer is not held back by that.
recording() { python3 -I "$REPO_ROOT/Scripts/lib/device.py" recording "$1" "$2" 2>/dev/null; }
if recording "$UDID" "$BUNDLE_ID"; then give_up "Scribe is recording on the iPhone, so nothing was installed."; fi

echo "==> Installing"
set +e
xcrun devicectl device install app --device "$UDID" "$APP" \
    | grep -E "bundleID|installationURL"
INSTALL_STATUS="${PIPESTATUS[0]}"
set -e
[ "$INSTALL_STATUS" = "0" ] || give_up "The app was built and could not be put on the iPhone."

# The watch app is embedded in the phone app, so the phone is *supposed* to hand
# it to the watch on its own. On this setup that route fails: the transfer runs
# to completion and then the Watch app reverts to its Install button, leaving a
# placeholder on the wrist that says "unable to install Scribe, please try again
# later" and naming nothing. Installing straight to the watch works, and it
# reports a real reason when it does not, so it is the route this script takes.
#
# Best-effort on purpose. It needs a tunnel to the watch, which needs the watch
# awake, unlocked and on the same network as this Mac, and none of that is true
# at 10am on a Wednesday when the re-signing job runs. A watch that cannot be
# reached must not fail an otherwise good phone install -- but it must not pass
# silently either, because the whole point of the weekly job is that nothing
# expires without warning.
WATCH_APP="$APP/Watch/$WATCH_APP_NAME"
WATCH_DEVICE="$(xcrun devicectl list devices --json-output /dev/stdout --quiet 2>/dev/null \
    | python3 -c '
import json, sys
try:
    devices = json.load(sys.stdin).get("result", {}).get("devices", [])
except Exception:
    sys.exit(0)
for device in devices:
    hardware = device.get("hardwareProperties", {})
    # Simulated watches are listed here as well.
    if hardware.get("platform") == "watchOS" and hardware.get("reality", "physical") == "physical":
        print(hardware.get("udid", ""))
        break
' 2>/dev/null || true)"

if [ ! -d "$WATCH_APP" ]; then
    echo "warning: no watch app at $WATCH_APP, so nothing was sent to the watch" >&2
elif [ -z "$WATCH_DEVICE" ]; then
    echo "==> No paired watch is visible to this Mac; watch app not installed"
    WATCH_INSTALL_NOTE="not installed this run -- no watch was visible"
    WATCH_INSTALL_OK=0
elif recording "$WATCH_DEVICE" "$WATCH_BUNDLE_ID"; then
    echo "==> Scribe is recording on the watch, so it was left alone"
    WATCH_INSTALL_NOTE="not installed this run -- it was recording"
    WATCH_INSTALL_OK=0
elif xcrun devicectl device install app --device "$WATCH_DEVICE" "$WATCH_APP" \
        >/tmp/scribe-watch-install.log 2>&1; then
    echo "==> Installed watch app directly to the watch"
    grep -E "bundleID" /tmp/scribe-watch-install.log || true
    WATCH_INSTALL_NOTE="installed directly, this run"
    WATCH_INSTALL_OK=1
else
    echo "==> Could not install to the watch. Reason:"
    sed 's/^/    /' /tmp/scribe-watch-install.log | tail -6
    WATCH_INSTALL_NOTE="NOT installed -- see the reason above"
    WATCH_INSTALL_OK=0
fi

# On a scheduled run nobody is reading stdout, and this is the one outcome that
# needs a human: the profile was refreshed but could not be delivered, so the
# watch app keeps the old one and stops launching when it expires. The phone app
# is fine either way, which is exactly why this would otherwise go unnoticed
# until the wrist quietly stopped working.
if [ "$SCHEDULED" = "1" ] && [ "${WATCH_INSTALL_OK:-0}" != "1" ]; then
    osascript -e 'display notification "The watch app could not be reinstalled, so its provisioning will expire. Put the watch on its charger near this Mac and run Scripts/ios-install.sh." with title "Scribe: watch app needs attention"' >/dev/null 2>&1 || true
fi

if [ "$LAUNCH" = "1" ]; then
    echo "==> Launching"
    LAUNCH_OUTPUT="$(xcrun devicectl device process launch \
                     --device "$UDID" "$BUNDLE_ID" 2>&1 || true)"
    # Straight after an install the phone sometimes says no, and yes a moment later.
    case "$LAUNCH_OUTPUT" in *"Launched application"*) ;; *)
        sleep 5
        LAUNCH_OUTPUT="$(xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID" 2>&1 || true)" ;;
    esac
    case "$LAUNCH_OUTPUT" in
        *"Launched application"*) ;;
        *)
        cat >&2 <<EOF

The app is installed, but did not open by itself. If the iPhone is locked, that is why:
unlock it and open Scribe.

  If this is the first install from a new certificate, the phone needs the
  developer trusted once, by hand:

      Settings > General > VPN & Device Management > Developer App
      > Apple Development: <your Apple ID> > Trust

  This is a one-time step per certificate, not per install.
EOF
        ;;
    esac
fi

cat <<EOF

==> Done. The iPhone app works until $(when_here "$EXPIRY"),
             the Watch app until $(when_here "$WATCH_EXPIRY").

    Run this again before then, on any later day, and the seven days start anew.

    Watch app: ${WATCH_INSTALL_NOTE:-not attempted}$([ "$WATCH_SHARES" = "YES" ] || printf '\n    Its watch face will not show whether Scribe is recording, until Apple links its App Group again.')

    The watch app is installed straight to the watch rather than left for the
    phone to hand over, because that hand-over fails on this setup: it runs to
    completion and then offers Install again. A direct install needs the watch
    awake, unlocked and on the same network as this Mac. If it was skipped, put
    the watch on its charger near this Mac and re-run -- the phone app itself is
    already installed and does not need it.
EOF
