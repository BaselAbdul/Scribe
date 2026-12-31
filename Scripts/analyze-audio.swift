// analyze-audio.swift — verification helper.
//
// Reports what is actually inside an audio file: duration, format, level, and
// the dominant frequency per channel. Used to prove a recording contains real
// audio from the expected source rather than silence or a duplicated buffer.
//
// Build: swiftc -O -target arm64-apple-macos14.4 analyze-audio.swift -o analyze-audio

import Accelerate
import AVFoundation
import Foundation

struct Report {
    var path: String
    var duration: Double
    var sampleRate: Double
    var channels: Int
    var frames: Int
    var rms: [Float]
    var peak: [Float]
    var dominantHz: [Double]
    var silentFraction: Double
    var bytes: Int64
}

/// Dominant frequency via the largest magnitude bin of a Hann-windowed FFT.
func dominantFrequency(_ samples: [Float], sampleRate: Double) -> Double {
    let n = min(1 << 15, 1 << Int(log2(Double(max(samples.count, 2)))))
    guard n >= 64 else { return 0 }

    // Take the window with the most energy, so a mostly-silent file still
    // reports the frequency of the part that has content.
    var bestStart = 0
    var bestEnergy: Float = -1
    var start = 0
    while start + n <= samples.count {
        var energy: Float = 0
        vDSP_svesq(Array(samples[start..<(start + n)]), 1, &energy, vDSP_Length(n))
        if energy > bestEnergy { bestEnergy = energy; bestStart = start }
        start += n
    }
    var window = Array(samples[bestStart..<min(bestStart + n, samples.count)])
    if window.count < n { window.append(contentsOf: [Float](repeating: 0, count: n - window.count)) }

    var hann = [Float](repeating: 0, count: n)
    vDSP_hann_window(&hann, vDSP_Length(n), Int32(vDSP_HANN_NORM))
    vDSP_vmul(window, 1, hann, 1, &window, 1, vDSP_Length(n))

    let log2n = vDSP_Length(log2(Double(n)))
    guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return 0 }
    defer { vDSP_destroy_fftsetup(setup) }

    var real = [Float](repeating: 0, count: n / 2)
    var imag = [Float](repeating: 0, count: n / 2)
    var magnitudes = [Float](repeating: 0, count: n / 2)

    real.withUnsafeMutableBufferPointer { realPtr in
        imag.withUnsafeMutableBufferPointer { imagPtr in
            var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
            window.withUnsafeBufferPointer { src in
                src.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { c in
                    vDSP_ctoz(c, 2, &split, 1, vDSP_Length(n / 2))
                }
            }
            vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
        }
    }

    // Ignore DC and the lowest few bins, which are dominated by offset/rumble.
    var maxIndex = 1
    var maxValue: Float = 0
    for i in 2..<(n / 2) where magnitudes[i] > maxValue {
        maxValue = magnitudes[i]
        maxIndex = i
    }
    return Double(maxIndex) * sampleRate / Double(n)
}

func analyze(_ path: String) throws -> Report {
    let url = URL(fileURLWithPath: path)
    let file = try AVAudioFile(forReading: url)
    let processingFormat = file.processingFormat
    let frameCount = AVAudioFrameCount(file.length)
    guard frameCount > 0 else {
        return Report(path: path, duration: 0, sampleRate: processingFormat.sampleRate,
                      channels: Int(processingFormat.channelCount), frames: 0,
                      rms: [], peak: [], dominantHz: [], silentFraction: 1, bytes: 0)
    }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat,
                                        frameCapacity: frameCount) else {
        throw NSError(domain: "analyze", code: 1)
    }
    try file.read(into: buffer)

    let channels = Int(processingFormat.channelCount)
    let frames = Int(buffer.frameLength)
    guard let data = buffer.floatChannelData else { throw NSError(domain: "analyze", code: 2) }

    var rms = [Float](), peak = [Float](), dominant = [Double]()
    var silentFrames = 0

    for ch in 0..<channels {
        let samples = Array(UnsafeBufferPointer(start: data[ch], count: frames))
        var r: Float = 0
        vDSP_rmsqv(samples, 1, &r, vDSP_Length(frames))
        var p: Float = 0
        vDSP_maxmgv(samples, 1, &p, vDSP_Length(frames))
        rms.append(r)
        peak.append(p)
        dominant.append(dominantFrequency(samples, sampleRate: processingFormat.sampleRate))
    }

    // Count frames where every channel is essentially zero.
    for f in 0..<frames {
        var quiet = true
        for ch in 0..<channels where abs(data[ch][f]) > 0.0005 { quiet = false; break }
        if quiet { silentFrames += 1 }
    }

    let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap(Int64.init) ?? 0

    return Report(path: path,
                  duration: Double(frames) / processingFormat.sampleRate,
                  sampleRate: processingFormat.sampleRate,
                  channels: channels,
                  frames: frames,
                  rms: rms, peak: peak, dominantHz: dominant,
                  silentFraction: Double(silentFrames) / Double(frames),
                  bytes: bytes)
}

func dbfs(_ v: Float) -> String {
    v <= 0 ? "-inf" : String(format: "%.1f dBFS", 20 * log10(v))
}

let paths = Array(CommandLine.arguments.dropFirst())
guard !paths.isEmpty else {
    print("usage: analyze-audio <file.m4a> [...]")
    exit(2)
}

var failures = 0
for path in paths {
    print("=== \(URL(fileURLWithPath: path).lastPathComponent) ===")
    do {
        let r = try analyze(path)
        guard r.frames > 0, r.rms.count == r.channels else {
            print("  duration      : 0")
            print("  VERDICT       : EMPTY — the container reports no audio frames "
                  + "(a writer that was never closed leaves a zero-length data chunk)")
            failures += 1
            continue
        }
        let kbps = r.duration > 0 ? Double(r.bytes) * 8 / r.duration / 1000 : 0
        print(String(format: "  duration      : %.3f s", r.duration))
        print("  format        : \(Int(r.sampleRate)) Hz, \(r.channels) ch")
        print("  size          : \(r.bytes) bytes (\(String(format: "%.0f", kbps)) kbps)")
        print(String(format: "  MB/hour       : %.1f", Double(r.bytes) / 1_048_576 / (r.duration / 3600)))
        for ch in 0..<r.channels {
            print("  ch\(ch) RMS/peak  : \(dbfs(r.rms[ch])) / \(dbfs(r.peak[ch]))"
                  + String(format: "   dominant %.1f Hz", r.dominantHz[ch]))
        }
        print(String(format: "  silence       : %.1f%% of frames", r.silentFraction * 100))
        if r.silentFraction > 0.98 { print("  VERDICT       : SILENT — no usable audio"); failures += 1 }
        else { print("  VERDICT       : contains audio") }
    } catch {
        print("  ERROR: \(error.localizedDescription)")
        failures += 1
    }
}
exit(failures > 0 ? 1 : 0)
