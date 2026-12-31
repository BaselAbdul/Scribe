import AVFoundation
import Foundation
import Testing
@testable import ScribeCore
@testable import ScribeTranscribe

/// Does whisper.cpp actually run here?
///
/// Everything else about the transcription stack is Swift and is covered by
/// tests that need no assets. This is the part that is not: a C++ library
/// linked from an XCFramework, choosing a Metal or CPU backend at context
/// creation, over a multi-hundred-megabyte model. The XCFramework advertises
/// `ios-arm64_x86_64-simulator`, and the only way to find out whether that
/// slice works is to load a model through it and infer.
///
/// Skipped unless pointed at real assets, because they are gigabytes and do
/// not belong in the repository:
///
///     SCRIBE_WHISPER_MODEL=~/Library/Application Support/Scribe/Models/ggml-large-v3-turbo-q5_0.bin \
///     SCRIBE_FIXTURE_DIR=Spikes/S1-S2-Speech/audio \
///     swift test --filter WhisperOnDeviceTests
///
/// A skipped test is honest here in a way a mocked one would not be: the whole
/// question is whether the real library runs on this platform, and a stub that
/// passed everywhere would answer nothing.
/// Separate from the suite because a `.enabled(if:)` condition that names the
/// type it is attached to is a circular reference the macro cannot resolve.
enum WhisperAssets {

    /// A staging directory both platforms can read.
    ///
    /// The environment variables below work under `swift test` but not under
    /// `xcodebuild test`: a SwiftPM test bundle is run by `xctest` inside the
    /// simulator, which inherits neither the invoking shell's environment nor
    /// `TEST_RUNNER_`-prefixed build settings — those reach a `TEST_HOST`
    /// runner, which this is not. Passing them through would mean a test plan
    /// or scheme-level `<EnvironmentVariables>`, and both would have to hold
    /// an absolute path to somebody's home directory in a committed file.
    ///
    /// A fixed path under /tmp avoids that. The simulator shares the host
    /// filesystem, so one symlink is visible to both:
    ///
    ///     mkdir -p /tmp/scribe-assets
    ///     ln -s ~/Library/Application\ Support/Scribe/Models/ggml-large-v3-turbo-q5_0.bin \
    ///           /tmp/scribe-assets/model.bin
    ///     ln -s "$PWD/Spikes/S1-S2-Speech/audio" /tmp/scribe-assets/audio
    private static let staging = URL(fileURLWithPath: "/tmp/scribe-assets")

    static var modelURL: URL? {
        path(from: "SCRIBE_WHISPER_MODEL") ?? exists(staging.appendingPathComponent("model.bin"))
    }

    static var fixtureDirectory: URL? {
        path(from: "SCRIBE_FIXTURE_DIR") ?? exists(staging.appendingPathComponent("audio"))
    }

    static var available: Bool { modelURL != nil && fixtureDirectory != nil }

    private static func path(from variable: String) -> URL? {
        ProcessInfo.processInfo.environment[variable]
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            .flatMap(exists)
    }

