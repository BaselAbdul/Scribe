// swift-tools-version: 6.0
import PackageDescription

// The macOS .app bundle is deliberately assembled by Scripts/bundle.sh rather
// than by Xcode, so that Info.plist, entitlements and the signing identity are
// all under explicit control. Xcode's automatic signing would fight the
// self-signed identity.
//
// The iOS app is the exception, and not by choice: this toolchain's
// PackageDescription has no `.iOSApplication` product type, so SwiftPM cannot
// emit an iOS .app at all. iOS/Scribe-iOS.xcodeproj therefore owns the
// ScribeMobile target and consumes this package as a local dependency through
// the library products below. Those products exist for that consumer; the
// macOS build reaches the same targets through the executables.
//
// platforms matters for more than API availability: it sets the Mach-O
// LC_BUILD_VERSION minos. If minos ends up newer than the running OS (swiftc
// here defaults to macosx28.0) LaunchServices refuses to launch the bundle
// with -10825, and on iOS devicectl refuses to install. iOS is pinned to 26.0
// rather than the SDK's 26.5 for exactly that reason — 26.5 would exclude a
// phone that has not taken the point release.
//
// The Speech framework's SpeechAnalyzer only exists on macOS 26 / iOS 26, so
// the Apple engine sits behind `if #available(macOS 26, iOS 26, *)` rather
// than raising the package-wide floor.
let package = Package(
    name: "Scribe",
    platforms: [.macOS("14.4"), .iOS("26.0")],
    products: [
        .executable(name: "Scribe", targets: ["ScribeApp"]),
        // Headless build of the same engine, used by Scripts/verify.sh to prove
        // the capture and recording layers work independently of the UI.
        .executable(name: "ScribeVerify", targets: ["ScribeVerify"]),
        .executable(name: "ScribeTxProbe", targets: ["ScribeTxProbe"]),
        .executable(name: "scribe-connector", targets: ["ScribeConnector"]),
        .library(name: "ScribeCore", targets: ["ScribeCore"]),
        .library(name: "ScribeAudio", targets: ["ScribeAudio"]),
        .library(name: "ScribeTranscribe", targets: ["ScribeTranscribe"]),
        .library(name: "ScribeUI", targets: ["ScribeUI"]),
        .library(name: "ScribeInsight", targets: ["ScribeInsight"]),
        .library(name: "ScribeLink", targets: ["ScribeLink"]),
    ],
    targets: [
        // whisper.cpp, MIT, as the prebuilt XCFramework from an upstream
        // release. Using the release artifact rather than a source checkout
        // keeps CMake off the build path entirely.
        //
        // The macOS slice is arm64 + x86_64 with Mach-O minos 13.3, so it is
        // compatible with this package's 14.4 floor, and the Metal shaders are
        // embedded in the binary as a __DATA,__ggml_metallib section — no
        // separate .metallib has to be shipped for GPU inference to work.
        //
        // The same artifact already carries ios-arm64 and
        // ios-arm64_x86_64-simulator slices at minos 16.4, so the iOS port
        // needs no second download and no rebuild.
        //
        // **The `b4938` in the URL does not describe what this downloads.**
        // The checksum is the pin; the tag is just where the bytes happen to be
        // hosted, and upstream has replaced that release artifact since the tag
        // was cut. What SwiftPM actually stages here is a much later build:
        // compiled against SDK 26.5, carrying `ggml-backend-meta.cpp` and the
        // Metal backend as rewritten around `ggml_metal_device`, and printing
        // an abort banner that cites llama.cpp PR #17869. None of that existed
        // in the March 2025 b4938 release.
        //
        // This matters beyond bookkeeping. That newer Metal backend is the one
        // that registers a C++ static destructor for its process-global device
        // registry — lazily, when the first device is created — and freeing it
        // out from under a running inference is what `ProcessExit` exists to
        // prevent. Anyone reading the tag and going to look at b4938's sources
        // will not find that code.
        //
        // Scripts/check-whisper-release.sh reports what is actually staged.
        .binaryTarget(
            name: "whisper",
            url: "https://github.com/ggml-org/whisper.cpp/releases/download/b4938/whisper-b4938-xcframework.zip",
            checksum: "dcc6cdc6d6902d11893434ceda70c23a2a64450f65a1b570035c9908988dfedd"
        ),
        .target(name: "ScribeCore"),
        .target(
            name: "ScribeTranscribe",
            dependencies: ["ScribeCore", "whisper"],
            linkerSettings: [
                // SwiftPM stages whisper.framework next to the built binary and
                // links it with an @loader_path rpath, which is right for
                // `swift build` output but wrong once the executable is moved
                // into Contents/MacOS. This second rpath lets the same binary
                // also find the framework at the conventional bundle location
                // that Scripts/bundle.sh copies it to.
                //
                // macOS only. An iOS bundle puts frameworks at
                // @executable_path/Frameworks, and Xcode's Embed Frameworks
                // phase already writes the rpath for that — adding this one
                // would point one level above the .app.
                .unsafeFlags(["-Xlinker", "-rpath",
                              "-Xlinker", "@executable_path/../Frameworks"],
                             .when(platforms: [.macOS]))
            ]
        ),
        .target(name: "ScribeAudio", dependencies: ["ScribeCore", "ScribeTranscribe"]),
        // Presentation code shared by the AppKit and UIKit front ends. Small on
        // purpose: only the parts where getting it wrong on one platform and
        // right on the other would be a correctness bug rather than a style
        // difference — which in practice means script typography.
        .target(name: "ScribeUI", dependencies: ["ScribeCore", "ScribeInsight"]),
        // What a meeting means, as rules: is this quote real, what day is "Friday",
        // are these two things the same. No model and no network, so that
        // everything shown to the user has passed through code that can be tested.
        .target(name: "ScribeInsight", dependencies: ["ScribeCore"]),
        // The model that reads meetings. The only code in Scribe, model downloads
        // apart, that opens a connection, and only to this Mac.
        .target(name: "ScribeMind", dependencies: ["ScribeCore", "ScribeInsight"]),
        // Carries recordings between the user's own Mac and iPhone, over their own
        // network, to nobody else.
        .target(name: "ScribeLink"),
        // Listening on the watch. The watch and the phone build these files as part of
        // themselves; this is how they are tested on a Mac.
        .target(name: "ScribeListen", path: "iOS/ScribeWatchLink"),
        // What Claude and ChatGPT start to read the meetings the user has shared. A
        // program of its own that opens no connection and sees only the shelf.
        .executableTarget(name: "ScribeConnector", dependencies: ["ScribeCore", "ScribeInsight"]),
        .testTarget(name: "ScribeConnectorTests", dependencies: ["ScribeConnector", "ScribeCore", "ScribeInsight"]),
        .testTarget(name: "ScribeLinkTests", dependencies: ["ScribeLink"]),
        .testTarget(name: "ScribeListenTests", dependencies: ["ScribeListen"]),
        .executableTarget(name: "ScribeApp",
                          dependencies: ["ScribeCore", "ScribeAudio", "ScribeTranscribe",
                                         "ScribeUI", "ScribeInsight", "ScribeMind", "ScribeLink"],
                          // Which system the app was built *with*, as opposed to the
                          // oldest it runs on. SwiftPM writes the oldest for both, and
                          // macOS then draws the app the way it drew them in 14.4, with
                          // none of the glass.
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos",
                                                         "-Xlinker", "14.4", "-Xlinker", "26.0"])]),
        .executableTarget(name: "ScribeVerify",
                          dependencies: ["ScribeCore", "ScribeAudio", "ScribeTranscribe"]),
        // Headless transcription harness. Runs the real engines and the real
        // router over an audio file, which makes the routing behaviour
        // debuggable without driving the GUI and waiting on playback in real
        // time.
        .executableTarget(name: "ScribeTxProbe",
                          dependencies: ["ScribeCore", "ScribeTranscribe", "ScribeInsight", "ScribeMind"]),
        // Headless screen text harness. Runs the real ScreenTextRecorder against
        // a real window and then pushes what it read through the search index and
        // the ChatGPT hand-off, so the claim that captured text reaches those
        // places is checked rather than asserted. Plays no audio and needs none.
        .executableTarget(name: "ScribeScreenProbe",
                          dependencies: ["ScribeCore", "ScribeAudio"]),
        .testTarget(name: "ScribeInsightTests",
                    dependencies: ["ScribeCore", "ScribeInsight", "ScribeMind", "ScribeUI"]),
        .testTarget(name: "ScribeCoreTests",
                    dependencies: ["ScribeCore", "ScribeAudio",
                                   "ScribeTranscribe", "ScribeUI"]),
    ]
)
