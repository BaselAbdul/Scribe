import Foundation
import ScribeCore
import ScribeTranscribe

/// Replays the whole acoustic routing path — windower, model, hysteresis — over
/// a clip whose true language boundaries are known, and sweeps the hysteresis
/// settings.
///
/// This is how the new hysteresis values were chosen. The old two-utterance rule
/// existed to compensate for a slow, noisy signal and had to be re-tuned rather
/// than inherited, and "re-tuned" is only meaningful if the alternatives were
/// measured. Two properties are in tension and both are scored here:
///
/// * How much of the new language must be spoken before the switch commits.
/// * Whether a single stray foreign word can commit one.
///
/// The stray-word clip is not optional in this sweep. A setting that switches
/// fast and also flips on one word is not a better setting, and without running
/// both clips it looks like one.
enum LanguageIDReplay {

    struct Clip {
        let name: String
        let samples: [Float]
        let spans: [(family: String, start: Double, end: Double)]

        /// Media times where the language family actually changes.
        ///
        /// `at` is where the clip was spliced. `audibleAt` is the first frame
        /// after the splice that is actually above the silence floor, which is
        /// later whenever the synthesised sentence begins with a soft syllable
        /// or a moment of silence. Both are reported: measuring from the splice
        /// is the stricter number and measuring from first audible speech is the
        /// one that describes the detector rather than the test material.
        var trueSwitchTimes: [(at: Double, audibleAt: Double, to: String)] {
            var result: [(at: Double, audibleAt: Double, to: String)] = []
            var previous = spans.first?.family
            for span in spans.dropFirst() where span.family != previous {
                result.append((span.start, firstVoiced(after: span.start), span.family))
                previous = span.family
            }
            return result
        }

        func firstVoiced(after time: Double) -> Double {
            let rate = 16_000.0
            let frame = Int(0.05 * rate)
            var offset = Int(time * rate)
            while offset + frame <= samples.count {
                let energy = AcousticLanguageIdentifier
                    .speechEnergy(Array(samples[offset..<(offset + frame)]))
                if energy >= AcousticLanguageIdentifier.silenceEnergyThreshold {
                    return Double(offset) / rate
                }
                offset += frame
            }
            return time
        }
    }

    /// One vote, cached so the hysteresis can be swept without re-running the
    /// model 150 times per candidate setting.
    struct CachedVote {
        let vote: LanguageRouter.AcousticVote
        let inferenceSeconds: Double
        let onset: Double
    }

    struct Outcome {
        let switches: [(from: String, to: String, challengerStart: Double,
                        committedAt: Double, speechToCommit: Double)]
        let abstentions: Int
        let votes: Int
    }

