#!/bin/bash
# build.sh — compile the screen-text probe.
#
# swiftc directly rather than through SwiftPM: this is a spike, and the point of
# it is to answer questions about Vision and ScreenCaptureKit before any of the
# answers are baked into the package.
#
# The explicit target matters for the same reason it does in Scripts/bundle.sh —
# this toolchain defaults to a macOS newer than the running OS.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
mkdir -p bin
xcrun swiftc -O -target arm64-apple-macos14.4 -o bin/probe Probe.swift
echo "built bin/probe"
echo "  ./bin/probe               # draw known text, capture it, score the OCR"
echo "  ./bin/probe 20 Chrome     # capture a live window for 20 s"
