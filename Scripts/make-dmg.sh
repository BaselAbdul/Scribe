#!/bin/bash
# make-dmg.sh — wrap the signed Scribe.app in a styled, signed disk image.
#
# Expects Scribe.app to exist already. It does not build it: bundle.sh ends in
# `open`, and a packaging script has no business launching the app. Run
#     LAUNCH=0 Scripts/bundle.sh
# first if the bundle is missing or stale.
#
# Six things here are deliberate:
#
#  1. The signing identity is resolved with bundle.sh's check, not just its
#     name. Two certificates called "Scribe Local Signing" mean two leaf
#     hashes, codesign would silently pick one, and the microphone grant is
#     pinned to the leaf — so an ambiguous identity has to be a hard error
#     rather than a warning, here as much as there.
#
#  2. The window is styled by mounting a read-write image and driving Finder,
#     because the icon positions, background and view options live in a
#     .DS_Store that only Finder writes. That needs the Automation permission
#     (System Settings > Privacy & Security > Automation); the first run
#     prompts, and the prompt blocks until it is answered.
#
#  3. The background is one TIFF holding a 1x and a 2x image rather than two
#     files. Finder's view options store a single file reference, so that
#     container is the only way to give it both and let it choose.
#
#  4. Every coordinate comes out of Resources/dmg/layout.conf, which
#     Resources/dmg/dmg-background.swift both writes and draws from. A Finder
#     `position` is the centre of the icon glyph and shares its coordinate
#     space with the background image, so the arrow between the two icons lines
#     up only for as long as those numbers have exactly one home. Note that
#     `bounds` is the whole window frame, title bar included, while the
#     background gets only what is left below it.
#
#  5. The volume icon is installed *after* the styling. Finder clears the
#     volume's custom-icon flag and deletes .VolumeIcon.icns while it writes
#     the view options, so doing it in the obvious order — icon first, because
#     that is when the other files are staged — silently ships a generic drive.
#
#  6. The image is signed after conversion, never before. Signing the
#     read-write image and then converting drops the signature, silently.
#
# Usage: Scripts/make-dmg.sh
#        IDENTITY=... VOL_NAME=... OUT_DIR=... Scripts/make-dmg.sh
#        FORCE_ARTWORK=1 Scripts/make-dmg.sh    # redraw the background first

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

IDENTITY="${IDENTITY:-Scribe Local Signing}"
APP="${APP:-$REPO_ROOT/Scribe.app}"
VOL_NAME="${VOL_NAME:-Scribe}"
ASSETS="$REPO_ROOT/Resources/dmg"
INFO_PLIST="$REPO_ROOT/Resources/Info.plist"
ICNS="$REPO_ROOT/Resources/Scribe.icns"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/build}"

# Absolute screen coordinates, because that is what a .DS_Store stores. Chosen
# to sit clear of the menu bar and to fit a 1280x800 display, rather than
# centred on whichever screen happened to build the image.
WIN_X="${WIN_X:-240}"
WIN_Y="${WIN_Y:-140}"

STAGE=""
RW_DMG=""
STYLE_LOG=""
DEV=""

# ---------------------------------------------------------------- housekeeping

# Only ever detaches attached disk images. A physical volume that happens to be
# called Scribe must not be ejected by a packaging script.
image_mounted_at() {
    hdiutil info 2>/dev/null | awk -F'\t' -v mp="$1" '
        { for (i = 1; i <= NF; i++) if ($i == mp) { found = 1 } }
        END { exit !found }'
}

detach_volume() {
    local mp="$1"
    image_mounted_at "$mp" || return 0
    hdiutil detach "$mp" -quiet 2>/dev/null \
        || { sleep 2; hdiutil detach "$mp" -force -quiet 2>/dev/null; } \
        || echo "    warning: could not detach $mp"
}

cleanup() {
    local rc=$?
    set +e
    [ -n "$DEV" ] && image_mounted_at "/Volumes/$VOL_NAME" && detach_volume "/Volumes/$VOL_NAME"
    [ -n "$STAGE" ] && rm -rf "$STAGE"
    [ -n "$RW_DMG" ] && rm -f "$RW_DMG"
    [ -n "$STYLE_LOG" ] && rm -f "$STYLE_LOG"
    if [ "$rc" -ne 0 ]; then
        echo "==> failed (exit $rc); intermediates removed, no volume left mounted"
    fi
    return $rc
}
trap cleanup EXIT

# ------------------------------------------------------------------- preflight

# Deliberately no -v, for the reason bundle.sh gives: that flag keeps only
# certificates with a valid trust chain, which a self-signed one never has.
MATCHES=$(security find-identity -p codesigning | grep -F "\"$IDENTITY\"" || true)
COUNT=$(printf '%s' "$MATCHES" | grep -c . || true)
if [ "$COUNT" -eq 0 ]; then
    echo "error: signing identity '$IDENTITY' not found."
    echo "Run Scripts/make-cert.sh first (it is free and takes a second)."
    exit 1
