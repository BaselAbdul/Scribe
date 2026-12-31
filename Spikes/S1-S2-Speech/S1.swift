// SPIKE S1 -- does the undocumented `mul_IN` locale perform automatic
// language/script code-switching inside a single transcript?
//
// Method: install the mul_IN asset, transcribe a deliberately code-switched
// clip (EN -> UR -> EN -> HI), then classify the Unicode script of every token
// of the resulting transcript. If mul_IN code-switches, we expect Latin for the
// English segments, Perso-Arabic for the Urdu segment and Devanagari for the
// Hindi segment, all inside one transcript.
//
// RESERVATION SAFETY (the hard requirement of this task): AssetInventory locale
// reservations are a global, process-external resource capped at
// maximumReservedLocales (5). `assetInstallationRequest(supporting:)` consumes
// a reservation as a side effect. This file therefore snapshots the reserved
// set at startup and, on every exit path including thrown errors, releases
// everything that is not in that snapshot. See `run()` / `main()`.

import Foundation
import Speech
import AVFoundation
import CoreMedia

// MARK: - Unicode script classification

enum UScript: String {
    case latin = "Latin"
    case devanagari = "Devanagari"
    case arabic = "Perso-Arabic"
    case digit = "Digit"
    case punct = "Punct/Space"
    case other = "Other"
}

func scriptOf(_ scalar: Unicode.Scalar) -> UScript {
    let v = scalar.value
    switch v {
    // Devanagari + Devanagari Extended + Vedic Extensions
    case 0x0900...0x097F, 0xA8E0...0xA8FF, 0x1CD0...0x1CFF: return .devanagari
    // Arabic, Arabic Supplement, Arabic Extended-A/B, Presentation Forms A/B
    case 0x0600...0x06FF, 0x0750...0x077F, 0x0870...0x089F,
         0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: return .arabic
    case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F: return .latin
    case 0x0030...0x0039, 0x0660...0x0669, 0x06F0...0x06F9,
         0x0966...0x096F: return .digit
    default:
        if scalar.properties.isWhitespace { return .punct }
        if v < 0x0080 { return .punct }
        return .other
    }
}

/// Dominant script of a token, ignoring punctuation/whitespace/digits.
func classify(_ token: String) -> (label: String, counts: [UScript: Int]) {
    var counts: [UScript: Int] = [:]
    for s in token.unicodeScalars { counts[scriptOf(s), default: 0] += 1 }
    let meaningful = counts.filter {
        $0.key != .punct && $0.key != .digit && $0.key != .other
    }
    if meaningful.isEmpty {
        return (counts.keys.contains(.digit) ? "Digit" : "Punct/Space", counts)
    }
    let sorted = meaningful.sorted { $0.value > $1.value }
    if sorted.count > 1 {
        return ("MIXED(" + sorted.map { "\($0.key.rawValue):\($0.value)" }
            .joined(separator: "+") + ")", counts)
    }
    return (sorted[0].key.rawValue, counts)
}

// MARK: - Spike

@main
struct S1 {

    static let asrAssetPath =
        "/System/Library/AssetsV2/com_apple_MobileAsset_UAF_Speech_AutomaticSpeechRecognition"

