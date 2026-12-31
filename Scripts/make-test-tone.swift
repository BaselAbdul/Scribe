// make-test-tone.swift — verification helper.
//
// Writes a WAV containing a steady sine tone. Used as the system-audio test
// signal: a single known frequency is unambiguous to detect in the recording,
// which is what turns "a file exists" into "the tap captured this exact
// signal".
//
// Build: swiftc -O -target arm64-apple-macos14.4 make-test-tone.swift -o make-test-tone
// Usage: make-test-tone <out.wav> <seconds> <hz> [amplitude]

import AVFoundation
import Foundation

let args = CommandLine.arguments
guard args.count >= 4,
      let seconds = Double(args[2]),
      let hz = Double(args[3]) else {
    print("usage: make-test-tone <out.wav> <seconds> <hz> [amplitude]")
    exit(2)
}
let amplitude = Float(args.count > 4 ? Double(args[4]) ?? 0.5 : 0.5)
let url = URL(fileURLWithPath: args[1])
let sampleRate = 48_000.0

guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                 sampleRate: sampleRate,
                                 channels: 2,
                                 interleaved: false) else { exit(1) }

// The AVAudioFile MUST be released before the process exits. It writes the
// final RIFF `data` chunk size on deallocation, so a file held by a top-level
// `let` until exit ends up with a header claiming zero audio bytes: `afinfo`
// reports "estimated duration: 0.000000 sec" and `afplay` plays nothing at all,
// even though the sample data is present on disk. Scoping it in a function
// guarantees deallocation.
func writeTone() throws {
    let file = try AVAudioFile(forWriting: url,
                               settings: [
                                   AVFormatIDKey: kAudioFormatLinearPCM,
                                   AVSampleRateKey: sampleRate,
                                   AVNumberOfChannelsKey: 2,
                                   AVLinearPCMBitDepthKey: 16,
                                   AVLinearPCMIsFloatKey: false,
                                   AVLinearPCMIsBigEndianKey: false,
                               ],
                               commonFormat: .pcmFormatFloat32,
                               interleaved: false)

    let chunkFrames = 48_000
    var written = 0
    let totalFrames = Int(seconds * sampleRate)

    while written < totalFrames {
        let n = min(chunkFrames, totalFrames - written)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(n)),
              let data = buffer.floatChannelData else { exit(1) }
        buffer.frameLength = AVAudioFrameCount(n)
        for f in 0..<n {
            let t = Double(written + f) / sampleRate
            let v = amplitude * Float(sin(2 * .pi * hz * t))
            data[0][f] = v
            data[1][f] = v
        }
        try file.write(from: buffer)
        written += n
    }
}

try writeTone()

let info = try AVAudioFile(forReading: url)
print("wrote \(url.path): \(seconds)s @ \(hz) Hz, amplitude \(amplitude) "
      + "— readback \(Double(info.length) / info.processingFormat.sampleRate)s")
