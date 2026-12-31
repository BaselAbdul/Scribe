import AVFoundation
import Foundation
import ScribeCore
import ScribeTranscribe

/// Runs the acoustic language-ID path twice over the same recording — once
/// through the live capture plumbing and once through the file plumbing — and
/// reports where the two diverge.
///
/// This exists because the two paths were never compared. `transcribeAudioFile`
/// hands the windower exact contiguous 0.5 s blocks of 16 kHz audio; a live
/// recording hands it whatever `TranscriptionAudioFeed.drainForLanguageID`
/// happens to have converted since the last 100 ms tick, after a 48 kHz
/// interleaved ring and an `AVAudioConverter`. Every calibration number in the
/// tree was measured on the first of those. A real meeting only ever exercises
/// the second, and a fault that lives in the difference is invisible to every
/// test and every bench.
///
/// Reports per-gate abstention counts as well as totals, because "no votes" and
/// "votes that were all rejected" are different bugs with different fixes.
enum LanguageIDTrace {

    struct Tally {
        var windows = 0
        var informative = 0
        var abstainedFamilyMass = 0
        var abstainedMargin = 0
        var abstainedEnglishMass = 0
        var english = 0
        var hindustani = 0
        var switches: [(to: String, at: Double)] = []
        var firstWindowEnd: Double?
        var lastWindowEnd: Double?
        /// Windows whose media time ran backwards or repeated, which is what a
        /// spurious resync looks like from the outside.
        var nonMonotonicWindows = 0
        var resyncGaps: [Double] = []
    }

    static func run(audio url: URL, startupStallSeconds: Double, verbose: Bool) async {
        print("=== language-ID trace ===")
        print("file: \(url.path)")

        let store = WhisperModelStore.shared
        guard let model = await store.resolvedLanguageIDModel(preferring: LanguageIDModel.tiny.id),
              let modelURL = await store.installedURL(for: model) else {
            print("FAIL: no language-ID model installed")
            return
        }
        let identifier = AcousticLanguageIdentifier(model: model, modelURL: modelURL)
        do { try await identifier.prepare() } catch {
            print("FAIL: could not load \(model.id): \(error)")
            return
        }
        print("model: \(modelURL.lastPathComponent) loaded")

        // MARK: file plumbing — what every calibration number was measured on

        let mono: [Float]
        do { mono = try AudioBufferBridge.loadMonoSamples(from: url) } catch {
            print("FAIL: could not read \(url.lastPathComponent): \(error)")
            return
        }
        print(String(format: "audio: %.1fs at 16 kHz mono (%d samples)",
                     Double(mono.count) / 16_000, mono.count))

        var fileWindows: [(LanguageIDWindower.Window, TimeInterval)] = []
        let fileWindower = LanguageIDWindower()
        var offset = 0
        while offset < mono.count {
            let end = min(offset + 8_000, mono.count)
            let start = Double(offset) / 16_000
            for window in fileWindower.append(Array(mono[offset..<end]), startMediaTime: start) {
                fileWindows.append((window, start))
            }
            offset = end
        }

        // MARK: live plumbing — 48 kHz interleaved ring, converter, 100 ms tick

        var liveWindows: [(LanguageIDWindower.Window, TimeInterval)] = []
        let liveWindower = LanguageIDWindower()
        var liveChunkSizes: [Int] = []
        var liveChunkStarts: [Double] = []
        do {
            let feed = try TranscriptionAudioFeed(inputSampleRate: 48_000)
            feed.setEnabled(true)
            let (interleaved, channels) = try loadInterleaved48k(from: url)
            // 512 frames is the order the mic and tap callbacks actually deliver,
            // so the ring sees the same fragmentation a meeting produces.
            let callbackFrames = 512
            // 48 kHz / 512 frames is 93 callbacks per second; the drain loop ticks
            // ten times a second, so about nine callbacks land between pumps.
            let callbacksPerTick = Int((0.1 * 48_000 / Double(callbackFrames)).rounded())
            let totalFrames = interleaved.count / channels
            var sinceTick = 0
            var stalledFor = 0.0
            var frame = 0

            while frame < totalFrames {
                let frames = min(callbackFrames, totalFrames - frame)
                interleaved.withUnsafeBufferPointer {
                    feed.append($0.baseAddress! + frame * channels,
                                frames: frames, channels: channels)
                }
                frame += frames
                sinceTick += 1
                // The drain loop does not exist yet while the engines start up.
                // That backlog is real: the ring holds thirty seconds and the
                // language-ID carry holds four.
                if stalledFor < startupStallSeconds {
                    stalledFor += Double(frames) / 48_000
                    sinceTick = 0
                    continue
                }
                guard sinceTick >= callbacksPerTick else { continue }
                sinceTick = 0
                guard let chunk = feed.drainForLanguageID() else { continue }
                liveChunkSizes.append(chunk.samples.count)
                liveChunkStarts.append(chunk.startMediaTime)
                for window in liveWindower.append(chunk.samples,
                                                  startMediaTime: chunk.startMediaTime) {
                    liveWindows.append((window, chunk.startMediaTime))
                }
            }
            if let chunk = feed.drainForLanguageID() {
                liveChunkSizes.append(chunk.samples.count)
                liveChunkStarts.append(chunk.startMediaTime)
                for window in liveWindower.append(chunk.samples,
                                                  startMediaTime: chunk.startMediaTime) {
                    liveWindows.append((window, chunk.startMediaTime))
                }
            }
            print(String(format: "live feed: %d chunks, %d dropped 48 kHz frames, chunk samples min %d max %d mean %d",
                         liveChunkSizes.count, feed.droppedFrameCount,
                         liveChunkSizes.min() ?? 0, liveChunkSizes.max() ?? 0,
                         liveChunkSizes.isEmpty ? 0 : liveChunkSizes.reduce(0, +) / liveChunkSizes.count))
        } catch {
            print("FAIL: live feed replay: \(error)")
            return
        }

        print("windows emitted: file \(fileWindows.count), live \(liveWindows.count)")

        let fileTally = await score(fileWindows, identifier: identifier,
                                   label: "file", verbose: verbose)
        let liveTally = await score(liveWindows, identifier: identifier,
                                    label: "live", verbose: verbose)

        print("\n=== comparison ===")
        report("file plumbing (0.5 s contiguous blocks)", fileTally)
        report("live plumbing (48 kHz ring, 100 ms tick)", liveTally)
        await identifier.teardown()
    }

