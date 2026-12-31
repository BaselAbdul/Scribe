// swift-tools-version: 6.2
import PackageDescription

// The deep transcript helper, kept in a package of its own.
//
// Its libraries need macOS 26 while Scribe itself still runs on 14.4, and SwiftPM
// has one deployment floor per package. Being a separate program is wanted anyway:
// a crash inside a speech model must not be a crash inside a recorder.
//
// Versions are exact. These libraries decide what a transcript says, so changing
// one is a decision to be measured, not something a rebuild should do quietly.
let package = Package(
    name: "ScribeDeep",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(name: "Scribe", path: ".."),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["Diarizer"]),
        .package(url: "https://github.com/harikanthl/IndicSpeech.git", exact: "1.0.1"),
    ],
    targets: [
        .executableTarget(
            name: "scribe-deep",
            dependencies: [
                .product(name: "ScribeCore", package: "Scribe"),
                .product(name: "ScribeTranscribe", package: "Scribe"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "IndicSpeech", package: "IndicSpeech"),
            ]),
    ]
)
