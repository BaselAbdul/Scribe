import AVFoundation
import Foundation
import ScribeCore

/// A few seconds out of a recording, for a model to listen to.
public enum SoundClip {
    /// - Returns: a WAVE file at 16 kHz, or `nil` when there is nothing to hear.
    public static func wave(from url: URL, _ range: ClosedRange<TimeInterval>) -> Data? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat, rate = format.sampleRate
        let from = AVAudioFramePosition(max(0, range.lowerBound) * rate), count = AVAudioFrameCount(max(0, min(Double(file.length - from), (range.upperBound - range.lowerBound) * rate)))
        guard from < file.length, count > AVAudioFrameCount(rate * 0.2), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false), let converter = AVAudioConverter(from: format, to: target) else { return nil }
        file.framePosition = from
        // The last read of a file that was joined together throws, with everything before it
        // there.
        try? file.read(into: buffer, frameCount: count)
        guard buffer.frameLength > 0, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / rate) + 1_024) else { return nil }
        nonisolated(unsafe) var given = false
        var problem: NSError?
        converter.convert(to: out, error: &problem) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard problem == nil, out.frameLength > 1_600, let data = out.floatChannelData?[0] else { return nil }
        return WaveFile.data(Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength))), rate: 16_000)
    }
}
