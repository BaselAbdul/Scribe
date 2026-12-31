#!/bin/bash
# build-ios.sh — build the iOS app, and optionally run it in the simulator.
#
# Why this exists rather than a bare xcodebuild line: the two platforms in this
# repo are on two different toolchains on purpose, and getting that wrong is
# silent rather than loud.
#
#   * macOS stays on whatever `xcode-select` points at — stable Xcode. The
#     macOS app builds green there and Scripts/bundle.sh signs against it.
#     Nothing here should disturb that, so this script never runs
#     `xcode-select` and never exports DEVELOPER_DIR beyond its own process.
#
#   * iOS needs the beta. The phone is running a beta iOS whose SDK stable
#     Xcode does not have; building against an older SDK produces a bundle
#     that devicectl may refuse outright, and the failure arrives at install
#     time rather than at build time.
#
# An already-set DEVELOPER_DIR wins, so a caller who knows better is not
# overridden. Otherwise the beta is used if it is there. If neither yields a
# toolchain with an iPhone platform, this fails with a sentence rather than
# letting xcodebuild emit "unable to find a destination" and leaving the reason
# to be guessed.
#
# Usage:
#   Scripts/build-ios.sh                 # build for the simulator
#   Scripts/build-ios.sh --device        # build for a device (needs signing)
#   Scripts/build-ios.sh --run           # build, install and launch in the simulator
#   Scripts/build-ios.sh --release       # Release configuration

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT="iOS/Scribe-iOS.xcodeproj"
SCHEME="ScribeMobile"
# Under /tmp on purpose: derived data for this project runs to hundreds of
# megabytes and the volume this repo lives on is routinely near full.
DERIVED="${SCRIBE_IOS_DERIVED_DATA:-/tmp/scribe-ios-dd}"
CONFIGURATION="Debug"
DESTINATION_KIND="simulator"
RUN=0

for arg in "$@"; do
    case "$arg" in
        --device)  DESTINATION_KIND="device" ;;
        --run)     RUN=1 ;;
        --release) CONFIGURATION="Release" ;;
        --help|-h) sed -n '2,30p' "$0"; exit 0 ;;
        *) echo "error: unknown option $arg" >&2; exit 2 ;;
    esac
done

# ---------------------------------------------------------------- toolchain

BETA_DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"

if [ -n "${DEVELOPER_DIR:-}" ]; then
    echo "==> Using DEVELOPER_DIR from the environment"
elif [ -d "$BETA_DEVELOPER_DIR/Platforms/iPhoneOS.platform" ]; then
    export DEVELOPER_DIR="$BETA_DEVELOPER_DIR"
    echo "==> Using Xcode-beta for iOS (macOS builds stay on xcode-select's Xcode)"
else
    # No beta. Fall back to the selected Xcode, but only if it can actually
    # build for iOS -- a Command Line Tools-only selection cannot, and saying
    # so here is far more useful than the error xcodebuild would give.
    SELECTED="$(xcode-select -p)"
    if [ ! -d "$SELECTED/Platforms/iPhoneOS.platform" ]; then
        cat >&2 <<EOF
error: no toolchain with an iOS platform was found.

  Looked for Xcode-beta at:
      $BETA_DEVELOPER_DIR
  and xcode-select points at:
      $SELECTED
  which has no Platforms/iPhoneOS.platform.

  Install Xcode-beta, or set DEVELOPER_DIR to an Xcode that has the iOS SDK.
EOF
        exit 1
    fi
    export DEVELOPER_DIR="$SELECTED"
    echo "==> Xcode-beta not found; falling back to $SELECTED"
fi

printf '    %s\n' "$(xcodebuild -version | tr '\n' ' ')"

IOS_SDK="$(xcodebuild -showsdks 2>/dev/null | sed -n 's/.*-sdk \(iphoneos[0-9.]*\)$/\1/p' | tail -1)"
if [ -z "$IOS_SDK" ]; then
    echo "error: $DEVELOPER_DIR has no iOS SDK installed." >&2
    exit 1
fi
printf '    iOS SDK: %s\n' "$IOS_SDK"

# ------------------------------------------------------------- destination

if [ "$DESTINATION_KIND" = "device" ]; then
    DESTINATION="generic/platform=iOS"
    SIGNING=()
else
    # Newest available iOS runtime, so verification matches the phone rather
    # than whatever happens to be listed first.
    UDID="${SCRIBE_SIM_UDID:-}"
    if [ -z "$UDID" ]; then
        UDID="$(xcrun simctl list devices available -j \
            | /usr/bin/python3 -c '
import json,sys,re
data = json.load(sys.stdin)["devices"]
best = None
for runtime, devices in data.items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m:
        continue
    version = (int(m.group(1)), int(m.group(2)))
    for device in devices:
        if "iPhone" not in device["name"]:
            continue
        if best is None or version > best[0]:
            best = (version, device["udid"], device["name"], runtime)
print(best[1] if best else "")
')"
    fi
    if [ -z "$UDID" ]; then
        echo "error: no iPhone simulator is available in this toolchain." >&2
        exit 1
    fi
    DESTINATION="platform=iOS Simulator,id=$UDID"
    # Signed by nobody in particular, which needs no Apple ID. Not unsigned: then the app has
    # no entitlements, its parts cannot share anything, and the system's Shortcuts service
    # refuses to talk to the Listen control, which WidgetKit answers by ending the extension.
    SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)
    printf '    simulator: %s\n' "$UDID"
fi

# ------------------------------------------------------------------ build

echo "==> Building $SCHEME ($CONFIGURATION)"
xcodebuild build \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -destination "$DESTINATION" \
    -derivedDataPath "$DERIVED" \
    ${SIGNING[@]+"${SIGNING[@]}"} \
    | grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)" || true

APP="$DERIVED/Build/Products/$CONFIGURATION-iphonesimulator/Scribe.app"
if [ "$DESTINATION_KIND" = "simulator" ] && [ -d "$APP" ]; then
    printf '    %s\n' "$APP"
    # The deployment target is load-bearing: a Mach-O minos above the phone's
    # OS makes devicectl refuse to install, so it is printed rather than
    # trusted.
    printf '    minos: %s\n' \
        "$(xcrun vtool -show-build-version "$APP/Scribe" 2>/dev/null \
           | sed -n 's/.*minos \([0-9.]*\).*/\1/p' | head -1)"
fi

if [ "$RUN" = "1" ] && [ "$DESTINATION_KIND" = "simulator" ]; then
    echo "==> Installing and launching"
    xcrun simctl boot "$UDID" 2>/dev/null || true
    xcrun simctl install "$UDID" "$APP"
    xcrun simctl launch "$UDID" com.scribe.mobile
fi