    static func mb(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576.0)
    }

    static func asrAssetBytes() -> Int64 {
        guard let e = FileManager.default.enumerator(
            at: URL(fileURLWithPath: asrAssetPath),
            includingPropertiesForKeys: [.fileAllocatedSizeKey, .isRegularFileKey]
        ) else { return -1 }
        var total: Int64 = 0
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.fileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileAllocatedSize ?? 0) }
        }
        return total
    }

    static func freeBytes() -> Int64 {
        let v = try? URL(fileURLWithPath: "/").resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return Int64(v?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    static func describe(_ f: AVAudioFormat?) -> String {
        guard let f else { return "nil" }
        return "\(Int(f.sampleRate))Hz ch=\(f.channelCount) "
            + "common=\(f.commonFormat.rawValue) interleaved=\(f.isInterleaved)"
    }

    // MARK: Audio loading

    /// Reads the whole file and converts it to `target`.
    static func loadConverted(path: String, to target: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let inFormat = file.processingFormat
        guard let inBuf = AVAudioPCMBuffer(
            pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NSError(domain: "S1", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "cannot alloc input buffer"])
        }
        try file.read(into: inBuf)
        print("    read \(inBuf.frameLength) frames as \(describe(inFormat))")

        if inFormat.isEqual(target) { return inBuf }

        guard let conv = AVAudioConverter(from: inFormat, to: target) else {
            throw NSError(domain: "S1", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "no converter \(inFormat) -> \(target)"])
        }
        let ratio = target.sampleRate / inFormat.sampleRate
        let cap = AVAudioFrameCount(Double(inBuf.frameLength) * ratio) + 8192
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else {
            throw NSError(domain: "S1", code: 12)
        }
        var supplied = false
        var err: NSError?
        let status = conv.convert(to: outBuf, error: &err) { _, outStatus in
            if supplied { outStatus.pointee = .endOfStream; return nil }
            supplied = true
            outStatus.pointee = .haveData
            return inBuf
        }
        if let err { throw err }
        print("    converted -> \(outBuf.frameLength) frames \(describe(target)) status=\(status.rawValue)")
        return outBuf
    }

    /// Slices a buffer into `seconds`-long AnalyzerInputs with correct start times.
    /// Feeding many small buffers (rather than one big one) is what makes this a
    /// real test of MID-STREAM language switching.
    static func slice(_ buf: AVAudioPCMBuffer, seconds: Double) -> [AnalyzerInput] {
        let format = buf.format
        let sd = format.streamDescription.pointee
        let bytesPerFrame = Int(sd.mBytesPerFrame)
        let chunkFrames = AVAudioFrameCount(seconds * format.sampleRate)
        guard format.isInterleaved, buf.audioBufferList.pointee.mNumberBuffers == 1,
              bytesPerFrame > 0,
              let srcBase = buf.audioBufferList.pointee.mBuffers.mData else {
            // Non-interleaved / multi-buffer: fall back to one shot.
            return [AnalyzerInput(buffer: buf, bufferStartTime: .zero)]
        }
        var out: [AnalyzerInput] = []
        var offset: AVAudioFrameCount = 0
        while offset < buf.frameLength {
            let n = min(chunkFrames, buf.frameLength - offset)
            guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { break }
            // Setting frameLength first also fixes up mDataByteSize.
            chunk.frameLength = n
            guard let dst = chunk.mutableAudioBufferList.pointee.mBuffers.mData else { break }
            memcpy(dst, srcBase.advanced(by: Int(offset) * bytesPerFrame),
                   Int(n) * bytesPerFrame)
            let start = CMTime(value: CMTimeValue(offset),
                               timescale: CMTimeScale(format.sampleRate))
            out.append(AnalyzerInput(buffer: chunk, bufferStartTime: start))
            offset += n
        }
        return out
    }

    // MARK: Transcription

    struct Captured {
        let isFinal: Bool
        let start: Double
        let end: Double
        let text: AttributedString
    }

    static func transcribe(clip: String, locale: Locale, label: String) async throws {
        print("\n--- transcribing \(label): \(URL(fileURLWithPath: clip).lastPathComponent) ---")

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence])

        print("  selectedLocales BEFORE analysis: \(transcriber.selectedLocales.map(\.identifier))")
        let formats = await transcriber.availableCompatibleAudioFormats
        print("  availableCompatibleAudioFormats: \(formats.count) -> \(formats.map(describe))")

        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber]) else {
            print("  !! bestAvailableAudioFormat == nil, cannot analyze")
            return
        }
        print("  analyzer format: \(describe(analyzerFormat))")

        let buffer = try loadConverted(path: clip, to: analyzerFormat)
        let inputs = slice(buffer, seconds: 0.25)
        print("  feeding \(inputs.count) chunks of <=0.25s")

        // Consume results concurrently with feeding.
        let collector = Task { () -> [Captured] in
            var acc: [Captured] = []
            do {
                for try await r in transcriber.results {
                    acc.append(Captured(
                        isFinal: r.isFinal,
                        start: CMTimeGetSeconds(r.range.start),
                        end: CMTimeGetSeconds(r.range.end),
                        text: r.text))
                }
            } catch {
                print("  results stream error: \(error)")
            }
            return acc
        }

        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.start(inputSequence: stream)

        // Sample selectedLocales while audio is mid-flight to catch any
        // dynamic expansion beyond the single requested locale.
        var localeSamples: [String] = []
        for (i, input) in inputs.enumerated() {
            cont.yield(input)
            if i % 8 == 0 {
                let s = transcriber.selectedLocales.map(\.identifier).joined(separator: ",")
                if localeSamples.last != s { localeSamples.append(s) }
            }
        }
        cont.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()

        let results = await collector.value
        let finals = results.filter(\.isFinal)

        print("  selectedLocales AFTER analysis: \(transcriber.selectedLocales.map(\.identifier))")
        print("  selectedLocales samples during feed: \(localeSamples)")
        print("  results: \(results.count) total, \(finals.count) final")

        // Full transcript = concatenation of final results in time order.
        var full = AttributedString()
        for f in finals.sorted(by: { $0.start < $1.start }) { full += f.text }
        let plain = String(full.characters)

        print("\n  ===== FULL TRANSCRIPT (\(label)) =====")
        print("  \(plain)")
        print("  ===== END TRANSCRIPT =====\n")

        print("  --- final results with time ranges ---")
        for f in finals.sorted(by: { $0.start < $1.start }) {
            let t = String(f.text.characters)
            print(String(format: "    [%6.2f - %6.2f] ", f.start, f.end)
                + "\(classify(t).label.padding(toLength: 14, withPad: " ", startingAt: 0)) \(t)")
        }

        print("\n  --- PER-TOKEN SCRIPT CLASSIFICATION ---")
        let tokens = plain.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        print("  \(tokens.count) tokens")
        var scriptTally: [String: Int] = [:]
        for (i, tok) in tokens.enumerated() {
            let c = classify(tok)
            scriptTally[c.label, default: 0] += 1
            let idx = String(format: "%3d", i)
            print("    \(idx)  \(c.label.padding(toLength: 16, withPad: " ", startingAt: 0))\(tok)")
        }
        print("  script tally: \(scriptTally)")
        print("  DISTINCT SCRIPTS IN TRANSCRIPT: \(Set(scriptTally.keys).sorted())")

        // Per-token confidence lives on AttributedString runs, not on tokens.
        print("\n  --- RUNS: confidence + audioTimeRange ---")
        var runCount = 0
        var withConf = 0
        for run in full.runs {
            runCount += 1
            let text = String(full[run.range].characters)
            let conf = run.transcriptionConfidence
            let tr = run.audioTimeRange
            if conf != nil { withConf += 1 }
            let confStr = conf.map { String(format: "%.4f", $0) } ?? "nil"
            var timeStr = "nil"
            if let tr { timeStr = String(format: "%.2f-%.2f",
                                         CMTimeGetSeconds(tr.start),
                                         CMTimeGetSeconds(tr.end)) }
            print("    conf=\(confStr.padding(toLength: 8, withPad: " ", startingAt: 0))"
                + "time=\(timeStr.padding(toLength: 14, withPad: " ", startingAt: 0))"
                + "\(classify(text).label.padding(toLength: 16, withPad: " ", startingAt: 0))"
                + "\(text)")
        }
        print("  runs=\(runCount) withConfidence=\(withConf)")
    }

    // MARK: Asset install

    static func install(_ locale: Locale) async throws {
        let t = SpeechTranscriber(locale: locale, preset: .transcription)
        let status = await AssetInventory.status(forModules: [t])
        print("  status(forModules:[\(locale.identifier)]) = \(status)")

        print("  reserving \(locale.identifier)...")
        let reserved = try await AssetInventory.reserve(locale: locale)
        print("  reserve(locale:) -> \(reserved)")
        print("  reservedLocales after reserve: "
            + "\(await AssetInventory.reservedLocales.map(\.identifier))")

        let beforeAssets = asrAssetBytes()
        let beforeFree = freeBytes()

        let request = try await AssetInventory.assetInstallationRequest(supporting: [t])
        print("  reservedLocales after assetInstallationRequest: "
            + "\(await AssetInventory.reservedLocales.map(\.identifier))")

        guard let request else {
            print("  assetInstallationRequest returned nil -> nothing to install")
            return
        }

        let progress = request.progress
        let watcher = Task {
            while !Task.isCancelled {
                print(String(format: "    progress %.1f%% (%lld/%lld)",
                             progress.fractionCompleted * 100,
                             progress.completedUnitCount, progress.totalUnitCount))
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        let t0 = Date()
        do {
            try await request.downloadAndInstall()
        } catch {
            watcher.cancel()
            print("  downloadAndInstall FAILED: \(error)")
            throw error
        }
        watcher.cancel()

        let afterAssets = asrAssetBytes()
        let afterFree = freeBytes()
        print(String(format: "  installed in %.1f s", -t0.timeIntervalSinceNow))
        print("  ASR asset store: \(mb(beforeAssets)) -> \(mb(afterAssets))"
            + "  DELTA=\(mb(afterAssets - beforeAssets))")
        print("  free space: \(mb(beforeFree)) -> \(mb(afterFree))"
            + "  CONSUMED=\(mb(beforeFree - afterFree))")
        print("  status now: \(await AssetInventory.status(forModules: [t]))")
    }

    // MARK: Body

    static func run() async throws {
        print("=== SPIKE S1: does mul_IN code-switch? ===")
        print("timestamp: \(Date())")
        print("free: \(mb(freeBytes()))  ASR assets: \(mb(asrAssetBytes()))")
        print("installedLocales BEFORE: "
            + "\(await SpeechTranscriber.installedLocales.map(\.identifier).sorted())")

        guard let mul = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: "mul_IN")) else {
            print("mul_IN NOT SUPPORTED -- aborting")
            return
        }
        print("resolved mul_IN -> \(mul.identifier)")

        print("\n=== installing mul_IN asset ===")
        try await install(mul)

        print("\n=== installedLocales AFTER mul_IN install ===")
        let after = await SpeechTranscriber.installedLocales.map(\.identifier).sorted()
        print("  \(after)")
        print("  hi_IN installed now? \(after.contains("hi_IN"))")
        print("  ur_IN installed now? \(after.contains("ur_IN"))")
        print("  mul_IN installed now? \(after.contains("mul_IN"))")

        try await transcribe(clip: FileManager.default.currentDirectoryPath
            + "/audio/clipA-codeswitch.wav", locale: mul,
            label: "CLIP A (Urdu via hi_IN voice proxy)")

        try await transcribe(clip: FileManager.default.currentDirectoryPath
            + "/audio/clipB-codeswitch.wav", locale: mul,
            label: "CLIP B (Urdu via ar_001 voice)")

        // Control: transcribe the same clip with an en_US-only transcriber, so we
        // can tell mul_IN's behaviour apart from "any model would emit Latin".
        if let en = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: "en_US")) {
            try await transcribe(clip: FileManager.default.currentDirectoryPath
                + "/audio/clipA-codeswitch.wav", locale: en,
                label: "CONTROL en_US on clip A")
        }
    }

    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)

        // Snapshot the reservation set so we can restore it no matter what.
        let baseline = await AssetInventory.reservedLocales
        print(">>> reservedLocales AT STARTUP: \(baseline.map(\.identifier))")
        let baselineIDs = Set(baseline.map(\.identifier))

        var failure: Error?
        do { try await run() } catch { failure = error; print("\n!!! S1 THREW: \(error)") }

        // Unconditional cleanup: release anything we added, on every path.
        print("\n=== RESERVATION CLEANUP ===")
        let now = await AssetInventory.reservedLocales
        print("reservedLocales before cleanup: \(now.map(\.identifier))")
        for locale in now where !baselineIDs.contains(locale.identifier) {
            let ok = await AssetInventory.release(reservedLocale: locale)
            print("  release(\(locale.identifier)) -> \(ok)")
        }
        let final = await AssetInventory.reservedLocales
        print("reservedLocales FINAL: \(final.map(\.identifier))")
        print(Set(final.map(\.identifier)) == baselineIDs
            ? ">>> NO LEAK: restored to startup state"
            : ">>> LEAK DETECTED: \(final.map(\.identifier)) != \(baselineIDs)")
        print("free: \(mb(freeBytes()))  ASR assets: \(mb(asrAssetBytes()))")

        if failure != nil { exit(1) }
    }
}