    /// The file as 48 kHz interleaved Float32 at its native channel count,
    /// which is the geometry the capture callbacks hand to the feed.
    private static func loadInterleaved48k(from url: URL) throws -> ([Float], Int) {
        let file = try AVAudioFile(forReading: url)
        let channels = max(1, Int(file.processingFormat.channelCount))
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: 48_000,
                                         channels: AVAudioChannelCount(channels),
                                         interleaved: true),
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw TranscriptionError.audioConversionFailed("no 48 kHz interleaved converter")
        }
        let readChunk: AVAudioFrameCount = 32_768
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                              frameCapacity: readChunk),
              let outBuffer = AVAudioPCMBuffer(
                pcmFormat: target,
                frameCapacity: AVAudioFrameCount(Double(readChunk)
                    * 48_000 / file.processingFormat.sampleRate) + 4_096) else {
            throw TranscriptionError.audioConversionFailed("cannot allocate conversion buffers")
        }
        var out: [Float] = []
        nonisolated(unsafe) let source = inBuffer
        var done = false
        while !done {
            var error: NSError?
            let status = converter.convert(to: outBuffer, error: &error) { _, inputStatus in
                do {
                    source.frameLength = 0
                    try file.read(into: source)
                    if source.frameLength == 0 {
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    inputStatus.pointee = .haveData
                    return source
                } catch {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
            }
            if let error { throw error }
            if outBuffer.frameLength > 0, let channel = outBuffer.floatChannelData?[0] {
                out.append(contentsOf: UnsafeBufferPointer(
                    start: channel, count: Int(outBuffer.frameLength) * channels))
            }
            if status == .endOfStream || status == .error { done = true }
            outBuffer.frameLength = 0
        }
        return (out, channels)
    }

    private static func score(_ windows: [(LanguageIDWindower.Window, TimeInterval)],
                              identifier: AcousticLanguageIdentifier,
                              label: String,
                              verbose: Bool) async -> Tally {
        var configuration = LanguageRouter.Configuration()
        configuration.usesAcousticRouting = true
        var router = LanguageRouter(configuration: configuration,
                                    lexicon: RegisterLexicon.loadDefault())
        var tally = Tally()
        var previousOnset: TimeInterval?
        var previousEnd = -Double.greatestFiniteMagnitude

        for (window, _) in windows {
            guard let verdict = try? await identifier.identify(samples: window.samples,
                                                              startMediaTime: window.startMediaTime)
            else { continue }
            tally.windows += 1
            if tally.firstWindowEnd == nil { tally.firstWindowEnd = window.endMediaTime }
            if window.endMediaTime <= previousEnd { tally.nonMonotonicWindows += 1 }
            if window.endMediaTime - previousEnd > 1.0, previousEnd > 0 {
                tally.resyncGaps.append(window.endMediaTime - previousEnd)
            }
            previousEnd = window.endMediaTime
            tally.lastWindowEnd = window.endMediaTime

            let vote = LanguageRouter.AcousticVote(
                windowStartMediaTime: window.startMediaTime,
                windowEndMediaTime: window.endMediaTime,
                englishProbability: verdict.englishProbability,
                familyMass: verdict.familyMass,
                englishMass: verdict.englishMass,
                voicedSeconds: window.voicedSeconds,
                cumulativeVoicedSeconds: window.cumulativeVoicedSeconds)

            if vote.familyMass < configuration.acousticFamilyMassFloor {
                tally.abstainedFamilyMass += 1
            } else if vote.margin < configuration.acousticMargin {
                tally.abstainedMargin += 1
            } else if vote.family == .english,
                      vote.englishMass < configuration.acousticEnglishMassFloor {
                tally.abstainedEnglishMass += 1
            } else {
                tally.informative += 1
                if vote.family == .english { tally.english += 1 } else { tally.hindustani += 1 }
            }

            if let previous = previousOnset, window.speechOnsetMediaTime > previous + 1e-6 {
                router.endAcousticUtterance()
            }
            previousOnset = window.speechOnsetMediaTime
            let decision = router.observe(vote)
            if decision.didCommitSwitch {
                tally.switches.append((decision.observedFamily.rawValue, window.endMediaTime))
            }
            if verbose {
                print(String(format: "  %@ [%6.2f->%6.2f] p(en)=%.3f mass=%.3f en=%.3f hi=%.3f voiced=%.2f top=%@ %.2f",
                             label, window.startMediaTime, window.endMediaTime,
                             verdict.englishProbability, verdict.familyMass,
                             verdict.englishMass, verdict.hindustaniMass,
                             window.voicedSeconds, verdict.topLanguageCode,
                             verdict.topLanguageProbability))
            }
        }
        return tally
    }

    // MARK: Gate calibration against known-Hindustani audio

    struct TruthSpan: Decodable {
        let start: Double
        let end: Double
        let family: String
        let trusted: Bool
    }

    /// Scores each abstention gate against spans whose language is known, and
    /// sweeps the two that reject the most.
    ///
    /// The asymmetry in the truth data is the whole reason this is written the way
    /// it is, and it has to be stated or the numbers will be over-read. The
    /// Hindustani spans are trustworthy: they are the segments whisper was asked
    /// to render in `ur`/`hi` and did, in native script, and whisper answering in
    /// Nastaliq rather than Latin is a statement about the audio. The English
    /// spans are *not* trustworthy — they are whatever the broken router left
    /// tagged `en_US`, which is exactly the population that contains mislabelled
    /// Urdu. So the only sound question to ask of this data is the one that
    /// matters anyway: over audio that is definitely Hindustani, how many windows
    /// does each gate throw away, and would relaxing it recover them correctly or
    /// merely produce more wrong votes?
    static func calibrate(audio url: URL, truth truthURL: URL) async {
        print("=== abstention-gate calibration ===")
        let spans: [TruthSpan]
        do {
            struct File: Decodable { let spans: [TruthSpan] }
            spans = try JSONDecoder().decode(File.self, from: Data(contentsOf: truthURL)).spans
        } catch {
            print("FAIL: could not read \(truthURL.lastPathComponent): \(error)")
            return
        }

        let store = WhisperModelStore.shared
        guard let model = await store.resolvedLanguageIDModel(preferring: LanguageIDModel.tiny.id),
              let modelURL = await store.installedURL(for: model) else {
            print("FAIL: no language-ID model installed"); return
        }
        let identifier = AcousticLanguageIdentifier(model: model, modelURL: modelURL)
        do { try await identifier.prepare() } catch {
            print("FAIL: \(error)"); return
        }

        let mono: [Float]
        do { mono = try AudioBufferBridge.loadMonoSamples(from: url) } catch {
            print("FAIL: \(error)"); return
        }

        /// The family covering most of a window, or nil when nothing trustworthy
        /// does. Untrusted English spans are treated as unknown, not as English.
        func truthFamily(from start: Double, to end: Double) -> LanguageRouter.Family? {
            var hindustani = 0.0, unknown = 0.0
            for span in spans {
                let overlap = min(end, span.end) - max(start, span.start)
                guard overlap > 0 else { continue }
                if span.family == "hindustani", span.trusted { hindustani += overlap }
                else { unknown += overlap }
            }
            guard hindustani + unknown > 0 else { return nil }
            // Only a clear majority counts; a window straddling a boundary is
            // not evidence about either side.
            if hindustani > 0.7 * (hindustani + unknown) { return .hindustani }
            if unknown > 0.9 * (hindustani + unknown) { return nil }
            return nil
        }

        let windower = LanguageIDWindower()
        var scored: [(vote: LanguageRouter.AcousticVote, truth: LanguageRouter.Family?)] = []
        var offset = 0
        while offset < mono.count {
            let end = min(offset + 8_000, mono.count)
            let start = Double(offset) / 16_000
            for window in windower.append(Array(mono[offset..<end]), startMediaTime: start) {
                guard let verdict = try? await identifier.identify(
                    samples: window.samples, startMediaTime: window.startMediaTime) else { continue }
                scored.append((LanguageRouter.AcousticVote(
                    windowStartMediaTime: window.startMediaTime,
                    windowEndMediaTime: window.endMediaTime,
                    englishProbability: verdict.englishProbability,
                    familyMass: verdict.familyMass,
                    englishMass: verdict.englishMass,
                    voicedSeconds: window.voicedSeconds,
                    cumulativeVoicedSeconds: window.cumulativeVoicedSeconds),
                    truthFamily(from: window.startMediaTime, to: window.endMediaTime)))
            }
            offset = end
        }
        await identifier.teardown()

        let hindustaniWindows = scored.filter { $0.truth == .hindustani }
        print("windows: \(scored.count) total, \(hindustaniWindows.count) over known-Hindustani audio")
        print("")

        let shipping = LanguageRouter.Configuration()
        print("shipping gates: familyMass>=\(shipping.acousticFamilyMassFloor) "
              + "margin>=\(shipping.acousticMargin) englishMass>=\(shipping.acousticEnglishMassFloor)")
        print("")
        print("Of the windows over known-Hindustani audio, which gate rejects them,")
        print("and what would the recovered vote have said:")
        var byGate: [String: (right: Int, wrong: Int)] = [:]
        var passed = (right: 0, wrong: 0)
        for entry in hindustaniWindows {
            let vote = entry.vote
            let correct = vote.family == .hindustani
            let gate: String?
            if vote.familyMass < shipping.acousticFamilyMassFloor { gate = "familyMass" }
            else if vote.margin < shipping.acousticMargin { gate = "margin" }
            else if vote.family == .english,
                    vote.englishMass < shipping.acousticEnglishMassFloor { gate = "englishMass" }
            else { gate = nil }
            if let gate {
                var slot = byGate[gate] ?? (0, 0)
                if correct { slot.right += 1 } else { slot.wrong += 1 }
                byGate[gate] = slot
            } else if correct { passed.right += 1 } else { passed.wrong += 1 }
        }
        print(String(format: "  passed all gates : %3d correct, %3d wrong",
                     passed.right, passed.wrong))
        for gate in ["familyMass", "margin", "englishMass"] {
            let slot = byGate[gate] ?? (0, 0)
            print(String(format: "  rejected by %-11@: %3d would have been correct, %3d wrong",
                         gate, slot.right, slot.wrong))
        }

        print("\nSweeping the two gates that reject the most, over known-Hindustani windows:")
        print("  margin  enMass |  informative  correct  wrong  accuracy")
        for margin in [0.50, 0.40, 0.30, 0.20] {
            for englishMass in [0.70, 0.50, 0.30] {
                var configuration = LanguageRouter.Configuration()
                configuration.acousticMargin = margin
                configuration.acousticEnglishMassFloor = englishMass
                let router = LanguageRouter(configuration: configuration, lexicon: .fallback)
                var correct = 0, wrong = 0
                for entry in hindustaniWindows where router.isInformative(entry.vote) {
                    if entry.vote.family == .hindustani { correct += 1 } else { wrong += 1 }
                }
                let total = correct + wrong
                print(String(format: "   %.2f    %.2f  |  %4d        %4d     %4d   %5.1f%%",
                             margin, englishMass, total, correct, wrong,
                             total > 0 ? 100 * Double(correct) / Double(total) : 0))
            }
        }
    }

    private static func report(_ title: String, _ tally: Tally) {
        print("  \(title)")
        print("    windows                 : \(tally.windows)")
        print("    informative votes       : \(tally.informative) "
              + "(english \(tally.english), hindustani \(tally.hindustani))")
        print("    abstained: family mass  : \(tally.abstainedFamilyMass)")
        print("    abstained: margin       : \(tally.abstainedMargin)")
        print("    abstained: english mass : \(tally.abstainedEnglishMass)")
        print("    committed switches      : \(tally.switches.count)")
        print(String(format: "    window coverage         : %.2fs -> %.2fs",
                     tally.firstWindowEnd ?? 0, tally.lastWindowEnd ?? 0))
        print("    non-monotonic windows   : \(tally.nonMonotonicWindows)")
        if !tally.resyncGaps.isEmpty {
            print(String(format: "    gaps > 1 s              : %d, total %.1fs",
                         tally.resyncGaps.count, tally.resyncGaps.reduce(0, +)))
        }
        for change in tally.switches.prefix(12) {
            print(String(format: "      switch -> %-11@ at %.2fs", change.to, change.at))
        }
        if tally.switches.count > 12 { print("      … \(tally.switches.count - 12) more") }
    }
}
