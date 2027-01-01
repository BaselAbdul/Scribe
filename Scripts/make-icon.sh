#!/bin/bash
# make-icon.sh — regenerate the app icons, light and dark, from the master artwork.
#
# Not run by bundle.sh. What it makes is committed, so this only needs running when
# Resources/AppIcon.master.jpg changes.
#
# Two things here are deliberate:
#
# 1. Every size is resampled from the 1024 master, never from the previous
#    (smaller) size. Chained reductions compound the filter's softening, and it
#    shows first on the waveform bars, which are barely two pixels wide by 32pt.
#
# 2. make-icon.swift does the cropping and masking rather than sips. The master
#    is a rounded tile sitting on a white page; scaled as-is the page becomes an
#    opaque white square in the Dock with the icon floating inside it. sips has
#    no way to express "make everything outside the rounded corners transparent".
#
# Usage: Scripts/make-icon.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

MASTER="$REPO_ROOT/Resources/AppIcon.master.jpg"
OUT="$REPO_ROOT/Resources/Scribe.icns"
BUILD=/tmp/scribe-icon
ICONSET="$BUILD/Scribe.iconset"

[ -f "$MASTER" ] || { echo "error: master artwork not found at $MASTER"; exit 1; }

mkdir -p "$BUILD"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

echo "==> Building make-icon"
swiftc -O -target arm64-apple-macos14.4 Scripts/make-icon.swift -o "$BUILD/make-icon"

echo "==> Cropping the tile out of the page and masking the corners"
"$BUILD/make-icon" "$MASTER" "$BUILD/icon-1024.png"

echo "==> Resampling (each size from the 1024 master)"
# name:pixels. 16/32/128/256/512 pt at 1x and 2x is what iconutil expects; the
# duplicated pixel sizes are intentional, macOS picks by point size and scale.
for spec in \
    icon_16x16:16       icon_16x16@2x:32 \
    icon_32x32:32       icon_32x32@2x:64 \
    icon_128x128:128    icon_128x128@2x:256 \
    icon_256x256:256    icon_256x256@2x:512 \
    icon_512x512:512    icon_512x512@2x:1024
do
    name="${spec%%:*}"
    px="${spec##*:}"
    sips -s format png -z "$px" "$px" "$BUILD/icon-1024.png" --out "$ICONSET/$name.png" >/dev/null
done
printf '    %s\n' "$(ls "$ICONSET" | tr '\n' ' ')"

echo "==> Compiling $OUT"
iconutil -c icns "$ICONSET" -o "$OUT"
echo "    $(du -h "$OUT" | cut -f1)  $OUT"

# ---------------------------------------------------------------- in the dark
#
# From macOS 26 an icon has layers, and a look for the dark. The light look in
# Resources/Scribe.icon is the picture that the iPhone has; the dark one is the same ribbon in
# silver, on black. Older systems go on using the .icns above, which has only the light one.
echo "==> Drawing the dark icon"
swiftc -O -target arm64-apple-macos14.4 Scripts/make-dark-icon.swift -o "$BUILD/make-dark-icon"
"$BUILD/make-dark-icon" "$MASTER" "$BUILD/dark"
LAYERS="$REPO_ROOT/Resources/Scribe.icon"
PHONE="$REPO_ROOT/iOS/ScribeMobile/Assets.xcassets/AppIcon.appiconset"
cp "$BUILD/dark/ribbon.png" "$BUILD/dark/wave.png" "$LAYERS/Assets/"
cp "$PHONE/AppIcon-1024.png" "$LAYERS/Assets/light.png"
cp "$BUILD/dark/dark.png" "$PHONE/AppIcon-dark-1024.png"

echo "==> Compiling Resources/Assets.car"
mkdir -p "$BUILD/car"
xcrun actool "$LAYERS" --compile "$BUILD/car" --app-icon Scribe --platform macosx --target-device mac \
    --minimum-deployment-target 14.4 --output-partial-info-plist "$BUILD/car/partial.plist" >"$BUILD/actool.log" 2>&1 \
    || { cat "$BUILD/actool.log"; exit 1; }
cp "$BUILD/car/Assets.car" "$REPO_ROOT/Resources/Assets.car"
echo "    $(du -h "$REPO_ROOT/Resources/Assets.car" | cut -f1)  $REPO_ROOT/Resources/Assets.car"
