#!/bin/bash
# Build one spike binary.
#
#   ./build.sh Cleanup      -> bin/cleanup
#
# CRITICAL: swiftc on this toolchain defaults to target arm64-apple-macosx28.0,
# which is newer than the running OS (26.0). Binaries built at that target are
# rejected by LaunchServices (-10825) when bundled as an .app, so the target is
# pinned explicitly here.

set -euo pipefail
cd "$(dirname "$0")"

SRC="$1"
OUT="bin/$(echo "$SRC" | tr '[:upper:]' '[:lower:]')"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

mkdir -p bin logs

# -parse-as-library is required because a single-file swiftc invocation is
# otherwise treated as top-level code, which conflicts with @main.
xcrun swiftc \
    -target arm64-apple-macos26.0 \
    -sdk "$SDK" \
    -parse-as-library \
    -framework Speech \
    -framework AVFoundation \
    -O \
    -o "$OUT" \
    "$SRC.swift"

echo "built $OUT (target arm64-apple-macos26.0, sdk $(basename "$SDK"))"