    private static func exists(_ url: URL) -> URL? {
        FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// `.serialized` because each test holds a whole model in memory — 574 MB for
/// the turbo weights — and the default parallel run stands three of them up at
/// once.
@Suite(.enabled(if: WhisperAssets.available), .serialized)
struct WhisperOnDeviceTests {

    private func fixture(_ name: String) throws -> URL {
        let url = try #require(WhisperAssets.fixtureDirectory).appendingPathComponent(name)
        try #require(FileManager.default.fileExists(atPath: url.path),
                     "missing fixture \(name)")
        return url
    }

    /// Prepares an engine, runs `body`, and tears the context down before
    /// returning.
    ///
    /// Teardown cannot go in a `defer`, which may not await, and deferring a
    /// detached `Task` instead leaves the context being freed after the test
    /// has returned — with three tests doing it, the process aborted on exit
    /// while every test reported passing.
    private func withWhisper<T>(_ languages: [Locale],
                                _ body: (WhisperEngine) async throws -> T) async throws -> T {
        let whisper = WhisperEngine(model: .largeV3TurboQ5,
                                    modelURL: try #require(WhisperAssets.modelURL),
                                    source: .microphone)
        try await whisper.prepare(languages: languages)
        do {
            let result = try await body(whisper)
            await whisper.teardown()
            return result
        } catch {
            await whisper.teardown()
            throw error
        }
    }

    /// The WAV-to-samples step on its own, since it is `AVAudioFile` plus
    /// `AVAudioConverter` and a failure here would look like a transcription
    /// failure.
    @Test func wavFixturesConvertToSixteenKilohertzMono() throws {
        for name in ["seg1-en.wav", "seg2-ur-arabic.wav", "seg4-hi.wav"] {
            let samples = try AudioBufferBridge.loadMonoSamples(from: fixture(name))
            #expect(!samples.isEmpty, "\(name) produced no samples")
            // Non-silent, so a later empty transcript means the model and not
            // the decode.
            let peak = samples.map(abs).max() ?? 0
            #expect(peak > 0.01, "\(name) decoded to near-silence, peak \(peak)")
            print("\(name): \(samples.count) samples "
                  + "(\(Double(samples.count) / 16_000) s at 16 kHz), peak \(peak)")
        }
    }

    /// A context is created and an inference completes. This is the claim the
    /// whole file exists for.
    @Test func whisperLoadsAModelAndTranscribesEnglishOnThisPlatform() async throws {
        let samples = try AudioBufferBridge.loadMonoSamples(from: fixture("seg1-en.wav"))
        let (segments, elapsed) = try await withWhisper([Locale(identifier: "en_US")]) { whisper in
            (try await whisper.transcribeWholeAudio(samples: samples, language: .english),
             await whisper.lastInferenceSeconds)
        }

        let text = segments.map(\.text).joined(separator: " ")
        print("english: \"\(text)\" in \(elapsed)s")
        #expect(!segments.isEmpty, "whisper produced no segments")
        #expect(text.count > 5)
        #expect(elapsed > 0)
        // The fixture is English, so it must come back in Latin script. This
        // catches a model that loaded but produced garbage, which is what a
        // half-working backend looks like.
        #expect(TextScript.classify(text) == .latin, "English came back as \(text)")
    }

    /// Urdu, which is the case the app exists for and the one where a wrong
    /// answer is least obvious to a non-reader.
    @Test func whisperTranscribesUrduIntoArabicScript() async throws {
        let samples = try AudioBufferBridge.loadMonoSamples(from: fixture("seg2-ur-arabic.wav"))
        let segments = try await withWhisper([Locale(identifier: "ur_PK")]) { whisper in
            try await whisper.transcribeWholeAudio(samples: samples, language: .urdu)
        }

        let text = segments.map(\.text).joined(separator: " ")
        print("urdu: \"\(text)\"")
        #expect(!segments.isEmpty)
        // Asking for Urdu and getting Devanagari back would mean the language
        // code never reached the model.
        #expect(TextScript.classify(text) == .arabic, "Urdu came back as \(text)")
        #expect(segments.allSatisfy { $0.localeIdentifier?.hasPrefix("ur") == true })
    }

    /// Hindi through the same engine, which is the pair that has to stay
    /// distinguishable.
    @Test func whisperTranscribesHindiIntoDevanagari() async throws {
        let samples = try AudioBufferBridge.loadMonoSamples(from: fixture("seg4-hi.wav"))
        let segments = try await withWhisper([Locale(identifier: "hi_IN")]) { whisper in
            try await whisper.transcribeWholeAudio(samples: samples, language: .hindi)
        }

        let text = segments.map(\.text).joined(separator: " ")
        print("hindi: \"\(text)\"")
        #expect(!segments.isEmpty)
        #expect(TextScript.classify(text) == .devanagari, "Hindi came back as \(text)")
    }
}
