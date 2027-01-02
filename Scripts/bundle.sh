#!/bin/bash
# bundle.sh — build Scribe, assemble a real .app, sign it, launch it.
#
# Three non-obvious requirements are encoded here:
#
# 1. An explicit deployment target. This toolchain's swiftc defaults to
#    arm64-apple-macosx28.0, which is NEWER than the running OS, and
#    LaunchServices then refuses the bundle with -10825 (incompatible
#    application version). LSMinimumSystemVersion in Info.plist does not help;
#    the check is against the Mach-O LC_BUILD_VERSION minos.
#
# 2. Hardened runtime is deliberately NOT enabled. With the runtime on and an
#    incomplete entitlements file, macOS denies TCC-protected audio APIs at the
#    kernel level: no prompt, and no entry in System Settings to fix it.
#
# 3. The app is launched with `open`, never by executing the binary. Running
#    Contents/MacOS/Scribe from a shell makes the *terminal* the responsible
#    process for TCC, so the microphone grant attaches to the wrong app.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

IDENTITY="${IDENTITY:-Scribe Local Signing}"
BUNDLE_ID="com.scribe.app"
DEPLOY_TARGET="${DEPLOY_TARGET:-arm64-apple-macos14.4}"
PRODUCT="${PRODUCT:-Scribe}"
APP="${APP:-$REPO_ROOT/Scribe.app}"
CONFIG="${CONFIG:-release}"
LAUNCH="${LAUNCH:-1}"

# Deliberately no -v. That flag filters to certificates with a valid trust
# chain, which a self-signed development certificate never has, so -v reports
# zero identities and this check would reject a perfectly usable one. Trust is
# not required to sign, and TCC keys off the certificate leaf hash regardless.
MATCHES=$(security find-identity -p codesigning | grep -F "\"$IDENTITY\"" || true)
COUNT=$(printf '%s' "$MATCHES" | grep -c . || true)
if [ "$COUNT" -eq 0 ]; then
    echo "error: signing identity '$IDENTITY' not found."
    echo "Run Scripts/make-cert.sh first (it is free and takes a second)."
    exit 1
fi
if [ "$COUNT" -gt 1 ]; then
    # Two certificates with the same name means two different leaf hashes,
    # and codesign would silently pick one. Since the leaf hash is what the
    # TCC grant is pinned to, picking the wrong one revokes the grant.
    echo "error: '$IDENTITY' is ambiguous — $COUNT certificates share that name:"
    printf '%s\n' "$MATCHES"
    echo "Delete the stale ones, or run FORCE=1 Scripts/make-cert.sh to reset."
    exit 1
fi
echo "==> Signing identity: $(printf '%s' "$MATCHES" | awk '{print $2}')"

# Otherwise every binary carries the name of the folder, and so of the person, that built it.
NO_PATHS=(-Xswiftc -file-prefix-map -Xswiftc "$REPO_ROOT=.")
echo "==> Building ($CONFIG, target $DEPLOY_TARGET)"
swift build -c "$CONFIG" --product "$PRODUCT" \
    -Xswiftc -target -Xswiftc "$DEPLOY_TARGET" "${NO_PATHS[@]}"
swift build -c "$CONFIG" --product scribe-connector "${NO_PATHS[@]}"
BIN="$(swift build -c "$CONFIG" --product "$PRODUCT" --show-bin-path)/$PRODUCT"
[ -x "$BIN" ] || { echo "error: binary not found at $BIN"; exit 1; }

# Taking an app's files away while it runs can end it in the middle of a recording.
if pgrep -f "$APP/Contents/MacOS/Scribe" >/dev/null 2>&1; then
    echo "error: that copy of Scribe is open. Quit it first, or build somewhere else:"
    echo "  APP=\"$REPO_ROOT/build/Scribe.app\" LAUNCH=0 Scripts/bundle.sh"
    exit 1
fi

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Scribe"
cp "$REPO_ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# whisper.cpp ships as a dynamic framework, and SwiftPM only stages it next to
# the build-directory binary. Without this copy the bundle launches and then
# dies on the first dlopen with "Library not loaded: @rpath/whisper.framework".
# The matching -rpath @executable_path/../Frameworks is set in Package.swift.
WHISPER_FRAMEWORK="$(dirname "$BIN")/whisper.framework"
if [ -d "$WHISPER_FRAMEWORK" ]; then
    cp -R "$WHISPER_FRAMEWORK" "$APP/Contents/Frameworks/"
    echo "    embedded whisper.framework ($(du -sh "$APP/Contents/Frameworks/whisper.framework" | cut -f1))"
else
    echo "error: whisper.framework not found at $WHISPER_FRAMEWORK"
    echo "The SwiftPM binary target should have staged it; try 'swift package resolve'."
    exit 1
fi

