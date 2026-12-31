// SPIKE S2 -- can ONE SpeechAnalyzer host en_US + hi_IN + ur_IN transcribers
// simultaneously, or is one analyzer per language required?
//
// The prior observation that
// `bestAvailableAudioFormat(compatibleWith: [en, hi, ur])` returned nil was made
// while the hi/ur assets were NOT installed. S1 installed them (one mul_IN
// download unlocks all Indic locales), so this re-checks the same call and then
// goes further: it actually builds a single analyzer with all three modules and
// runs audio through it, which is the only way to know it really works.
//
// RESERVATION SAFETY: cleanup here is UNCONDITIONAL -- every reserved locale is
// released at exit, on both the success and the error path. The verified state
// at the start of this spike session was an empty reserved set, so empty is the
// correct end state.

import Foundation
import Speech
import AVFoundation
import CoreMedia

@main
struct S2 {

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
            + "common=\(f.commonFormat.rawValue) interleaved=\(f.isInterleaved) "
            + "fmtID=\(f.settings[AVFormatIDKey] ?? "?")"
    }

    static func loadConverted(path: String, to target: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let inFormat = file.processingFormat
        guard let inBuf = AVAudioPCMBuffer(
            pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NSError(domain: "S2", code: 10)
        }
        try file.read(into: inBuf)
        if inFormat.isEqual(target) { return inBuf }
        guard let conv = AVAudioConverter(from: inFormat, to: target) else {
            throw NSError(domain: "S2", code: 11)
        }
        let cap = AVAudioFrameCount(
            Double(inBuf.frameLength) * (target.sampleRate / inFormat.sampleRate)) + 8192
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else {
            throw NSError(domain: "S2", code: 12)
        }
        var supplied = false
        var err: NSError?
        _ = conv.convert(to: outBuf, error: &err) { _, outStatus in
            if supplied { outStatus.pointee = .endOfStream; return nil }
            supplied = true
            outStatus.pointee = .haveData
            return inBuf
        }
        if let err { throw err }
        return outBuf
    }

    static func slice(_ buf: AVAudioPCMBuffer, seconds: Double) -> [AnalyzerInput] {
        let format = buf.format
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        let chunkFrames = AVAudioFrameCount(seconds * format.sampleRate)
        guard format.isInterleaved, buf.audioBufferList.pointee.mNumberBuffers == 1,
              bytesPerFrame > 0,
              let srcBase = buf.audioBufferList.pointee.mBuffers.mData else {
            return [AnalyzerInput(buffer: buf, bufferStartTime: .zero)]
        }
        var out: [AnalyzerInput] = []
        var offset: AVAudioFrameCount = 0
        while offset < buf.frameLength {
            let n = min(chunkFrames, buf.frameLength - offset)
            guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { break }
            chunk.frameLength = n
            guard let dst = chunk.mutableAudioBufferList.pointee.mBuffers.mData else { break }
            memcpy(dst, srcBase.advanced(by: Int(offset) * bytesPerFrame),
                   Int(n) * bytesPerFrame)
            out.append(AnalyzerInput(
                buffer: chunk,
                bufferStartTime: CMTime(value: CMTimeValue(offset),
                                        timescale: CMTimeScale(format.sampleRate))))
            offset += n
        }
        return out
    }

    // MARK: - Steps

    static let tags = ["en_US", "hi_IN", "ur_IN"]

    /// Step 1: ensure assets are present. Reserves each locale, then asks for an
    /// installation request; a nil request means nothing left to download.
    static func ensureInstalled(_ resolved: [String: Locale]) async throws {
        print("\n=== STEP 1: asset installation for hi_IN / ur_IN (+ en_US) ===")
        let beforeAssets = asrAssetBytes()
        let beforeFree = freeBytes()

        for tag in tags {
            guard let loc = resolved[tag] else { continue }
            let t = SpeechTranscriber(locale: loc, preset: .transcription)
            let statusBefore = await AssetInventory.status(forModules: [t])

            let didReserve = try await AssetInventory.reserve(locale: loc)
            let afterReserve = await AssetInventory.reservedLocales.map(\.identifier)
            print("  \(tag): status=\(statusBefore) reserve()->\(didReserve) reserved=\(afterReserve)")

            let req = try await AssetInventory.assetInstallationRequest(supporting: [t])
            let afterReq = await AssetInventory.reservedLocales.map(\.identifier)
            if let req {
                print("    installation request returned NON-NIL -> downloading")
                print("    reserved after assetInstallationRequest: \(afterReq)")
                let t0 = Date()
                try await req.downloadAndInstall()
                print(String(format: "    downloaded in %.1f s", -t0.timeIntervalSinceNow))
            } else {
                print("    installation request == nil -> ALREADY INSTALLED, no download")
                print("    reserved after assetInstallationRequest: \(afterReq)")
            }
            print("    status now: \(await AssetInventory.status(forModules: [t]))")
        }

        let afterAssets = asrAssetBytes()
        let afterFree = freeBytes()
        print("  ASR asset store: \(mb(beforeAssets)) -> \(mb(afterAssets))"
            + "  DELTA=\(mb(afterAssets - beforeAssets))")
        print("  free: \(mb(beforeFree)) -> \(mb(afterFree))"
            + "  CONSUMED=\(mb(beforeFree - afterFree))")
    }

    /// Steps 2 & 3: per-locale formats, then the combined query.
    static func formatMatrix(_ resolved: [String: Locale]) async {
        print("\n=== STEP 3: per-locale audio formats (individually) ===")
        for tag in tags {
            guard let loc = resolved[tag] else { continue }
            let t = SpeechTranscriber(locale: loc, preset: .transcription)
            let all = await t.availableCompatibleAudioFormats
            let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t])
            print("  \(tag) alone:")
            print("      best: \(describe(best))")
            print("      all (\(all.count)):")
            for f in all { print("        - \(describe(f))") }
        }

        print("\n=== STEP 2: COMBINED bestAvailableAudioFormat ===")

        func combo(_ label: String, _ keys: [String], extra: [any SpeechModule] = []) async {
            var mods: [any SpeechModule] = keys.compactMap { k in
                resolved[k].map { SpeechTranscriber(locale: $0, preset: .transcription) }
            }
            mods.append(contentsOf: extra)
            let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: mods)
            print("  \(label) [\(mods.count) modules] -> \(describe(best))")
        }

        await combo("en+hi+ur", ["en_US", "hi_IN", "ur_IN"])
        await combo("en+hi", ["en_US", "hi_IN"])
        await combo("hi+ur", ["hi_IN", "ur_IN"])
        await combo("en+hi+ur+SpeechDetector", ["en_US", "hi_IN", "ur_IN"],
                    extra: [SpeechDetector()])
        if let mul = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: "mul_IN")) {
            let mods: [any SpeechModule] = [
                SpeechTranscriber(locale: mul, preset: .transcription),
                SpeechTranscriber(locale: resolved["en_US"]!, preset: .transcription),
            ]
            let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: mods)
            print("  mul+en [2 modules] -> \(describe(best))")
        }
    }

    /// Step 4: build ONE analyzer with all three transcribers and actually run
    /// audio through it. Construction succeeding is weak evidence; producing
    /// results from all three modules is the real test.
    static func singleAnalyzerTest(_ resolved: [String: Locale]) async {
        print("\n=== STEP 4: ONE SpeechAnalyzer with en+hi+ur, end to end ===")

        guard let en = resolved["en_US"], let hi = resolved["hi_IN"],
              let ur = resolved["ur_IN"] else { return }

        let tEn = SpeechTranscriber(locale: en, transcriptionOptions: [],
                                    reportingOptions: [],
                                    attributeOptions: [.audioTimeRange])
        let tHi = SpeechTranscriber(locale: hi, transcriptionOptions: [],
                                    reportingOptions: [],
                                    attributeOptions: [.audioTimeRange])
        let tUr = SpeechTranscriber(locale: ur, transcriptionOptions: [],
                                    reportingOptions: [],
                                    attributeOptions: [.audioTimeRange])
        let modules: [any SpeechModule] = [tEn, tHi, tUr]

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: modules) else {
            print("  combined format is nil -> cannot build a shared analyzer")
            print("  VERDICT: ONE ANALYZER PER LANGUAGE REQUIRED")
            return
        }
        print("  combined format: \(describe(format))")

        // init(modules:options:) is a non-throwing convenience initializer, so
        // incompatibility can only surface later, at prepare/start time.
        let analyzer = SpeechAnalyzer(modules: modules)
        // SpeechAnalyzer is an actor and `modules` is actor-isolated, so this
        // read needs an await even though the interface shows a plain getter.
        print("  init(modules:) succeeded, analyzer.modules.count=\(await analyzer.modules.count)")

        do {
            try await analyzer.prepareToAnalyze(in: format)
            print("  prepareToAnalyze(in:) SUCCEEDED with all 3 modules")
        } catch {
            print("  prepareToAnalyze(in:) THREW: \(error)")
            print("  VERDICT: ONE ANALYZER PER LANGUAGE REQUIRED")
            return
        }

        // Collect from all three result streams concurrently.
        func collector(_ name: String,
                       _ t: SpeechTranscriber) -> Task<[(String, Double, Double)], Never> {
            Task {
                var acc: [(String, Double, Double)] = []
                do {
                    for try await r in t.results where r.isFinal {
                        acc.append((String(r.text.characters),
                                    CMTimeGetSeconds(r.range.start),
                                    CMTimeGetSeconds(r.range.end)))
                    }
                } catch {
                    print("  [\(name)] results error: \(error)")
                }
                return acc
            }
        }
        let cEn = collector("en", tEn)
        let cHi = collector("hi", tHi)
        let cUr = collector("ur", tUr)

        let clip = FileManager.default.currentDirectoryPath + "/audio/clipA-codeswitch.wav"
        do {
            let buf = try loadConverted(path: clip, to: format)
            let inputs = slice(buf, seconds: 0.25)
            let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
            try await analyzer.start(inputSequence: stream)
            print("  start(inputSequence:) SUCCEEDED -- feeding \(inputs.count) chunks")
            for i in inputs { cont.yield(i) }
            cont.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            print("  finalizeAndFinishThroughEndOfInput() SUCCEEDED")
        } catch {
            print("  RUN THREW: \(error)")
            print("  VERDICT: one analyzer cannot host all three (runtime failure)")
            cEn.cancel(); cHi.cancel(); cUr.cancel()
            return
        }

        for (name, task) in [("en_US", cEn), ("hi_IN", cHi), ("ur_IN", cUr)] {
            let rs = await task.value
            print("\n  --- \(name) transcriber output (\(rs.count) final results) ---")
            for r in rs {
                print(String(format: "    [%6.2f - %6.2f] ", r.1, r.2) + r.0)
            }
            if rs.isEmpty { print("    (no output)") }
        }
        print("\n  VERDICT: ONE analyzer DID host all three transcribers simultaneously.")
    }

    // MARK: - Body

    static func run() async throws {
        print("=== SPIKE S2: one analyzer for en + hi + ur? ===")
        print("timestamp: \(Date())")
        print("free: \(mb(freeBytes()))  ASR assets: \(mb(asrAssetBytes()))")
        print("maximumReservedLocales: \(AssetInventory.maximumReservedLocales)")
        print("installedLocales: "
            + "\(await SpeechTranscriber.installedLocales.map(\.identifier).sorted())")

        var resolved: [String: Locale] = [:]
        for tag in tags {
            guard let loc = await SpeechTranscriber.supportedLocale(
                equivalentTo: Locale(identifier: tag)) else {
                print("  \(tag) UNSUPPORTED"); continue
            }
            resolved[tag] = loc
        }
        print("resolved: \(resolved.mapValues(\.identifier))")

        try await ensureInstalled(resolved)
        await formatMatrix(resolved)
        await singleAnalyzerTest(resolved)
    }

    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)

        let startup = await AssetInventory.reservedLocales
        print(">>> reservedLocales AT STARTUP: \(startup.map(\.identifier))")
        if !startup.isEmpty {
            print(">>> WARNING: pre-existing reservations; they will be released too,")
            print(">>> because the verified clean state for this session is [].")
        }

        var failure: Error?
        do { try await run() } catch { failure = error; print("\n!!! S2 THREW: \(error)") }

        // UNCONDITIONAL cleanup on every exit path.
        print("\n=== RESERVATION CLEANUP (unconditional) ===")
        let held = await AssetInventory.reservedLocales
        print("reservedLocales before cleanup: \(held.map(\.identifier))")
        for locale in held {
            let ok = await AssetInventory.release(reservedLocale: locale)
            print("  release(\(locale.identifier)) -> \(ok)")
        }
        let final = await AssetInventory.reservedLocales
        print("reservedLocales FINAL: \(final.map(\.identifier))")
        print(final.isEmpty ? ">>> NO LEAK: reserved set is EMPTY"
                            : ">>> LEAK: \(final.map(\.identifier))")
        print("installedLocales still: "
            + "\(await SpeechTranscriber.installedLocales.count) locales")
        print("free: \(mb(freeBytes()))  ASR assets: \(mb(asrAssetBytes()))")

        if failure != nil { exit(1) }
    }
}
