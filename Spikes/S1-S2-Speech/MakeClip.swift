// Concatenates the `say`-generated segments into single code-switched clips.
//
// No ffmpeg/sox on this machine and `afconvert` cannot concatenate, so this
// does it directly with AVAudioFile. 0.4 s of silence is inserted between
// segments so the analyzer sees clean utterance boundaries.
//
// Also prints the sample offset of each segment boundary, which S1 uses to line
// transcript time ranges up against the language of each segment.

import Foundation
import AVFoundation

@main
struct MakeClip {

    static let silenceSeconds = 0.4

    struct Segment { let path: String; let label: String }

    static func build(_ segments: [Segment], to outPath: String) throws {
        let dir = URL(fileURLWithPath: outPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: outPath)

        // Take the output format from the first segment (all are 16k mono Int16).
        let first = try AVAudioFile(forReading: URL(fileURLWithPath: segments[0].path))
        let format = first.processingFormat
        print("  output format: \(Int(format.sampleRate))Hz ch=\(format.channelCount) "
            + "common=\(format.commonFormat.rawValue)")

        let out = try AVAudioFile(
            forWriting: URL(fileURLWithPath: outPath),
            settings: first.fileFormat.settings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved)

        let silenceFrames = AVAudioFrameCount(silenceSeconds * format.sampleRate)
        var cursor: AVAudioFramePosition = 0

        for (i, seg) in segments.enumerated() {
            let f = try AVAudioFile(forReading: URL(fileURLWithPath: seg.path))
            guard f.processingFormat.sampleRate == format.sampleRate,
                  f.processingFormat.channelCount == format.channelCount else {
                throw NSError(domain: "MakeClip", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "format mismatch in \(seg.path)"])
            }
            guard let buf = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(f.length)) else {
                throw NSError(domain: "MakeClip", code: 2)
            }
            try f.read(into: buf)
            try out.write(from: buf)

            let start = Double(cursor) / format.sampleRate
            cursor += AVAudioFramePosition(buf.frameLength)
            let end = Double(cursor) / format.sampleRate
            let label = seg.label.padding(toLength: 24, withPad: " ", startingAt: 0)
            print("  [\(i + 1)] \(label)"
                + String(format: "%6.2fs -> %6.2fs  (%d frames)", start, end, buf.frameLength))

            // Trailing silence between segments (not after the last one).
            if i < segments.count - 1,
               let sil = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: silenceFrames) {
                sil.frameLength = silenceFrames
                if let ch = sil.int16ChannelData {
                    for c in 0..<Int(format.channelCount) {
                        memset(ch[c], 0, Int(silenceFrames) * 2)
                    }
                }
                try out.write(from: sil)
                cursor += AVAudioFramePosition(silenceFrames)
            }
        }
        print("  total: " + String(format: "%.2fs", Double(cursor) / format.sampleRate)
            + " -> \(outPath)")
    }

    static func main() {
        // Line-buffer stdout so piped logs survive a crash.
        setvbuf(stdout, nil, _IOLBF, 0)
        let base = FileManager.default.currentDirectoryPath
        func p(_ n: String) -> String { "\(base)/audio/\(n)" }

        do {
            print("=== Clip A: EN -> UR(Lekha/Devanagari proxy) -> EN -> HI ===")
            try build([
                Segment(path: p("seg1-en.wav"), label: "1 en"),
                Segment(path: p("seg2-ur-deva.wav"), label: "2 ur (hi-voice proxy)"),
                Segment(path: p("seg3-en.wav"), label: "3 en"),
                Segment(path: p("seg4-hi.wav"), label: "4 hi"),
            ], to: p("clipA-codeswitch.wav"))

            print("\n=== Clip B: same order, Urdu segment from Majed (ar_001) ===")
            try build([
                Segment(path: p("seg1-en.wav"), label: "1 en"),
                Segment(path: p("seg2-ur-arabic.wav"), label: "2 ur (arabic voice)"),
                Segment(path: p("seg3-en.wav"), label: "3 en"),
                Segment(path: p("seg4-hi.wav"), label: "4 hi"),
            ], to: p("clipB-codeswitch.wav"))
        } catch {
            print("FAILED: \(error)")
            exit(1)
        }
    }
}
