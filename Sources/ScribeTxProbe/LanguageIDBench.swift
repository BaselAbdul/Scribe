import Foundation
import ScribeCore
import ScribeTranscribe

/// Calibration harness for the acoustic language-ID model.
///
/// Answers three questions with numbers rather than with reasoning:
///
/// 1. Does whisper's language posterior survive being given a 1–2 s window
///    padded out to the encoder's fixed 30 s? This is the risk that decides
///    whether the whole approach works.
/// 2. Is `tiny` accurate enough, or is `base` — or the 574 MB transcription
///    model already on disk — actually needed?
/// 3. What does one decision cost, so the latency budget can be built out of
///    measurements instead of estimates?
enum LanguageIDBench {

    struct Truth: Decodable {
        struct Span: Decodable {
            let language: String
            let start: Double
            let end: Double
        }
        let spans: [Span]
        let duration: Double
    }

    static func run(audio: URL,
                    truth truthURL: URL,
                    windowLengths: [Double],
                    hopSeconds: Double,
                    modelFilter: String?) async {
        print("=== acoustic language-ID calibration ===")
        print("audio: \(audio.path)")
        print(String(format: "windows: %@  hop: %.2fs%@",
                     windowLengths.map { String(format: "%.2f", $0) }.joined(separator: " "),
                     hopSeconds,
                     modelFilter.map { "  models matching: \($0)" } ?? ""))

        let samples: [Float]
        let truth: Truth
        do {
            samples = try AudioBufferBridge.loadMonoSamples(from: audio)
            truth = try JSONDecoder().decode(Truth.self, from: Data(contentsOf: truthURL))
        } catch {
            print("could not load inputs: \(error)")
            return
        }
        let spans = truth.spans.map {
            LanguageIDCalibration.Span(language: $0.language, start: $0.start, end: $0.end)
        }
        print(String(format: "loaded %.2fs of 16 kHz mono, %d known spans",
                     Double(samples.count) / 16_000, spans.count))
        for span in spans {
            print(String(format: "  [%6.2f -> %6.2f] %@", span.start, span.end, span.language))
        }

        let store = WhisperModelStore.shared

        // The 574 MB transcription model is included as the "reuse what is
        // already downloaded" candidate, since the honest comparison is
        // against not adding a dependency at all.
        var candidates: [(id: String, url: URL)] = []
        for model in LanguageIDModel.all {
            if let url = await store.installedURL(for: model) {
                candidates.append((model.id, url))
            } else {
                print("skipping \(model.id): not installed")
            }
        }
        if let big = await store.resolvedModel(preferring: "large-v3-turbo-q5_0"),
           let url = await store.installedURL(for: big) {
            candidates.append((big.id, url))
        }

        if let modelFilter {
            candidates = candidates.filter { $0.id.contains(modelFilter) }
        }

        var sweeps: [LanguageIDCalibration.Sweep] = []
        for candidate in candidates {
            // Reusing `LanguageIDModel` as the carrier for the large model too:
            // only the file path matters to the loader, and the alternative is
            // a second code path in the thing being measured.
            let carrier = LanguageIDModel(id: candidate.id,
                                          fileName: candidate.url.lastPathComponent,
                                          displayName: candidate.id,
                                          byteCount: 0,
                                          sha256: "",
                                          url: candidate.url)
            let identifier = AcousticLanguageIdentifier(model: carrier, modelURL: candidate.url)
            let loadStart = Date()
            do {
                try await identifier.prepare()
            } catch {
                print("\n\(candidate.id): failed to load — \(error)")
                continue
            }
            let loadSeconds = Date().timeIntervalSince(loadStart)
            print(String(format: "\n=== %@ (loaded in %.2fs) ===", candidate.id, loadSeconds))

            // One throwaway detection first: the first call to a freshly loaded
            // context pays for Metal pipeline compilation, and folding that
            // into the reported per-window cost would overstate it by an order
            // of magnitude.
            _ = try? await identifier.detailedIdentify(
                samples: Array(samples[0..<min(samples.count, 16_000)]), startMediaTime: 0)

            for windowSeconds in windowLengths {
                do {
                    let sweep = try await LanguageIDCalibration.sweep(
                        samples: samples, spans: spans, identifier: identifier,
                        modelID: candidate.id, windowSeconds: windowSeconds,
                        hopSeconds: hopSeconds)
                    sweeps.append(sweep)
                    report(sweep)
                } catch {
                    print(String(format: "  %.2fs window: failed — %@", windowSeconds, "\(error)"))
                }
            }
            await identifier.teardown()
        }

        print("\n=== summary: accuracy (english/hindustani) and median inference ===")
        print(String(format: "  %-22@ %6@ %10@ %10@ %9@ %9@ %8@",
                     "model", "win", "english", "hindus.", "overall", "margin", "p50 ms"))
        for sweep in sweeps {
            let english = sweep.accuracy(for: "english")
            let hindustani = sweep.accuracy(for: "hindustani")
            print(String(format: "  %-22@ %5.2fs %5d/%-4d %5d/%-4d %8.1f%% %9.2f %8.1f",
                         sweep.modelID, sweep.windowSeconds,
                         english.correct, english.total,
                         hindustani.correct, hindustani.total,
                         sweep.overallAccuracy * 100,
                         sweep.worstCorrectMargin,
                         sweep.percentile(0.5) * 1000))
        }

        print("\n=== windows the model got wrong ===")
        var mistakes = 0
        for sweep in sweeps {
            for window in sweep.labelled where window.isCorrect == false {
                mistakes += 1
                print(String(format: "  %-22@ %.2fs win [%6.2f->%6.2f] truth=%-10@ said=%-10@ p(en)=%.3f mass=%.2f top=%@",
                             sweep.modelID, sweep.windowSeconds,
                             window.start, window.end, window.truth ?? "-",
                             window.predicted, window.englishProbability,
                             window.familyMass, window.rankedSummary))
            }
        }
        if mistakes == 0 { print("  none") }

        reportGroupingAblation(sweeps)
    }