# What Scribe can do for Siri and Shortcuts. Xcode writes this description for its own
# projects. Here the one file with the actions is compiled by itself, and Apple's tool reads
# what the compiler found in it. Without it Scribe works, and those two do not know it.
INTENTS="$(mktemp -d)"
XCODE="$(xcode-select -p)"
echo '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider"]' > "$INTENTS/protocols.json"
echo "$REPO_ROOT/Sources/ScribeApp/MacIntents.swift" > "$INTENTS/sources.txt"
echo "$INTENTS/MacIntents.swiftconstvalues" > "$INTENTS/values.txt"
if (cd "$INTENTS" && swiftc -parse-as-library -swift-version 6 -target "$DEPLOY_TARGET" -module-name ScribeApp -emit-object "$REPO_ROOT/Sources/ScribeApp/MacIntents.swift" -o MacIntents.o \
        -Xfrontend -const-gather-protocols-file -Xfrontend protocols.json -emit-const-values -emit-const-values-path MacIntents.swiftconstvalues \
    && xcrun appintentsmetadataprocessor --output "$APP/Contents/Resources" --toolchain-dir "$XCODE/Toolchains/XcodeDefault.xctoolchain" --module-name ScribeApp \
        --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" --xcode-version "$(xcodebuild -version | awk '/Build/ {print $3}')" --platform-family macOS --deployment-target 14.4 \
        --target-triple "$DEPLOY_TARGET" --source-file-list sources.txt --swift-const-vals-list values.txt --force --no-app-shortcuts-localization) > "$INTENTS/log" 2>&1 \
    && [ -f "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata" ]; then
    echo "    embedded the actions for Siri and Shortcuts"
else
    echo "    warning: Siri and Shortcuts will not know Scribe"; tail -3 "$INTENTS/log"
fi
rm -rf "$INTENTS"

# The deep transcript helper: a separate program in a package of its own, because
# its libraries need a newer macOS than Scribe does. Scribe works without it and
# says so, which is why a helper that does not build is a warning here.
HELPER="$APP/Contents/Helpers/scribe-deep"
if [ "${HELPER_BUILD:-1}" = "1" ] && swift build --package-path "$REPO_ROOT/Deep" -c release --product scribe-deep "${NO_PATHS[@]}"; then
    mkdir -p "$APP/Contents/Helpers"
    cp "$(swift build --package-path "$REPO_ROOT/Deep" -c release --show-bin-path)/scribe-deep" "$HELPER"
    echo "    embedded scribe-deep ($(du -sh "$HELPER" | cut -f1))"
else
    echo "    warning: no deep transcript helper; Improve Transcript will be unavailable"
fi

# What Claude and ChatGPT start to read the meetings the user has shared. Small, and
# with no libraries of its own.
CONNECTOR="$APP/Contents/Helpers/scribe-connector"
mkdir -p "$APP/Contents/Helpers"
cp "$(dirname "$BIN")/scribe-connector" "$CONNECTOR"
echo "    embedded scribe-connector ($(du -sh "$CONNECTOR" | cut -f1))"

# The Urdu-vs-Hindi register lexicon. Loaded by explicit path search rather
# than Bundle.module, because SwiftPM's generated resource accessor calls
# fatalError when the bundle is missing and a missing word list should degrade
# the classifier, not kill the app.
cp "$REPO_ROOT/Resources/register-lexicon.json" "$APP/Contents/Resources/" 2>/dev/null \
    || echo "    warning: register-lexicon.json missing; the built-in fallback list will be used"

# Who made it, and the licences that have to travel with every copy.
cp "$REPO_ROOT/Resources/Credits.html" "$REPO_ROOT/LICENSE" "$REPO_ROOT/THIRD_PARTY_NOTICES.md" "$REPO_ROOT/PRIVACY.md" "$APP/Contents/Resources/"

# The app icon, referenced by CFBundleIconFile in Info.plist. Missing it is not
# a crash, it is a generic-document icon that looks like a broken build, so fail
# rather than let that slip out. Regenerate with Scripts/make-icon.sh.
if [ -f "$REPO_ROOT/Resources/Scribe.icns" ]; then
    cp "$REPO_ROOT/Resources/Scribe.icns" "$APP/Contents/Resources/"
    # The same icon with a look for the dark, which macOS 26 and later use instead.
    cp "$REPO_ROOT/Resources/Assets.car" "$APP/Contents/Resources/"
else
    echo "error: Resources/Scribe.icns not found. Run Scripts/make-icon.sh."
    exit 1
fi

# Drop the rpaths that only make sense for `swift build` output.
#
# SwiftPM links the executable with `@loader_path` and with an absolute path into
# the Xcode toolchain, because in the build directory whisper.framework sits next
# to the binary. Inside the bundle it sits in Contents/Frameworks, which the third
# rpath from Package.swift already covers, so both of the others resolve to
# nothing. dyld tries them first and fails, and XProtect logs the same failure
# when it scans the bundle:
#
#   XprotectService: File .../Scribe.app/Contents/MacOS/Scribe failed on rPathCmd
#   /Applications/Xcode.app/.../swift-6.2/macosx/whisper.framework/Versions/Current/whisper
#   (rpath resolved to: (path not found))
#
# Worth removing so the bundle says what it means, and no more than that. This was
# briefly suspected of causing the 40-to-180 s first launches seen while working on
# this tree, and it is not the cause: with the rpaths removed and a genuinely
# changed binary, launches were measured at 1 s, 42 s and over 180 s. The variance
# tracks machine load and free disk — the slow ones all landed while a `swift
# build` was finishing and `cache_delete` was purging with under 6 GB free — not
# anything in the bundle. The control channel's marker file was also blamed and is
# also innocent: with the marker present and the bundle already assessed, launch
# is 0.3 s. Gatekeeper does rescan on every re-sign, because the app is signed by
# an untrusted chain, and that scan itself measures ~300 ms.
#
# Enumerated from the binary rather than hardcoded, because the toolchain path
# carries a Swift version in it and would silently stop matching on an upgrade.
# Before signing, necessarily: editing load commands invalidates the signature.
KEEP_RPATHS="/usr/lib/swift @executable_path/../Frameworks"
BUNDLE_BIN="$APP/Contents/MacOS/Scribe"
list_rpaths() {
    otool -l "$1" | awk '/LC_RPATH/{f=1} f&&/^ *path /{print $2; f=0}'
}
for rpath in $(list_rpaths "$BUNDLE_BIN"); do
    case " $KEEP_RPATHS " in
        *" $rpath "*) continue ;;
    esac
    install_name_tool -delete_rpath "$rpath" "$BUNDLE_BIN" 2>/dev/null \
        || echo "    warning: could not remove rpath $rpath"