    static func run(clips: [(audio: URL, truth: URL)], sweep: Bool) async {
        print("=== acoustic routing replay ===")

        var loaded: [Clip] = []
        for clip in clips {
            do {
                let samples = try AudioBufferBridge.loadMonoSamples(from: clip.audio)
                let truth = try JSONDecoder().decode(LanguageIDBench.Truth.self,
                                                     from: Data(contentsOf: clip.truth))
                loaded.append(Clip(
                    name: clip.audio.deletingPathExtension().lastPathComponent,
                    samples: samples,
                    spans: truth.spans.map {
                        ($0.language == "english" ? "english" : "hindustani", $0.start, $0.end)
                    }))
            } catch {
                print("could not load \(clip.audio.lastPathComponent): \(error)")
                return
            }
        }

        let store = WhisperModelStore.shared
        guard let model = await store.resolvedLanguageIDModel(preferring: LanguageIDModel.tiny.id),
              let url = await store.installedURL(for: model) else {
            print("no language-ID model installed")
            return
        }
        let identifier = AcousticLanguageIdentifier(model: model, modelURL: url)
        do { try await identifier.prepare() } catch {
            print("could not load \(model.id): \(error)")
            return
        }
        _ = try? await identifier.detailedIdentify(
            samples: Array(loaded[0].samples.prefix(16_000)), startMediaTime: 0)

        // Window geometry changes what the model is asked, so votes are cached
        // per geometry and the cheap hysteresis knobs are swept inside that.
        let geometries: [(window: Double, minimum: Double, hop: Double)] = [
            (1.5, 1.0, 0.25),
            (1.5, 1.0, 0.15),
        ]
        let hysteresisCandidates: [(votes: Int, voiced: Double, mass: Double, margin: Double)] = [
            (2, 1.05, 0.10, 0.50),
            (2, 1.05, 0.15, 0.50),
            (2, 1.05, 0.20, 0.50),
            (2, 1.05, 0.25, 0.50),
            (2, 1.05, 0.20, 0.60),
            (2, 1.05, 0.20, 0.70),
            (3, 1.05, 0.20, 0.50),
            (2, 1.30, 0.20, 0.50),
        ]

        for geometry in geometries where sweep {
            var cached: [String: [CachedVote]] = [:]
            for clip in loaded {
                cached[clip.name] = await votes(for: clip, identifier: identifier,
                                                geometry: geometry)
            }
            let inference = cached.values.flatMap { $0 }.map(\.inferenceSeconds).sorted()
            print(String(format: "\n=== window %.2fs (min %.2fs, hop %.2fs) — %d votes, inference p50 %.1f ms p95 %.1f ms ===",
                         geometry.window, geometry.minimum, geometry.hop,
                         inference.count,
                         percentile(inference, 0.5) * 1000,
                         percentile(inference, 0.95) * 1000))

            for candidate in hysteresisCandidates {
                var line = String(format: "  votes>=%d voiced>=%.2fs mass>=%.2f margin>=%.2f :",
                                  candidate.votes, candidate.voiced, candidate.mass, candidate.margin)
                var verdicts: [String] = []
                for clip in loaded {
                    let outcome = replay(cached[clip.name] ?? [], candidate: candidate)
                    verdicts.append(summary(for: clip, outcome: outcome))
                }
                line += "  " + verdicts.joined(separator: "   |   ")
                print(line)
            }
        }

        // The chosen setting, in full, so the numbers reported are traceable to
        // a specific run rather than to a table cell. Read from the shipping
        // defaults rather than restated, so this can never quietly disagree with
        // what the app actually does.
        print("\n=== detail for the shipping defaults ===")
        let shipping = LanguageIDWindower.Configuration()
        let defaults = LanguageRouter.Configuration()
        let chosen = (window: shipping.windowSeconds,
                      minimum: shipping.minimumWindowSeconds,
                      hop: shipping.hopSeconds)
        let chosenHysteresis = (votes: defaults.acousticVotesRequired,
                                voiced: defaults.acousticMinimumVoicedSeconds,
                                mass: defaults.acousticFamilyMassFloor,
                                margin: defaults.acousticMargin)
        print(String(format: "  window %.2fs (min %.2fs, hop %.2fs), votes>=%d, voiced>=%.2fs, mass>=%.2f, margin>=%.2f",
                     chosen.window, chosen.minimum, chosen.hop,
                     chosenHysteresis.votes, chosenHysteresis.voiced,
                     chosenHysteresis.mass, chosenHysteresis.margin))
        var inferenceAll: [Double] = []
        for clip in loaded {
            let cachedVotes = await votes(for: clip, identifier: identifier, geometry: chosen)
            inferenceAll.append(contentsOf: cachedVotes.map(\.inferenceSeconds))
            let outcome = replay(cachedVotes, candidate: chosenHysteresis)
            print("\n  \(clip.name): \(outcome.votes) votes, \(outcome.abstentions) abstained")
            for truth in clip.trueSwitchTimes {
                print(String(format: "    truth: switch to %-11@ spliced at %.2fs, first audible at %.2fs",
                             truth.to, truth.at, truth.audibleAt))
            }
            for change in outcome.switches {
                let nearest = clip.trueSwitchTimes
                    .filter { $0.to == change.to && $0.at <= change.committedAt + 0.01 }
                    .max { $0.at < $1.at }
                let detail = nearest.map {
                    String(format: "  [%.2fs after the splice, %.2fs after first audible speech]",
                           change.committedAt - $0.at, change.committedAt - $0.audibleAt)
                } ?? "  [no matching truth]"
                print(String(format: "    committed %@ -> %@ at %.2fs (challenger from %.2fs, %.2fs of voiced speech)%@",
                             change.from, change.to, change.committedAt,
                             change.challengerStart, change.speechToCommit, detail))
            }
            if outcome.switches.isEmpty { print("    committed no switches") }
        }

        inferenceAll.sort()
        print(String(format: "\n  language-ID inference over %d windows: p50 %.1f ms  p95 %.1f ms  max %.1f ms",
                     inferenceAll.count,
                     percentile(inferenceAll, 0.5) * 1000,
                     percentile(inferenceAll, 0.95) * 1000,
                     (inferenceAll.last ?? 0) * 1000))
        await identifier.teardown()
    }

