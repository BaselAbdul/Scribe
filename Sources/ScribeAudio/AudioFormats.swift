import Foundation
import AVFoundation

public enum AudioFormats {

    /// Everything is normalised to this rate before mixing or writing. 48 kHz
    /// is the native rate of the built-in input and output on this hardware, so
    /// the common case involves no resampling at all.
    public static let sampleRate: Double = 48_000

    public static func float32(channels: AVAudioChannelCount) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32,
                      sampleRate: sampleRate,
                      channels: channels,
                      interleaved: false)!
    }

    public static var mono: AVAudioFormat { float32(channels: 1) }
    public static var stereo: AVAudioFormat { float32(channels: 2) }

    /// AAC in an .m4a container at 64 kbps per channel.
    ///
    /// Roughly 29 MB/hour for stereo against roughly 345 MB/hour for 16-bit
    /// WAV. On a volume with under 14 GB free that difference decides whether
    /// "unlimited length" is real.
    public static func aacSettings(channels: Int,
                                   bitRatePerChannel: Int = 64_000) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitRatePerChannel * channels,
        ]
    }
}
