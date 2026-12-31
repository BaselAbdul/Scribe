#!/bin/bash
# check-whisper-release.sh — reports what the whisper binary target actually
# staged, rather than what its URL implies.
#
# Package.swift used to claim a script of this name re-derived the pin from the
# GitHub API. No such script existed, and the claim was worse than absent,
# because the pin it invited you to trust is misleading in a specific way: the
# tag in the URL says `b4938`, a March 2025 release, and the bytes behind that
# checksum are a far later build. Upstream replaced the release artifact.
#
# The difference is not cosmetic. The staged build carries the rewritten Metal
# backend built around `ggml_metal_device`, which registers a C++ static
# destructor for its process-global device registry the first time a device is
# created. `exit(3)` runs that destructor, freeing the Metal device while
# inference may still be on the GPU — the crash `ProcessExit` exists to
# prevent, and code you will not find by reading b4938.
#
# So this prints provenance from the artifact itself: SDK and minimum OS per
# slice, whether the Metal device registry is present, and the checksum the
# manifest is actually pinning. Entirely offline.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

XC=".build/artifacts/scribe/whisper/whisper.xcframework"

say() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
info() { printf '   %s\n' "$1"; }

say "what Package.swift pins"
grep -A3 '\.binaryTarget(' Package.swift | grep -E 'url:|checksum:' | sed 's/^ */   /'

if [ ! -d "$XC" ]; then
    info ""
    info "Nothing staged yet — run 'swift build' first, then re-run this."
    exit 0
fi

say "slices staged"
for slice in "$XC"/*/; do
    [ -d "$slice" ] || continue
    info "$(basename "$slice")"
done

say "build provenance (macOS slice)"
BIN="$XC/macos-arm64_x86_64/whisper.framework/Versions/A/whisper"
if [ ! -f "$BIN" ]; then
    BIN="$(find "$XC" -name whisper -type f -path '*macos*' 2>/dev/null | head -1)"
fi
if [ -f "$BIN" ]; then
    otool -l "$BIN" 2>/dev/null | awk '
        /LC_BUILD_VERSION/ { inblock = 1 }
        inblock && /minos/ { minos = $2 }
        inblock && /sdk/   { print "   minos " minos "  sdk " $2; inblock = 0 }
    ' | sort -u
    info ""
    # The Metal shaders ride inside the binary; nothing separate is shipped.
    if otool -s __DATA __ggml_metallib "$BIN" >/dev/null 2>&1; then
        info "embedded Metal shader library: present"
    fi
    # Read once into a variable. `strings ... | grep -q` looks obvious and is
    # wrong under `set -o pipefail`: grep exits at the first match, strings dies
    # of SIGPIPE, and the pipeline reports 141 — so the test takes the false
    # branch however many matches there were.
    SOURCES="$(strings "$BIN" 2>/dev/null \
               | grep -oE '/ggml/src/[a-z0-9/-]*\.(c|cpp|m)' \
               | sed 's#^/ggml/src/##' | sort -u)"

    # Detected by the source file rather than by a symbol: the destructor and
    # its `GGML_ASSERT([rsets->data count] == 0)` both live in
    # ggml-metal-device.m, and that file is the rewritten backend. The symbols
    # themselves are static and mangled, so a name lookup answers unreliably.
    case "$SOURCES" in
        *ggml-metal/ggml-metal-device.m*)
            info "Metal device registry: present (ggml-metal/ggml-metal-device.m)"
            info "  -> exit(3) runs its static destructor and frees the device."
            info "     Leave the process through ProcessExit, never exit()."
            ;;
        *)
            info "Metal device registry: absent — an older, single-file Metal backend"
            ;;
    esac
    info ""
    info "ggml source files compiled in:"
    printf '%s\n' "$SOURCES" | sed 's/^/     /' | head -20
else
    info "no macOS slice found under $XC"
fi

say "checksum of what is staged"
# Recomputing the zip's checksum needs the zip, which SwiftPM discards after
# extraction. The extracted tree is what can be fingerprinted offline, so that
# is what is reported — stable for a given artifact, and enough to tell whether
# two checkouts staged the same thing.
FINGERPRINT="$(find "$XC" -type f -exec shasum -a 256 {} \; 2>/dev/null \
               | awk '{print $1}' | sort | shasum -a 256 | awk '{print $1}')"
info "extracted-tree fingerprint: $FINGERPRINT"
info ""
info "To re-pin deliberately: download the release zip, run"
info "  swift package compute-checksum whisper-<tag>-xcframework.zip"
info "and put both the URL and that checksum in Package.swift."