    private static func summary(for clip: Clip, outcome: Outcome) -> String {
        let expected = clip.trueSwitchTimes.count
        var lags: [Double] = []
        var audibleLags: [Double] = []
        for change in outcome.switches {
            guard let truth = clip.trueSwitchTimes
                .filter({ $0.to == change.to && $0.at <= change.committedAt + 0.01 })
                .max(by: { $0.at < $1.at }) else { continue }
            lags.append(change.committedAt - truth.at)
            audibleLags.append(change.committedAt - truth.audibleAt)
        }
        let median = lags.isEmpty ? 0 : percentile(lags.sorted(), 0.5)
        let worst = lags.max() ?? 0
        let audibleWorst = audibleLags.max() ?? 0
        return String(format: "%@ %d/%d, splice med %.2f max %.2f, audible max %.2f",
                      clip.name, outcome.switches.count, expected, median, worst, audibleWorst)
    }

    private static func votes(for clip: Clip,
                              identifier: AcousticLanguageIdentifier,
                              geometry: (window: Double, minimum: Double, hop: Double)) async -> [CachedVote] {
        var configuration = LanguageIDWindower.Configuration()
        configuration.windowSeconds = geometry.window
        configuration.minimumWindowSeconds = geometry.minimum
        configuration.hopSeconds = geometry.hop
        let windower = LanguageIDWindower(configuration: configuration)

        var cached: [CachedVote] = []
        // 0.5 s blocks, matching what the live feed hands over, so the replay
        // sees the same window boundaries the app will.
        let block = 8_000
        var offset = 0
        while offset < clip.samples.count {
            let end = min(offset + block, clip.samples.count)
            let chunk = Array(clip.samples[offset..<end])
            let startMediaTime = Double(offset) / 16_000
            offset = end
            for window in windower.append(chunk, startMediaTime: startMediaTime) {
                guard let detail = try? await identifier.detailedIdentify(
                    samples: window.samples, startMediaTime: window.startMediaTime) else { continue }
                cached.append(CachedVote(
                    vote: LanguageRouter.AcousticVote(
                        windowStartMediaTime: window.startMediaTime,
                        windowEndMediaTime: window.endMediaTime,
                        englishProbability: detail.verdict.englishProbability,
                        familyMass: detail.verdict.familyMass,
                        englishMass: detail.verdict.englishMass,
                        voicedSeconds: window.voicedSeconds,
                        cumulativeVoicedSeconds: window.cumulativeVoicedSeconds),
                    inferenceSeconds: detail.verdict.inferenceSeconds,
                    onset: window.speechOnsetMediaTime))
            }
        }
        return cached
    }

    private static func replay(_ cached: [CachedVote],
                               candidate: (votes: Int, voiced: Double,
                                           mass: Double, margin: Double)) -> Outcome {
        var configuration = LanguageRouter.Configuration()
        configuration.usesAcousticRouting = true
        configuration.acousticVotesRequired = candidate.votes
        configuration.acousticMinimumVoicedSeconds = candidate.voiced
        configuration.acousticFamilyMassFloor = candidate.mass
        configuration.acousticMargin = candidate.margin
        var router = LanguageRouter(configuration: configuration, lexicon: .fallback)

        var switches: [(from: String, to: String, challengerStart: Double,
                        committedAt: Double, speechToCommit: Double)] = []
        var abstentions = 0
        var previousOnset: Double?
        for entry in cached {
            // A new utterance ends any challenge that was still open, exactly
            // as the live path does.
            if let previous = previousOnset, entry.onset > previous + 1e-6 {
                router.endAcousticUtterance()
            }
            previousOnset = entry.onset
            let from = router.committedLanguage.displayName
            let decision = router.observe(entry.vote)
            if decision.isAbstention { abstentions += 1 }
            guard decision.didCommitSwitch else { continue }
            switches.append((from: from,
                             to: decision.observedFamily.rawValue,
                             challengerStart: decision.challengerStartMediaTime ?? 0,
                             committedAt: entry.vote.windowEndMediaTime,
                             speechToCommit: decision.challengerVoicedSeconds))
        }
        return Outcome(switches: switches, abstentions: abstentions, votes: cached.count)
    }

    static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * fraction).rounded())))
        return sorted[index]
    }
}
