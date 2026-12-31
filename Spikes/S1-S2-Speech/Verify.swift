// CONTROL for S1/S2: are hi_IN, ur_IN and mul_IN actually distinct models?
//
// In S2 all three transcribers were co-hosted in ONE analyzer and emitted
// byte-identical text. That could mean "they are the same model" OR it could be
// an artifact of sharing a single analyzer/recognition engine. This spike
// removes the confound by transcribing the SAME clip with each locale in its
// OWN SpeechAnalyzer, sequentially, then diffing the transcripts.
//
// It also probes whether any locale ever emits Devanagari or Perso-Arabic
// script, and whether `AssetInventory.status(forModules:)` depends on whether
// the locale is currently reserved.
//
// Reservations: at most ONE is held at a time -- reserve, use, release
// immediately -- and cleanup at exit is unconditional.

import Foundation
import Speech
import AVFoundation
import CoreMedia

@main
struct Verify {

    static func describe(_ f: AVAudioFormat?) -> String {
        guard let f else { return "nil" }
        return "\(Int(f.sampleRate))Hz ch=\(f.channelCount) common=\(f.commonFormat.rawValue)"
    }

    static func scriptSet(_ s: String) -> [String] {
        var out = Set<String>()
        for u in s.unicodeScalars {
            switch u.value {
            case 0x0900...0x097F: out.insert("Devanagari")
            case 0x0600...0x06FF, 0x0750...0x077F, 0xFB50...0xFDFF,
                 0xFE70...0xFEFF: out.insert("Perso-Arabic")
            case 0x0041...0x005A, 0x0061...0x007A: out.insert("Latin")
            default: break
            }
        }
        return out.sorted()
    }

    static func loadConverted(path: String, to target: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let inFormat = file.processingFormat
        guard let inBuf = AVAudioPCMBuffer(
            pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NSError(domain: "V", code: 1)
        }
        try file.read(into: inBuf)
        if inFormat.isEqual(target) { return inBuf }
        guard let conv = AVAudioConverter(from: inFormat, to: target) else {
            throw NSError(domain: "V", code: 2)
        }
        guard let outBuf = AVAudioPCMBuffer(
            pcmFormat: target,
            frameCapacity: AVAudioFrameCount(
                Double(inBuf.frameLength) * (target.sampleRate / inFormat.sampleRate)) + 8192
        ) else { throw NSError(domain: "V", code: 3) }
        var supplied = false
        var err: NSError?
        _ = conv.convert(to: outBuf, error: &err) { _, st in
            if supplied { st.pointee = .endOfStream; return nil }
            supplied = true; st.pointee = .haveData; return inBuf
        }
        if let err { throw err }
        return outBuf
    }

    static func slice(_ buf: AVAudioPCMBuffer, seconds: Double) -> [AnalyzerInput] {
        let format = buf.format
        let bpf = Int(format.streamDescription.pointee.mBytesPerFrame)
        let chunkFrames = AVAudioFrameCount(seconds * format.sampleRate)
        guard format.isInterleaved, buf.audioBufferList.pointee.mNumberBuffers == 1, bpf > 0,
              let src = buf.audioBufferList.pointee.mBuffers.mData else {
            return [AnalyzerInput(buffer: buf, bufferStartTime: .zero)]
        }
        var out: [AnalyzerInput] = []
        var off: AVAudioFrameCount = 0
        while off < buf.frameLength {
            let n = min(chunkFrames, buf.frameLength - off)
            guard let c = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { break }
            c.frameLength = n
            guard let dst = c.mutableAudioBufferList.pointee.mBuffers.mData else { break }
            memcpy(dst, src.advanced(by: Int(off) * bpf), Int(n) * bpf)
            out.append(AnalyzerInput(buffer: c, bufferStartTime: CMTime(
                value: CMTimeValue(off), timescale: CMTimeScale(format.sampleRate))))
            off += n
        }
        return out
    }

