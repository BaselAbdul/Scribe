import AVFoundation
import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore

@Suite("SoundClip")
struct SoundClipTests {
    @Test("A few seconds come out at the right place, at 16 kHz, and nothing beyond the end")
    func cuts() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!, buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000 * 4)!
        buffer.frameLength = buffer.frameCapacity
        // Silent for two seconds, then loud.
        for channel in 0..<2 { for frame in 0..<Int(buffer.frameLength) { buffer.floatChannelData![channel][frame] = frame < 96_000 ? 0 : 0.5 * sin(Float(frame) * 0.05) } }
        do { let file = try AVAudioFile(forWriting: url, settings: format.settings); try file.write(from: buffer) }
        let quiet = SoundClip.wave(from: url, 0...1.5), noisy = SoundClip.wave(from: url, 2.2...3.2)
        #expect(quiet.map { ($0.count - 44) / 2 }.map { abs($0 - 24_000) < 400 } == true && noisy.map { ($0.count - 44) / 2 }.map { abs($0 - 16_000) < 400 } == true)
        #expect(quiet?.starts(with: Data("RIFF".utf8)) == true)
        let samples = { (data: Data?) -> [Int16] in (data ?? Data()).dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) } }
        #expect(samples(quiet).allSatisfy { abs(Int($0)) < 100 } && samples(noisy).count { abs(Int($0)) > 3_000 } > 8_000)
        #expect(SoundClip.wave(from: url, 10...12) == nil && SoundClip.wave(from: url.appendingPathExtension("no"), 0...1) == nil)
    }
}