fi
if [ "$COUNT" -gt 1 ]; then
    echo "error: '$IDENTITY' is ambiguous — $COUNT certificates share that name:"
    printf '%s\n' "$MATCHES"
    echo "Delete the stale ones, or run FORCE=1 Scripts/make-cert.sh to reset."
    exit 1
fi
echo "==> Signing identity: $(printf '%s' "$MATCHES" | awk '{print $2}')"

[ -d "$APP" ] || { echo "error: $APP not found. Run: LAUNCH=0 Scripts/bundle.sh"; exit 1; }
[ -f "$INFO_PLIST" ] || { echo "error: $INFO_PLIST not found"; exit 1; }
[ -f "$ICNS" ] || { echo "error: $ICNS not found. Run Scripts/make-icon.sh."; exit 1; }
[ -f "$ASSETS/INSTALL.txt" ] || { echo "error: $ASSETS/INSTALL.txt not found"; exit 1; }

# Packaging an app whose signature is already broken produces a DMG that fails
# on the user's machine instead of on this one.
codesign --verify --deep --strict "$APP" 2>/dev/null \
    || { echo "error: $APP does not pass codesign --verify. Rebuild it."; exit 1; }

VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$INFO_PLIST")"
BUILD="$(plutil -extract CFBundleVersion raw -o - "$INFO_PLIST")"
[ -n "$VERSION" ] || { echo "error: CFBundleShortVersionString missing from $INFO_PLIST"; exit 1; }

# The bundle carries its own copy of Info.plist. If they have drifted, the DMG
# would be named after a version the app inside it does not claim.
APP_VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [ "$APP_VERSION" != "$VERSION" ]; then
    echo "    warning: $APP reports version $APP_VERSION, Resources/Info.plist says $VERSION"
    echo "             the bundle is stale; run LAUNCH=0 Scripts/bundle.sh"
fi
echo "==> Version $VERSION (build $BUILD)"

# --------------------------------------------------------------------- artwork

# Committed, like Resources/Scribe.icns, and redrawn only when its source moves
# ahead of it. Keeps swiftc out of the normal packaging path.
if [ "${FORCE_ARTWORK:-0}" = "1" ] \
   || [ ! -f "$ASSETS/background.tiff" ] \
   || [ ! -f "$ASSETS/layout.conf" ] \
   || [ "$ASSETS/dmg-background.swift" -nt "$ASSETS/background.tiff" ]; then
    echo "==> Drawing the background"
    TOOL="$(mktemp -d)/dmg-background"
    swiftc -O -target arm64-apple-macos14.4 "$ASSETS/dmg-background.swift" -o "$TOOL"
    "$TOOL" "$ASSETS/background.png" "$ASSETS/background@2x.png"
    "$TOOL" --layout > "$ASSETS/layout.conf"
    # One file with a 1x directory and a 2x directory; see note 3.
    tiffutil -cathidpicheck "$ASSETS/background.png" "$ASSETS/background@2x.png" \
        -out "$ASSETS/background.tiff" >/dev/null
    rm -rf "$(dirname "$TOOL")"
fi

# shellcheck source=../Resources/dmg/layout.conf
. "$ASSETS/layout.conf"

# Finder's window `bounds` measure the whole frame, title bar included, while
# the background is drawn only in what is left underneath it. Asking for the
# image's own height would therefore lose a title bar's worth off the top.
WIN_H_FRAME=$(( DMG_WIN_H + DMG_TITLEBAR ))

# ----------------------------------------------------------------------- stage

DMG="$OUT_DIR/Scribe-$VERSION.dmg"
mkdir -p "$OUT_DIR"
RW_DMG="$OUT_DIR/.Scribe-$VERSION-rw.dmg"
rm -f "$RW_DMG" "$DMG"

# A volume of this name still mounted from an interrupted run would make hdiutil
# mount ours as "Scribe 1", and every path below would then be wrong.
detach_volume "/Volumes/$VOL_NAME"

STAGE="$(mktemp -d)"
echo "==> Staging"
# ditto, not cp: it carries extended attributes and the signature's sealed
# resources across intact.
ditto "$APP" "$STAGE/Scribe.app"
ln -s /Applications "$STAGE/Applications"
cp "$ASSETS/INSTALL.txt" "$STAGE/INSTALL.txt"
mkdir -p "$STAGE/.background"
cp "$ASSETS/background.tiff" "$STAGE/.background/background.tiff"
printf '    %s\n' "$(ls -A "$STAGE" | tr '\n' ' ')"

