#!/bin/bash
# Assemble, sign and launch the S3 probe.
#
# Critical: launch with `open`, never ./S3Probe.app/Contents/MacOS/S3Probe.
# Direct execution makes the shell the responsible process and TCC denies
# system-audio capture silently.

set -euo pipefail
cd "$(dirname "$0")"

IDENTITY="${IDENTITY:-Scribe Local Signing}"
APP="build/S3Probe.app"
LOG=/tmp/scribe-s3.log

rm -rf build
mkdir -p "$APP/Contents/MacOS"

echo "==> Compiling"
# -target is mandatory: swiftc defaults to arm64-apple-macosx28.0 on this
# toolchain, which is NEWER than the running OS, and LaunchServices then
# refuses to launch the bundle with -10825 (incompatible application version).
swiftc -O main.swift -o "$APP/Contents/MacOS/S3Probe" \
  -target arm64-apple-macos14.4 \
  -framework AppKit -framework CoreAudio -framework AudioToolbox

vtool -show-build-version "$APP/Contents/MacOS/S3Probe" 2>&1 | sed 's/^/    /'

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>S3Probe</string>
  <key>CFBundleIdentifier</key><string>com.scribe.s3probe</string>
  <key>CFBundleName</key><string>S3Probe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.4</string>
  <key>LSUIElement</key><true/>
  <key>NSAudioCaptureUsageDescription</key>
  <string>S3 probe verifies that a self-signed app can capture system audio.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>S3 probe verifies microphone access.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Signing with '$IDENTITY' (no hardened runtime, no sandbox)"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP"

echo "==> Designated requirement:"
codesign -d -r- "$APP" 2>&1 | sed 's/^/    /'
echo "==> cdhash:"
codesign -dvvv "$APP" 2>&1 | grep -E "CandidateCDHash sha256|Identifier|Authority" | sed 's/^/    /'

rm -f "$LOG"
echo "==> Launching via LaunchServices (open)"
open -W "$APP" || echo "    (exited non-zero)"

echo "==> Log:"
cat "$LOG" 2>/dev/null || echo "    NO LOG WRITTEN"
