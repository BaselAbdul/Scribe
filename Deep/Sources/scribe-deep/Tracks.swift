import AVFoundation
import Foundation
import ScribeCore

/// A failure worth telling the user about, in words they can use.
struct DeepFailure: Error { var message: String }

/// A recording's tracks at 16 kHz, all on the recording's own clock.
struct Tracks {
    static let rate = 16_000.0

    var microphone: [Float]?
    var call: [Float]?
    /// Read only when the separate tracks cannot be used.
    var mixed: [Float]?
    var duration: TimeInterval

    static func load(_ session: Session, from folder: URL) throws -> Tracks {
        var tracks = Tracks(duration: session.duration)
        func read(_ source: AudioSource) throws -> [Float]? {
            guard let track = session.tracks.first(where: { $0.source == source }) else { return nil }
            let gaps = source == .microphone ? session.microphoneGaps ?? [] : []
            let present = session.duration - TrackTimeline.mutedSeconds(gaps, duration: session.duration)
            // Nothing can be told from a few seconds, and there is nothing to gain.
            guard track.duration >= 1 else { return nil }
            var rate = track.sampleRate
            if present > 30 {
                guard let real = TrackTimeline.trueRate(trackSeconds: track.duration, recordingSeconds: present,
                                                        labelled: track.sampleRate) else { return nil }
                rate = real
            }
            let samples = try decode(folder.appendingPathComponent(track.fileName), at: rate)
            return TrackTimeline.rebuilt(samples, sampleRate: Self.rate, gaps: gaps, duration: session.duration)
        }
        tracks.microphone = try read(.microphone)
        tracks.call = try read(.systemAudio)
        let hasBoth = session.tracks.contains { $0.source == .systemAudio } == (tracks.call != nil)
        if tracks.call == nil && tracks.microphone == nil || !hasBoth {
            // The far side cannot be put on the clock, so its own track is no use.
            // The mix has everybody in it, if nothing else.
            tracks.mixed = try read(.mixed)
            if tracks.mixed != nil { tracks.microphone = nil; tracks.call = nil }
        }
        guard tracks.microphone != nil || tracks.call != nil || tracks.mixed != nil else {
            throw DeepFailure(message: "The audio for this recording could not be read, so its transcript was left as it is.")
        }
        return tracks
    }

    /// Decodes a file to 16 kHz mono, taking its samples to be at `rate` whatever
    /// the file says.
    private static func decode(_ url: URL, at rate: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return [] }
        let converter = rate == Self.rate ? nil : AVAudioConverter(from: source, to: target)
        converter?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        let channels = Int(format.channelCount)
        var out: [Float] = []
        out.reserveCapacity(Int(Double(file.length) * Self.rate / rate) + 65_536)

        while file.framePosition < file.length {
            input.frameLength = 0
            // The last read of every file Scribe joins together throws. What came
            // before it is complete, so this is the end rather than an error.
            guard (try? file.read(into: input)) != nil, input.frameLength > 0, let data = input.floatChannelData,
                  let mono = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: input.frameLength),
                  let sum = mono.floatChannelData?[0] else { break }
            let count = Int(input.frameLength)
            mono.frameLength = input.frameLength
            for frame in 0..<count { sum[frame] = data[0][frame] }
            for channel in 1..<max(1, channels) { for frame in 0..<count { sum[frame] += data[channel][frame] } }
            if channels > 1 { for frame in 0..<count { sum[frame] /= Float(channels) } }

            guard let converter else {
                out.append(contentsOf: UnsafeBufferPointer(start: sum, count: count))
                continue
            }
            guard let output = AVAudioPCMBuffer(pcmFormat: target,
                                                frameCapacity: AVAudioFrameCount(Double(count) * Self.rate / rate) + 1_024)
            else { break }
            nonisolated(unsafe) var pending: AVAudioPCMBuffer? = mono
            converter.convert(to: output, error: nil) { _, status in
                guard let buffer = pending else { status.pointee = .noDataNow; return nil }
                pending = nil
                status.pointee = .haveData
                return buffer
            }
            out.append(contentsOf: UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
        }
        return out
    }

    static func slice(_ samples: [Float], _ range: ClosedRange<TimeInterval>) -> [Float] {
        let from = max(0, Int(range.lowerBound * rate)), to = min(samples.count, Int(range.upperBound * rate))
        return from < to ? Array(samples[from..<to]) : []
    }

    /// Decibels every 20 ms.
    static let hop = 0.02
    static func loudness(_ samples: [Float]) -> [Float] {
        let size = Int(rate * hop)
        return samples.withUnsafeBufferPointer { buffer in
            (0..<buffer.count / size).map { index in
                var energy: Float = 0
                for offset in index * size..<(index + 1) * size { energy += buffer[offset] * buffer[offset] }
                return 10 * log10(max(energy / Float(size), 1e-12))
            }
        }
    }
}