# HFS+ rather than APFS: Finder's .DS_Store styling is what this whole script
# exists for, and it is HFS+ that every macOS still mounts without comment.
STAGE_KB=$(du -sk "$STAGE" | cut -f1)
SIZE_KB=$(( STAGE_KB * 12 / 10 + 20480 ))
echo "==> Creating read-write image (${SIZE_KB}k)"
hdiutil create -quiet -srcfolder "$STAGE" -volname "$VOL_NAME" \
    -fs HFS+ -fsargs "-c c=64,a=16,e=16" -format UDRW -size "${SIZE_KB}k" "$RW_DMG"

# No -nobrowse: Finder has to be able to see the volume to script it. -mountpoint
# draws a deprecation warning and is kept anyway — without it a leftover volume
# of the same name puts ours on /Volumes/Scribe 1 and every path below is wrong.
DEV="$(hdiutil attach -readwrite -noverify -noautoopen \
        -mountpoint "/Volumes/$VOL_NAME" "$RW_DMG" \
        | awk -F'\t' '/Apple_HFS|Apple_APFS/ {print $1; exit}' | tr -d ' ')"
[ -n "$DEV" ] || { echo "error: could not attach $RW_DMG"; exit 1; }
echo "    attached $DEV at /Volumes/$VOL_NAME"

# --------------------------------------------------------------------- styling

echo "==> Styling the window via Finder"
STYLE_LOG="$(mktemp)"
osascript - "$VOL_NAME" \
    "$WIN_X" "$WIN_Y" "$DMG_WIN_W" "$WIN_H_FRAME" \
    "$DMG_ICON_SIZE" "$DMG_TEXT_SIZE" \
    "$DMG_APP_X" "$DMG_APP_Y" "$DMG_APPS_X" "$DMG_APPS_Y" \
    "$DMG_README_X" "$DMG_README_Y" 2>"$STYLE_LOG" >/dev/null <<'APPLESCRIPT'
on run argv
    set volName to item 1 of argv
    set wx to (item 2 of argv) as integer
    set wy to (item 3 of argv) as integer
    set ww to (item 4 of argv) as integer
    set wh to (item 5 of argv) as integer
    set iconSize to (item 6 of argv) as integer
    set textSize to (item 7 of argv) as integer
    set appX to (item 8 of argv) as integer
    set appY to (item 9 of argv) as integer
    set appsX to (item 10 of argv) as integer
    set appsY to (item 11 of argv) as integer
    set readmeX to (item 12 of argv) as integer
    set readmeY to (item 13 of argv) as integer

    tell application "Finder"
        tell disk volName
            open
            set theWindow to container window
            set current view of theWindow to icon view
            set toolbar visible of theWindow to false
            set statusbar visible of theWindow to false
            -- Hiding the toolbar takes the sidebar with it on most releases;
            -- collapsing it explicitly covers the ones where it does not.
            try
                set sidebar width of theWindow to 0
            end try
            set the bounds of theWindow to {wx, wy, wx + ww, wy + wh}

            set opts to the icon view options of theWindow
            set arrangement of opts to not arranged
            set icon size of opts to iconSize
            set text size of opts to textSize
            set label position of opts to bottom
            set shows item info of opts to false
            set shows icon preview of opts to true
            -- Resolved against the disk being told, so it stays valid at
            -- whatever mount point the image lands on.
            set background picture of opts to file ".background:background.tiff"

            set position of item "Scribe.app" of theWindow to {appX, appY}
            set position of item "Applications" of theWindow to {appsX, appsY}
            set position of item "INSTALL.txt" of theWindow to {readmeX, readmeY}

            -- Positioning an item selects it, and a shipped image should not
            -- open with a highlighted filename in it.
            select {}

            update without registering applications
            delay 1
            close
        end tell

        -- Reopening reads the window back off the .DS_Store that was just
        -- written, so what this reports is the persisted state and not the
        -- in-memory state that was set above.
        delay 1
        tell disk volName
            open
            delay 1
            set theWindow to container window
            set opts to the icon view options of theWindow
            set b to the bounds of theWindow
            log "bounds=" & (item 1 of b) & "," & (item 2 of b) & "," & ¬
                (item 3 of b) & "," & (item 4 of b)
            log "view_is_icon=" & ((current view of theWindow) is icon view)
            log "icon_size=" & (icon size of opts)
            log "text_size=" & (text size of opts)
            log "toolbar_visible=" & (toolbar visible of theWindow)
            log "statusbar_visible=" & (statusbar visible of theWindow)
            -- `background picture` is deliberately not read back here: it
            -- returns an opaque «class ibkg» that has no name and cannot be
            -- compared to anything. The .DS_Store is checked for it instead.
            -- A coordinate pair coerced straight to text concatenates without a
            -- separator, so {180, 216} would read as "180216". Hence by item.
            repeat with spec in {{"app", "Scribe.app"}, ¬
                                 {"apps", "Applications"}, ¬
                                 {"readme", "INSTALL.txt"}}
                set p to position of item (item 2 of spec) of theWindow
                log (item 1 of spec) & "=" & (item 1 of p) & "," & (item 2 of p)
            end repeat
            close
        end tell
    end tell