    /// Whether counting Hindustani's South Asian neighbours toward Hindustani is
    /// worth doing, or merely tidy.
    ///
    /// `AcousticLanguageIdentifier` sums `hi` and `ur` with `pa`, `ne`, `mr`,
    /// `bn`, `sa`, `gu` and `sd`. That is a real decision and it needs a real
    /// justification, so both groupings are scored here from the same runs: the
    /// narrow one is Hindi and Urdu alone, the wide one is what ships. None of
    /// these neighbours is remotely confusable with English, so the wide grouping
    /// cannot cost English accuracy — the question is only what it buys on the
    /// Hindustani side.
    private static func reportGroupingAblation(_ sweeps: [LanguageIDCalibration.Sweep]) {
        print("\n=== grouping ablation: hi+ur alone vs with South Asian neighbours ===")
        print(String(format: "  %-22@ %6@ %14@ %14@", "model", "win", "hi+ur only", "with neighbours"))
        for sweep in sweeps {
            var narrowCorrect = 0
            var wideCorrect = 0
            var total = 0
            for window in sweep.labelled {
                total += 1
                if window.narrowPrediction == window.truth { narrowCorrect += 1 }
                if window.predicted == window.truth { wideCorrect += 1 }
            }
            guard total > 0 else { continue }
            print(String(format: "  %-22@ %5.2fs %8d/%-5d %8d/%-5d",
                         sweep.modelID, sweep.windowSeconds,
                         narrowCorrect, total, wideCorrect, total))
        }
    }

    private static func report(_ sweep: LanguageIDCalibration.Sweep) {
        let english = sweep.accuracy(for: "english")
        let hindustani = sweep.accuracy(for: "hindustani")
        print(String(format: "  window %.2fs: %d windows (%d labelled)  english %d/%d  hindustani %d/%d  p50 %.1f ms  p95 %.1f ms",
                     sweep.windowSeconds, sweep.results.count, sweep.labelled.count,
                     english.correct, english.total,
                     hindustani.correct, hindustani.total,
                     sweep.percentile(0.5) * 1000, sweep.percentile(0.95) * 1000))
        // The raw ranking for one window per span, because the interesting
        // question early on is *which* languages the model reaches for on
        // Hindustani speech, not just whether English wins.
        var seen = Set<String>()
        for window in sweep.labelled {
            let key = "\(window.truth ?? "")-\(Int(window.start / 6))"
            guard seen.insert(key).inserted else { continue }
            print(String(format: "      [%6.2f] truth=%-10@ p(en)=%.3f mass=%.2f  %@",
                         window.start, window.truth ?? "-",
                         window.englishProbability, window.familyMass, window.rankedSummary))
        }
    }
}
