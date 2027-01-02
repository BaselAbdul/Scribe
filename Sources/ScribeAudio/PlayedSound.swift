#if os(macOS) || targetEnvironment(simulator)
import AVFoundation
import os

/// Sound from a file in place of a device, at the pace at which a device would give it.
///
/// For the recording tests that run with nobody there. They need to know exactly what was there to
/// be recorded, many of them run at the same time, and no Mac has as many microphones. Used only
/// when the recorder is started with `--microphone-from` or `--call-from`.
final class PlayedSound: @unchecked Sendable {
    static func launchArgument(_ name: String) -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    static let microphone = launchArgument("--microphone-from").flatMap { PlayedSound(path: $0, frames: 4096) }
    static let call = launchArgument("--call-from").flatMap { PlayedSound(path: $0, frames: 512) }

    /// One clock for both sides. What plays while nobody listens is missed, as in a room.
    private static let began = DispatchTime.now().uptimeNanoseconds

    let format: AVAudioFormat
    private let sound: AVAudioPCMBuffer
    private let frames: Int
    private let queue = DispatchQueue(label: "com.scribe.played-sound", qos: .userInteractive)
    private var timer: (any DispatchSourceTimer)?
    private var position = 0

    private init?(path: String, frames: Int) {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
              let sound = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: sound)) != nil, sound.floatChannelData != nil else { return nil }
        self.sound = sound
        self.frames = frames
        format = file.processingFormat
        _ = Self.began
    }

    private var due: Int { Int(Double(DispatchTime.now().uptimeNanoseconds - Self.began) / 1e9 * format.sampleRate) }

    func start(_ take: @escaping (AVAudioPCMBuffer) -> Void) {
        nonisolated(unsafe) let take = take
        queue.sync {
            position = due
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            let pace = Double(frames) / format.sampleRate
            timer.schedule(deadline: .now() + pace, repeating: pace, leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                while self.position + self.frames <= self.due {
                    guard let piece = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: AVAudioFrameCount(self.frames)) else { return }
                    piece.frameLength = AVAudioFrameCount(self.frames)
                    for channel in 0..<Int(self.format.channelCount) {
                        for i in 0..<self.frames {
                            let at = self.position + i
                            // Silence after the end.
                            piece.floatChannelData![channel][i] = at < Int(self.sound.frameLength) ? self.sound.floatChannelData![channel][at] : 0
                        }
                    }
                    self.position += self.frames
                    take(piece)
                }
            }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() { queue.sync { timer?.cancel(); timer = nil } }
}
#endif