    /// Transcribes `clip` with a single-locale transcriber in its own analyzer.
    static func solo(_ tag: String, clip: String) async -> String? {
        guard let loc = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: tag)) else {
            print("  \(tag): UNSUPPORTED"); return nil
        }

        // status BEFORE reserving, to test whether status depends on reservation
        let probe = SpeechTranscriber(locale: loc, preset: .transcription)
        let statusUnreserved = await AssetInventory.status(forModules: [probe])

        var reservedHere = false
        do {
            _ = try await AssetInventory.reserve(locale: loc)
            reservedHere = true
        } catch {
            print("  \(tag): reserve threw \(error)")
        }
        let statusReserved = await AssetInventory.status(forModules: [probe])

        // No early returns exist between here and the explicit release below,
        // so the single reservation cannot escape this function.
        var transcript: String?
        let t = SpeechTranscriber(locale: loc, transcriptionOptions: [],
                                  reportingOptions: [],
                                  attributeOptions: [.audioTimeRange])
        if let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) {
            let collector = Task { () -> [(Double, String)] in
                var acc: [(Double, String)] = []
                do {
                    for try await r in t.results where r.isFinal {
                        acc.append((CMTimeGetSeconds(r.range.start), String(r.text.characters)))
                    }
                } catch { print("  \(tag): results error \(error)") }
                return acc
            }
            do {
                let buf = try loadConverted(path: clip, to: format)
                let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
                let analyzer = SpeechAnalyzer(modules: [t])
                try await analyzer.start(inputSequence: stream)
                for i in slice(buf, seconds: 0.25) { cont.yield(i) }
                cont.finish()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                let rs = await collector.value.sorted { $0.0 < $1.0 }
                transcript = rs.map(\.1).joined()
            } catch {
                print("  \(tag): run threw \(error)")
                collector.cancel()
            }
        } else {
            print("  \(tag): bestAvailableAudioFormat == nil")
        }

        if reservedHere {
            let ok = await AssetInventory.release(reservedLocale: loc)
            print("  \(tag): release -> \(ok)")
        }

        print("  \(tag): status(unreserved)=\(statusUnreserved) status(reserved)=\(statusReserved)"
            + " selectedLocales=\(t.selectedLocales.map(\.identifier))")
        return transcript
    }

    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        print("=== VERIFY: are hi_IN / ur_IN / mul_IN distinct models? ===")
        print("timestamp: \(Date())")
        print(">>> reservedLocales AT STARTUP: "
            + "\(await AssetInventory.reservedLocales.map(\.identifier))")

        let clip = FileManager.default.currentDirectoryPath + "/audio/clipA-codeswitch.wav"
        var results: [(String, String)] = []

        for tag in ["mul_IN", "hi_IN", "ur_IN", "en_US", "bn_IN", "ta_IN"] {
            print("\n--- \(tag) in its OWN analyzer ---")
            if let text = await solo(tag, clip: clip) {
                results.append((tag, text))
                print("  transcript: \(text)")
                print("  scripts present: \(scriptSet(text))")
            }
            print("  reservedLocales now: "
                + "\(await AssetInventory.reservedLocales.map(\.identifier))")
        }

        print("\n=== CROSS-LOCALE COMPARISON (separate analyzers) ===")
        for (tag, text) in results {
            print("  \(tag.padding(toLength: 8, withPad: " ", startingAt: 0))"
                + "scripts=\(scriptSet(text)) len=\(text.count)")
        }
        print("\n=== IDENTICAL-OUTPUT MATRIX ===")
        for i in 0..<results.count {
            for j in (i + 1)..<results.count {
                let same = results[i].1 == results[j].1
                print("  \(results[i].0) vs \(results[j].0): "
                    + (same ? "IDENTICAL" : "different"))
            }
        }

        print("\n=== FINAL CLEANUP (unconditional) ===")
        let held = await AssetInventory.reservedLocales
        for l in held {
            print("  release(\(l.identifier)) -> \(await AssetInventory.release(reservedLocale: l))")
        }
        let final = await AssetInventory.reservedLocales
        print("reservedLocales FINAL: \(final.map(\.identifier))")
        print(final.isEmpty ? ">>> NO LEAK" : ">>> LEAK: \(final.map(\.identifier))")
    }
}