done
if [ -f "$HELPER" ]; then
    for rpath in $(list_rpaths "$HELPER"); do
        case " $KEEP_RPATHS " in *" $rpath "*) continue ;; esac
        install_name_tool -delete_rpath "$rpath" "$HELPER" 2>/dev/null || true
    done
fi
REMAINING_RPATHS="$(list_rpaths "$BUNDLE_BIN" | tr '\n' ' ')"
echo "    rpaths: $REMAINING_RPATHS"
case "$REMAINING_RPATHS" in
    *"@executable_path/../Frameworks"*) : ;;
    *) echo "error: the bundle rpath is gone; whisper.framework would not load"; exit 1 ;;
esac

# Fail loudly rather than shipping a bundle LaunchServices will reject.
MINOS="$(vtool -show-build-version "$APP/Contents/MacOS/Scribe" 2>/dev/null \
         | awk '/minos/ {print $2}')"
echo "    Mach-O minos: ${MINOS:-unknown}"
# Built with an older SDK stamp, macOS draws the app the old way, with no glass. The recorder
# without a window has nothing to draw.
SDK_STAMP="$(vtool -show-build-version "$APP/Contents/MacOS/Scribe" 2>/dev/null | awk '/ sdk/ {print $2}')"
case "$PRODUCT:${SDK_STAMP:-}" in Scribe:26.*|Scribe:27.*) : ;; ScribeVerify:*) : ;; *) echo "error: the SDK stamp is '$SDK_STAMP'; the app would be drawn without glass"; exit 1 ;; esac
case "${MINOS:-}" in
    14.*|15.*|16.*|26.*) : ;;
    *) echo "    WARNING: minos $MINOS may be newer than this OS; `open` can fail with -10825" ;;
esac

echo "==> Signing with '$IDENTITY' (no hardened runtime, no sandbox)"
# Locked again after every restart, and then macOS would ask for a password nobody knows.
for password in "$HOME/Library/Application Support/Scribe Signing"/*.password; do
    [ -f "$password" ] || continue
    security unlock-keychain -p "$(cat "$password")" "$(basename "$password" .password)" 2>/dev/null || true
done
# Nested code has to be signed before its container: codesign refuses to seal
# an app whose embedded framework is unsigned or signed by a different
# identity, and the framework arrives from an upstream GitHub release with a
# signature that is not ours.
codesign --force --sign "$IDENTITY" --timestamp=none \
    "$APP/Contents/Frameworks/whisper.framework"

# --identifier is pinned so the designated requirement stays byte-identical
# across rebuilds even if the executable name changes. That stability is the
# entire reason for using a certificate instead of ad-hoc signing.
if [ -f "$HELPER" ]; then
    codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID.deep" --timestamp=none "$HELPER"
fi

codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID.connector" --timestamp=none "$CONNECTOR"

codesign --force \
    --sign "$IDENTITY" \
    --identifier "$BUNDLE_ID" \
    --entitlements "$REPO_ROOT/Resources/Scribe.entitlements" \
    --timestamp=none \
    "$APP"

echo "==> Designated requirement (this is what TCC pins the grant to)"
codesign -d -r- "$APP" 2>&1 | grep "designated" || true
echo "==> cdhash (changes every rebuild; the requirement above must not)"
codesign -dvvv "$APP" 2>&1 | grep -E "CandidateCDHash sha256" || true

codesign --verify --verbose=2 "$APP" 2>&1 | tail -2

if [ "$LAUNCH" = "1" ]; then
    echo "==> Launching via LaunchServices"
    open "$APP"
else
    echo "==> Built but not launched (LAUNCH=0). Use: open $APP"
fi
