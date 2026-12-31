#if os(macOS)

import AVFoundation

/// Turns the call's audio into 48 kHz, whatever speed it is arriving at.
///
/// Apart from `SystemAudioTap` so that a headset changing speed in the middle of a
/// call can be tested without a headset, a call or a permission prompt.
///
/// Used only from the queue audio is delivered on.
final class CallAudioResampler {

    let channels: Int
    var rate: Double { monitor.assumed }
    /// How many times audio turned out to be at a rate nobody announced.
    private(set) var corrections = 0

    private var monitor: DeliveryRateMonitor
    private var conversion: (converter: AVAudioConverter, from: AVAudioFormat, to: AVAudioFormat)?

    init(rate: Double, channels: Int) throws {
        self.channels = channels
        monitor = DeliveryRateMonitor(assumed: rate)
        try convert(from: rate)
    }

    /// - Parameters:
    ///   - samples: interleaved, which is how the tap hands everything over.
    ///   - time: when the buffer arrived, in seconds on any steady clock, or `nil`
    ///     when the system did not say.
    func process(_ samples: UnsafePointer<Float>, frames: Int, at time: TimeInterval?,
                 deliver: (UnsafePointer<Float>, Int) -> Void) {
        if let time, let real = monitor.note(frames: frames, at: time) {
            corrections += 1
            // Left as it was if this fails, which is no worse than not noticing.
            try? convert(from: real)
        }
        guard let conversion else {
            deliver(samples, frames)
            return
        }
        guard let input = AVAudioPCMBuffer(pcmFormat: conversion.from, frameCapacity: AVAudioFrameCount(frames)),
              let output = AVAudioPCMBuffer(
                pcmFormat: conversion.to,
                frameCapacity: AVAudioFrameCount(Double(frames) * AudioFormats.sampleRate / conversion.from.sampleRate) + 256),
              let into = input.floatChannelData, let out = output.floatChannelData else { return }
        input.frameLength = AVAudioFrameCount(frames)
        into[0].update(from: samples, count: frames * channels)

        // Synchronous pull on this thread, so nothing escapes the call; see the
        // same pattern in `MicCapture`.
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var error: NSError?
        conversion.converter.convert(to: output, error: &error) { _, status in
            guard let buffer = pending else {
                status.pointee = .noDataNow
                return nil
            }
            pending = nil
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, output.frameLength > 0 else { return }
        deliver(out[0], Int(output.frameLength))
    }

    /// Without this the samples would be written as if they were already 48 kHz:
    /// slightly high and steadily drifting from a 44.1 kHz DAC, and three times too
    /// fast from a Bluetooth headset in call mode.
    private func convert(from rate: Double) throws {
        guard rate != AudioFormats.sampleRate else {
            conversion = nil
            return
        }
        func format(_ rate: Double) -> AVAudioFormat? {
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                          channels: AVAudioChannelCount(channels), interleaved: true)
        }
        guard let from = format(rate), let to = format(AudioFormats.sampleRate),
              let converter = AVAudioConverter(from: from, to: to) else {
            throw SystemAudioTapError.unsupportedRate(rate)
        }
        conversion = (converter, from, to)
    }
}

#endif