end run
APPLESCRIPT

sed 's/^/    /' "$STYLE_LOG"

# Finder accepts every assignment above without complaint and then quietly
# ignores some of them if the window was in the wrong state, so the values are
# read back and compared rather than trusted.
expect() {
    grep -qxF "$1" "$STYLE_LOG" && return 0
    echo "error: Finder did not persist '$1'"
    echo "       what it reported instead:"
    sed 's/^/       /' "$STYLE_LOG"
    exit 1
}
expect "bounds=$WIN_X,$WIN_Y,$((WIN_X + DMG_WIN_W)),$((WIN_Y + WIN_H_FRAME))"
expect "view_is_icon=true"
expect "icon_size=$DMG_ICON_SIZE"
expect "toolbar_visible=false"
expect "app=$DMG_APP_X,$DMG_APP_Y"
expect "apps=$DMG_APPS_X,$DMG_APPS_Y"
expect "readme=$DMG_README_X,$DMG_README_Y"
rm -f "$STYLE_LOG"

DS="/Volumes/$VOL_NAME/.DS_Store"
[ -f "$DS" ] || { echo "error: Finder wrote no .DS_Store; the styling was not saved"; exit 1; }
# The one setting AppleScript will not report back. Both strings live in the
# icvp property list as plain text, so grep is enough and needs no parser.
for needle in backgroundImageAlias background.tiff; do
    grep -aq "$needle" "$DS" \
        || { echo "error: .DS_Store has no '$needle'; the background was not set"; exit 1; }
done
echo "    .DS_Store carries the background alias ($(stat -f%z "$DS") bytes)"

# ---------------------------------------------------------------- volume icon

# Strictly after the styling, never before. Finder clears the volume's
# kHasCustomIcon flag and deletes .VolumeIcon.icns as part of writing the view
# options — install the icon first and the mounted disk comes out generic, with
# nothing in any log to say why.
echo "==> Blessing the volume icon"
cp "$ICNS" "/Volumes/$VOL_NAME/.VolumeIcon.icns"
# kHasCustomIcon in the volume's Finder flags. SetFile ships with the command
# line tools; the xattr form writes the same bit of FinderInfo directly, and is
# there for machines that have the tools uninstalled.
if command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "/Volumes/$VOL_NAME"
else
    xattr -wx com.apple.FinderInfo \
        "0000000000000000040000000000000000000000000000000000000000000000" \
        "/Volumes/$VOL_NAME"
fi
FLAGS="$(GetFileInfo -a "/Volumes/$VOL_NAME" 2>/dev/null || echo '')"
case "$FLAGS" in
    *C*) echo "    custom icon flag set (flags $FLAGS)" ;;
    *)   echo "error: kHasCustomIcon did not stick (flags '${FLAGS:-unknown}')"; exit 1 ;;
esac
[ -f "/Volumes/$VOL_NAME/.VolumeIcon.icns" ] \
    || { echo "error: .VolumeIcon.icns is missing; the volume icon would be generic"; exit 1; }

# Recreated on every mount and pure noise inside a shipped image. Removed last,
# so nothing above has a chance to put it back.
rm -rf "/Volumes/$VOL_NAME/.fseventsd" "/Volumes/$VOL_NAME/.Trashes" 2>/dev/null || true
echo "    volume root: $(ls -A "/Volumes/$VOL_NAME" | tr '\n' ' ')"

sync
detach_volume "/Volumes/$VOL_NAME"
DEV=""

# ------------------------------------------------------------------ compress

echo "==> Converting to compressed read-only (UDZO)"
hdiutil convert -quiet "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG"
rm -f "$RW_DMG"
RW_DMG=""

# --------------------------------------------------------------------- sign

echo "==> Signing the image with '$IDENTITY'"
codesign --force --sign "$IDENTITY" --timestamp=none "$DMG"
codesign --verify --verbose=2 "$DMG" 2>&1 | tail -1
hdiutil verify "$DMG" 2>&1 | tail -1

echo "==> $DMG"
echo "    $(du -h "$DMG" | cut -f1)  ($(stat -f%z "$DMG") bytes)"
echo
echo "The app inside is self-signed and not notarized, so the first launch on"
echo "any machine needs System Settings > Privacy & Security > Open Anyway."
echo "INSTALL.txt in the image says so in plain words; do not remove it."
