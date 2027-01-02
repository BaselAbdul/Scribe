import AVFoundation
import Foundation

/// The word between two pieces of speech. See `WindowPacker`.
///
/// Spoken by this Mac when it is needed, in a voice that fits the speech around it: an
/// English "pineapple" among Hindi sentences is often left out as if nobody had said it.
struct SpokenMarker {
    var english: [Float]?
    var hindi: [Float]?

    static func make() -> SpokenMarker {
        SpokenMarker(english: speak("pineapple", voice: "Rishi"), hindi: speak("पाइनएप्पल", voice: "Lekha"))
    }

    private static func speak(_ word: String, voice: String) -> [Float]? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-marker-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", voice, "-r", "190", "--file-format=WAVE", "--data-format=LEI16@16000", "-o", file.path, word]
        say.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        say.terminationHandler = { _ in ended.signal() }
        guard (try? say.run()) != nil else { return nil }
        guard ended.wait(timeout: .now() + 10) == .success, say.terminationStatus == 0 else { say.terminate(); return nil }
        guard let audio = try? AVAudioFile(forReading: file), let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)),
              (try? audio.read(into: buffer)) != nil, let data = buffer.floatChannelData?[0] else { return nil }
        let sound = Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        guard let first = sound.firstIndex(where: { abs($0) > 0.006 }), let last = sound.lastIndex(where: { abs($0) > 0.006 }), last > first + 1_600 else { return nil }
        let quiet = [Float](repeating: 0, count: Int(0.22 * 16_000))
        return quiet + sound[first...last] + quiet
    }
}
