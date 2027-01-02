#!/bin/bash
# install.sh: puts the newest Scribe on a device, and then asks the device what it has.
#
#   Scripts/install.sh mac       the newest release from GitHub, into Applications
#   Scripts/install.sh iphone    built from this folder; takes the Watch along if it is near
#   Scripts/install.sh watch     only the Watch, with what was last built for the iPhone
#   Scripts/install.sh check     changes nothing, and says what each of them has
#
# Recordings, meetings and settings stay. While Scribe records, nothing is installed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
DEVICE=(python3 -I "$ROOT/Scripts/lib/device.py")
APP="${SCRIBE_INSTALL_TO:-/Applications/Scribe.app}"
BUILT="${SCRIBE_IOS_DERIVED_DATA:-/tmp/scribe-ios-dd}/Build/Products/Debug-iphoneos/Scribe.app"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/scribe-install.XXXXXX")"
trap '[ ! -d "$WORK/image" ] || hdiutil detach "$WORK/image" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

say()  { printf '%s\n' "$*"; }
stop() { printf '\nNothing was changed. %s\n' "$*" >&2; exit 1; }
part() { plutil -extract "$2" raw "$1" 2>/dev/null || true; }
source_version() { sed -n 's/.*MARKETING_VERSION = \([0-9.]*\);.*/\1/p' iOS/Scribe-iOS.xcodeproj/project.pbxproj | sort -u | tail -1; }

# The same name that Scripts/ios-install.sh gives the app.
# shellcheck source=/dev/null
[ ! -f Scripts/signing.local ] || . Scripts/signing.local
phone_bundle() {
    [ -z "${SCRIBE_BUNDLE_ID:-}" ] || { say "$SCRIBE_BUNDLE_ID"; return; }
    [ ! -d "$BUILT" ] || { part "$BUILT/Info.plist" CFBundleIdentifier; return; }
    local team="${SCRIBE_TEAM_ID:-$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject -nameopt multiline 2>/dev/null | awk -F'= *' '/organizationalUnitName/ {print $2; exit}')}"
    say "com.scribe.t$(printf '%s' "$team" | tr '[:upper:]' '[:lower:]')"
}

# ------------------------------------------------------------------- Mac

# "1.1.0 <sha256> <address>" of the newest release.
newest() {
    curl -fsSL --max-time 20 https://api.github.com/repos/BaselAbdul/Scribe/releases/latest | python3 -I -c '
import json, sys
r = json.load(sys.stdin); a = [x for x in r["assets"] if x["name"].endswith(".dmg")][0]
print(r["tag_name"].lstrip("v"), a["digest"].split(":")[1], a["browser_download_url"])' 2>/dev/null
}
running() { pgrep -f "^$APP/Contents/MacOS/Scribe" || true; }

check_mac() {
    local want="${1:-}" has pid started changed
    [ -n "$want" ] || want="$(newest | cut -d' ' -f1)" || true
    has="$(part "$APP/Contents/Info.plist" CFBundleShortVersionString)"
    [ -n "$has" ] || { say "Mac:     Scribe is not in Applications"; return 1; }
    if [ -z "$want" ]; then say "Mac:     $has. GitHub did not answer, so it cannot be compared."
    elif [ "$has" = "$want" ]; then say "Mac:     $has, the newest"
    elif is_newer "$has" "$want"; then say "Mac:     $has, newer than what is published ($want)"
    else say "Mac:     $has, and $want is out. Run Scripts/install.sh mac"; fi
    for pid in $(pgrep -x Scribe || true); do
        # An app that was replaced while it was open goes on running as the old one.
        started="$(LC_ALL=C date -j -f '%a %b %d %T %Y' "$(LC_ALL=C ps -o lstart= -p "$pid" | xargs)" +%s)"; changed="$(stat -f %c "$APP/Contents/MacOS/Scribe")"
        if [ "$(ps -o comm= -p "$pid")" != "$APP/Contents/MacOS/Scribe" ]; then say "         The one that is open is another copy: $(ps -o comm= -p "$pid" | sed 's#/Contents/MacOS/Scribe##')"
        elif [ "$started" -lt "$changed" ]; then say "         The one that is open was started before it was replaced. Quit it and open it again."
        else say "         The one that is open is this one"; fi
    done
    [ "$has" = "$want" ] || is_newer "$has" "${want:-$has}"
}
is_newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$1" ]; }

