#!/bin/bash
# bundle-ocr-test.sh — run the OCR probe from inside a signed .app bundle.
#
# The accurate recognition level fails in a bare command-line tool on this
# machine with an `e5rt` (Apple Neural Engine runtime) error, at every revision,
# on every compute device, through both the old and the new Vision API. Before
# designing around that, it is worth knowing whether it is a property of the
# machine or a property of *how the process was started* — a command-line tool
# has no bundle identifier, no Info.plist and no code signature, and Vision's
# model loading has been known to care.
#
# This is the same assembly and signing path Scripts/bundle.sh uses for the real
# app, cut down to one binary and no resources, so a difference in the result is
# a difference in the bundle rather than in the toolchain.
#
# Writes its findings to /tmp/scribe-ocr-bundle-result.txt, because a bundle
# launched through LaunchServices has no terminal to print to.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

IDENTITY="${IDENTITY:-Scribe Local Signing}"
APP=/tmp/ScribeOCRTest.app
RESULT=/tmp/scribe-ocr-bundle-result.txt

rm -f "$RESULT"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

xcrun swiftc -O -target arm64-apple-macos14.4 -o "$APP/Contents/MacOS/ScribeOCRTest" BundleOCR.swift

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>ScribeOCRTest</string>
	<key>CFBundleIdentifier</key><string>com.scribe.ocrtest</string>
	<key>CFBundleExecutable</key><string>ScribeOCRTest</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>NSPrincipalClass</key><string>NSApplication</string>
	<key>LSMinimumSystemVersion</key><string>14.4</string>
	<key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

if security find-identity -p codesigning | grep -qF "\"$IDENTITY\""; then
    codesign --force --sign "$IDENTITY" --identifier com.scribe.ocrtest \
        --timestamp=none "$APP" >/dev/null 2>&1
    echo "signed with '$IDENTITY'"
else
    codesign --force --sign - --identifier com.scribe.ocrtest "$APP" >/dev/null 2>&1
    echo "signed ad-hoc ('$IDENTITY' not found)"
fi

# Through LaunchServices, never by executing the binary: the responsible process
# for anything TCC- or asset-related has to be the bundle itself.
open "$APP"

for _ in $(seq 1 40); do
    [ -f "$RESULT" ] && break
    sleep 0.5
done

if [ -f "$RESULT" ]; then
    cat "$RESULT"
else
    echo "the bundle produced no result within 20 s"
    exit 1
fi
