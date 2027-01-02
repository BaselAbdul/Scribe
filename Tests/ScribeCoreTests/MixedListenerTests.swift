import AVFoundation
import Foundation
import Testing
@testable import ScribeCore
@testable import ScribeTranscribe

/// The new ear. What can be tested without its 1.66 GB is tested always. The rest takes two
/// minutes and a Mac that has the model and the lab recordings:
///
///     SCRIBE_TEST_MODELS=1 swift test --filter MixedListenerTests
@Suite("MixedListener")
struct MixedListenerTests {

    // MARK: Without the model

    static func said(_ first: [Int32], _ phrase: [Int32], times: Int) -> [Int32] { (0..<times).reduce(into: first) { all, _ in all += phrase } }

    @Test("A phrase said over and over is cut after the first time")
    func loops() {
        #expect(MixedListener.loopStart(Self.said([1, 2, 3], [7, 8, 9, 10], times: 6)) == 7)
        #expect(MixedListener.loopStart(Self.said([], [5], times: 20)) == 1)
        #expect(MixedListener.loopStart(Self.said([1, 2], Array(20..<40), times: 4)) == 22)
    }

    @Test("People repeat themselves too")
    func notLoops() {
        for tokens: [Int32] in [[7, 8, 7, 8, 7, 8, 7, 8], Array(1...60), [1, 2, 3, 4, 1, 2, 3, 4, 5, 6, 1, 2, 3, 4], []] { #expect(MixedListener.loopStart(tokens) == nil) }
    }

    @Test("Letters that were cut in two are put together before they are read")
    func words() {
        let parts: [([UInt8], Double)] = [(Array(" हम".utf8).dropLast(1).map { $0 }, 0.9), (Array(" हम".utf8).suffix(1).map { $0 }, 0.4), (Array(" client".utf8), 0.8), (Array("s".utf8), 0.5), (Array(",".utf8), 0.9)]
        let words = MixedListener.words(from: parts)
        #expect(words.map(\.text) == ["हम", "clients,"])
        #expect(abs(words[0].probability - 0.6) < 0.001)
    }

    // MARK: With it

    static let model = WhisperModelStore.standardDirectory.appendingPathComponent("ggml-tara-q8_0.bin")
    static let lab = WhisperModelStore.standardDirectory.deletingLastPathComponent().appendingPathComponent("Evaluation/lab")
    static var isHere: Bool { ProcessInfo.processInfo.environment["SCRIBE_TEST_MODELS"] != nil && FileManager.default.fileExists(atPath: model.path) && FileManager.default.fileExists(atPath: lab.appendingPathComponent("gold.json").path) }

    struct Clip: Decodable { struct Turn: Decodable { var start, end: Double; var text, speaker: String }; var clip: String; var sessionID: String; var stratum: String; var turns: [Turn] }

    static func sound(_ clip: Clip, _ source: String = "mixed") throws -> [Float] {
        let file = try AVAudioFile(forReading: lab.appendingPathComponent("library/\(clip.sessionID)/\(source).m4a"))
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let all = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        // 48 to 16 kHz, each sample the mean of three.
        return stride(from: 0, to: all.count - 2, by: 3).map { (all[$0] + all[$0 + 1] + all[$0 + 2]) / 3 }
    }

    @Test("Sentences in two languages are written down as they were said", .enabled(if: isHere), .timeLimit(.minutes(3)))
    func hears() async throws {
        let clips = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: Self.lab.appendingPathComponent("gold.json"))).filter { ["english", "hindustani", "mixed"].contains($0.stratum) }
        let ear = try await MixedListener(modelURL: Self.model)
        var wrong = 0.0, all = 0.0
        for clip in clips {
            let sound = try Self.sound(clip)
            for turn in clip.turns {
                let heard = try await ear.hear(Array(sound[max(0, Int((turn.start - 0.1) * 16_000))..<min(sound.count, Int((turn.end + 0.1) * 16_000))]))
                let score = Scoring.words(reference: turn.text, heard: heard.text)
                wrong += score.errorRate * Double(score.referenceWords)
                all += Double(score.referenceWords)
                #expect(heard.words.allSatisfy { (0...1).contains($0.probability) })
            }
        }
        #expect(wrong / all <= 0.05, "\(Int(1000 * wrong / all)) in a thousand words wrong")
        await ear.close()
    }

    @Test("It stops within a second when a recording starts", .enabled(if: isHere), .timeLimit(.minutes(1)))
    func stops() async throws {
        let clips = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: Self.lab.appendingPathComponent("gold.json")))
        let sound = try Self.sound(clips[4]), ear = try await MixedListener(modelURL: Self.model)
        let work = Task { while true { _ = try await ear.hear(Array(sound[..<(27 * 16_000)])) } }
        try await Task.sleep(for: .seconds(2))
        let asked = ContinuousClock().now
        work.cancel()
        _ = await work.result
        #expect(ContinuousClock().now - asked < .seconds(1))
        await ear.close()
    }
}