install_mac() {
    local version sum address image pid
    say "==> Asking GitHub for the newest release"
    read -r version sum address <<< "$(newest)" || true
    [ -n "${address:-}" ] || stop "GitHub did not answer. Is this Mac online?"
    say "    $version"
    local has; has="$(part "$APP/Contents/Info.plist" CFBundleShortVersionString)"
    if [ -n "$has" ] && is_newer "$has" "$version"; then stop "This Mac has $has, which is newer. To go back to $version, put Scribe in the Trash first."; fi
    image="$ROOT/build/Scribe-$version.dmg"
    if [ ! -f "$image" ] || [ "$(shasum -a 256 "$image" | cut -d' ' -f1)" != "$sum" ]; then
        say "==> Downloading it"; image="$WORK/Scribe.dmg"; curl -fL --progress-bar -o "$image" "$address" || stop "The download broke off."
    fi
    [ "$(shasum -a 256 "$image" | cut -d' ' -f1)" = "$sum" ] || stop "The file is not the one that was published."
    mkdir "$WORK/image"; hdiutil attach -nobrowse -readonly -mountpoint "$WORK/image" "$image" >/dev/null 2>&1 || stop "The file could not be opened."
    rm -rf "$APP.new"; ditto "$WORK/image/Scribe.app" "$APP.new"
    codesign --verify --deep --strict "$APP.new" 2>/dev/null || { rm -rf "$APP.new"; stop "Its signature is broken."; }

    for pid in $(running); do
        # While it records, a sound file is open for writing. One that is played is open for reading.
        if lsof -p "$pid" 2>/dev/null | grep -iE '\.(m4a|caf|wav)$' | awk '{print $4}' | grep -q '[wu]'; then rm -rf "$APP.new"; stop "Scribe is recording. Stop that first, and run this again."; fi
    done
    if [ -n "$(running)" ]; then
        say "==> Closing Scribe"
        osascript -l JavaScript -e 'ObjC.import("AppKit"); function run(pids) { for (const p of pids) $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(p)).terminate }' $(running) >/dev/null
        for _ in $(seq 60); do [ -n "$(running)" ] || break; sleep 1; done
        [ -z "$(running)" ] || { rm -rf "$APP.new"; stop "Scribe is still busy. Quit it yourself, and run this again."; }
    fi
    say "==> Putting it into Applications"
    [ ! -d "$APP" ] || mv "$APP" "$WORK/old.app"
    mv "$APP.new" "$APP" || { [ ! -d "$WORK/old.app" ] || mv "$WORK/old.app" "$APP"; stop "Applications could not be written to."; }
    cmp -s "$WORK/image/Scribe.app/Contents/MacOS/Scribe" "$APP/Contents/MacOS/Scribe" || { say "error: the copy differs from the release." >&2; exit 1; }
    open "$APP"; for _ in $(seq 20); do [ -z "$(running)" ] || break; sleep 0.5; done
    say; check_mac "$version"
}

# ------------------------------------------------------- iPhone and Watch

# check_device <name> <platform> <ending of its bundle> [the build it must have]
check_device() {
    local number has want status try; want="$(source_version)"
    number="$("${DEVICE[@]}" find "$2")" || { say "$1 none is paired with this Mac"; return 1; }
    # Right after an install a Watch is often gone for a moment, so then it is asked again.
    for try in 1 2 3; do
        status=0; has="$("${DEVICE[@]}" version "$number" "$(phone_bundle)$3")" || status=$?
        [ "$status" = 2 ] && [ -n "${4:-}" ] && [ "$try" != 3 ] || break
        sleep 5
    done
    case "$status" in
        1) say "$1 Scribe is not on it"; return 1 ;;
        2) say "$1 it did not answer. Unlock it, and keep it near this Mac."; return 1 ;;
    esac
    if [ "${has% *}" != "$want" ]; then say "$1 ${has% *}, and $want is the newest"; return 1; fi
    if [ -n "${4:-}" ] && [ "${has#* }" != "$4" ]; then say "$1 $want, but an earlier build of it"; return 1; fi
    say "$1 $want, the newest"
}

install_iphone() {
    Scripts/ios-install.sh "$@"
    local good=0
    say; check_device "iPhone: " iOS "" "$(part "$BUILT/Info.plist" CFBundleVersion)" || good=1
    check_device "Watch:  " watchOS .watchkitapp "$(part "$BUILT/Info.plist" CFBundleVersion)" || say "         To try only the Watch again: Scripts/install.sh watch"
    return "$good"
}

install_watch() {
    local watch="$BUILT/Watch/ScribeWatch.app" number ends state try first="Run Scripts/install.sh iphone first. It builds the app for both."
    [ -d "$watch" ] || stop "There is no built Watch app. $first"
    [ "$(part "$watch/Info.plist" CFBundleShortVersionString)" = "$(source_version)" ] || stop "The built Watch app is an older version. $first"
    [ "$(git log -1 --format=%ct -- iOS 2>/dev/null || echo 0)" -le "$(part "$watch/Info.plist" CFBundleVersion)" ] || stop "The code has changed since the Watch app was built. $first"
    ends="$(security cms -D -i "$watch/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw - 2>/dev/null)"
    [ "$(date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$ends" +%s)" -gt "$(date +%s)" ] || stop "Apple's seven days for this build are over. $first"
    number="$("${DEVICE[@]}" find watchOS)" || stop "No Watch is paired with this Mac."
    say "==> Looking for the Watch. Unlock it, and keep it near this Mac."
    for try in 1 2 3 4 5 6; do
        state=0; "${DEVICE[@]}" recording "$number" "$(phone_bundle).watchkitapp" || state=$?
        [ "$state" != 0 ] || stop "Scribe is recording on the Watch. Stop that first, and run this again."
        if [ "$state" = 1 ] || "${DEVICE[@]}" version "$number" "$(phone_bundle).watchkitapp" >/dev/null; then
            say "==> Installing. This can take a few minutes."
            if xcrun devicectl device install app --device "$number" "$watch" >"$WORK/log" 2>&1; then
                say; check_device "Watch:  " watchOS .watchkitapp "$(part "$watch/Info.plist" CFBundleVersion)"; return
            fi
            grep -m1 ERROR "$WORK/log" | cut -c1-160 || true
        fi
        [ "$try" = 6 ] || { say "    It did not answer. Trying again ($try of 5)"; sleep 10; }
    done
    say "The Watch was not reached. Put it on its charger near this Mac, unlock it, and run this again." >&2; exit 1
}

case "${1:-}" in
    mac)    install_mac ;;
    iphone) shift; install_iphone "$@" ;;
    watch)  install_watch ;;
    check)  # All at once, because a device that is far away takes its time.
            check_mac >"$WORK/1" & check_device "iPhone: " iOS "" >"$WORK/2" & check_device "Watch:  " watchOS .watchkitapp >"$WORK/3" & wait
            cat "$WORK/1" "$WORK/2" "$WORK/3" ;;
    *)      sed -n '2,9p' "$0"; exit 2 ;;
esac
