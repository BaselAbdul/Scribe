import FluidAudio
import Foundation
import IndicSpeech
import ScribeCore
import ScribeTranscribe

/// The models, loaded once however many recordings are read.
struct Engines {
    var separator: PeopleStage
    var whisper: WhisperListener
    var indic: IndicListener
    var detector: AcousticLanguageIdentifier
    var script: ScriptPreference

    static func load(from models: URL) async throws -> Engines {
        let (vocabulary, script) = await preferences()
        let store = WhisperModelStore(directory: models)
        guard let model = await store.resolvedModel(preferring: "large-v3-turbo-q8_0"),
              let modelURL = await store.installedURL(for: model),
              let detectorModel = await store.resolvedLanguageIDModel(preferring: "lid-tiny"),
              let detectorURL = await store.installedURL(for: detectorModel) else {
            throw DeepFailure(message: "The transcription models are not downloaded yet. Open Settings, then Transcription.")
        }
        let engine = WhisperEngine(model: model, modelURL: modelURL)
        let detector = AcousticLanguageIdentifier(model: detectorModel, modelURL: detectorURL)
        async let separator = PeopleStage(models: models)
        async let indic = IndicConformerEngine(modelDirectory: models.appendingPathComponent("deep/indic"))
        try await engine.prepare(languages: [])
        try await detector.prepare()
        return Engines(separator: try await separator,
                       whisper: WhisperListener(engine: engine, vocabulary: vocabulary),
                       indic: IndicListener(engine: try await indic), detector: detector, script: script)
    }

    @MainActor
    private static func preferences() -> (Vocabulary, ScriptPreference) {
        // The app's own settings, read and never written.
        let settings = Settings(defaults: UserDefaults(suiteName: "com.scribe.app") ?? .standard)
        return (settings.vocabulary, settings.scriptPreference)
    }
}

/// One recording, start to finish.
struct DeepPass {
    let session: Session
    let folder: URL
    let models: URL
    let engines: Engines
    /// Recognise only this stretch. People are still told apart over the whole
    /// recording, because that is what makes them recognisable.
    var focus: ClosedRange<TimeInterval>?
    /// Whether the user asked for voices to be recognised. Otherwise how anybody sounds
    /// is not worked out at all.
    var keepsVoices = false
    let report: @Sendable (_ stage: String, _ fraction: Double) -> Void

    /// Everything up to recognising, which does not depend on how that is done.
    struct Prepared {
        var pieces: [(piece: PlannedUtterance, samples: [Float])]
        var people: [SessionPerson]
        var spans: [[SpeechSpan]]
        var seconds: [String: Double]
        var voices: [String: [Float]]?
    }

    func run() async throws -> DeepResult {
        try await finish(try await prepare(), with: engines)
    }

    func prepare() async throws -> Prepared {
        var seconds: [String: Double] = [:]
        var clock = Date()
        func lap(_ stage: String) { seconds[stage] = Date().timeIntervalSince(clock); clock = Date() }

        report("reading", 0)
        var tracks = try Tracks.load(session, from: folder)
        lap("reading")

        var echoRemoved = false
        if let microphone = tracks.microphone, let call = tracks.call {
            report("echo", 0)
            let outcome = try await EchoStage.run(microphone: microphone, call: call, models: models)
            tracks.microphone = outcome.microphone
            echoRemoved = outcome.removed
            note("echo: \(outcome.note)")
            lap("echo")
        }

        report("people", 0)
        let separator = engines.separator
        let near = try await tracks.microphone.asyncMap { try await separator.voices(in: $0, source: .microphone) } ?? []
        report("people", 0.5)
        let far = try await tracks.call.asyncMap { try await separator.voices(in: $0, source: .systemAudio) } ?? []
        let mix = try await tracks.mixed.asyncMap { try await separator.voices(in: $0, source: .mixed) } ?? []
        let (people, found) = PeopleMapper.map(microphone: near, call: far, mixed: mix)
        let turns = PeopleMapper.settled(found)
        note("people: \(people.count), turns: \(found.count), settled to \(turns.count)")
        lap("people")

        // Cut each track on its own, so that two people talking at once are two
        // pieces rather than one muddle.
        var pieces: [(piece: PlannedUtterance, samples: [Float])] = []
        var spans: [[SpeechSpan]] = []
        let callLoudness = tracks.call.map(Tracks.loudness) ?? []
        for (source, samples) in [(AudioSource.microphone, tracks.microphone), (.systemAudio, tracks.call),
                                  (.mixed, tracks.mixed)] {
            guard let samples else { continue }
            let loudness = Tracks.loudness(samples)
            let plan = UtterancePlan.make(turns: turns.filter { $0.source == source }, loudness: loudness,
                                          hop: Tracks.hop, duration: session.duration, source: source)
            var cut = plan.utterances
            if source == .microphone, echoRemoved {
                cut = UtterancePlan.droppingResidue(cut, level: {
                    let part = Self.part(of: loudness, during: $0).sorted()
                    return part.isEmpty ? -100 : part[part.count * 9 / 10]
                }, callShare: {
                    let part = Self.part(of: callLoudness, during: $0)
                    return part.isEmpty ? 0 : Double(part.filter { $0 > -50 }.count) / Double(part.count)
                })
                note("echo traces dropped: \(plan.utterances.count - cut.count)")
            }
            if let focus { cut.removeAll { $0.end < focus.lowerBound || $0.start > focus.upperBound } }
            var languages: [LanguageRouter.Family?] = []
            for piece in cut {
                languages.append(await family(of: Tracks.slice(samples, piece.start...piece.end)))
            }
            pieces += UtterancePlan.joiningThoughts(cut, languages: languages)
                .map { ($0, Tracks.slice(samples, $0.audioRange(within: session.duration))) }
            spans.append(plan.spans)
        }
        if let focus {
            // Trimmed to the stretch, not merely chosen by it. A line that runs past
            // the end would bring words with it that are not in the stretch.
            pieces = pieces.compactMap { entry in
                var (piece, samples) = entry
                let audio = piece.audioRange(within: session.duration)
                piece.start = max(piece.start, focus.lowerBound)
                piece.end = min(piece.end, focus.upperBound)
                guard piece.end - piece.start >= 0.3 else { return nil }
                samples = Tracks.slice(samples, (piece.start - audio.lowerBound)...(piece.end - audio.lowerBound))
                return (piece, samples)
            }
        }
        tracks = Tracks(duration: session.duration)   // several hundred megabytes an hour
        pieces.sort { ($0.piece.start, $0.piece.end) < ($1.piece.start, $1.piece.end) }
        note("pieces: \(pieces.count), \(Int(pieces.reduce(0) { $0 + $1.piece.end - $1.piece.start }))s of speech")
        lap("cutting")
        return Prepared(pieces: pieces, people: people, spans: spans, seconds: seconds, voices: keepsVoices ? VoiceBook.prints(of: found) : nil)
    }

    func finish(_ prepared: Prepared, with engines: Engines) async throws -> DeepResult {
        var (spans, seconds) = (prepared.spans, prepared.seconds)
        let people = prepared.people, clock = Date()
        let (segments, failed) = try await recognise(prepared.pieces, with: engines)
        seconds["recognising"] = Date().timeIntervalSince(clock)
        for piece in failed {
            spans.append([SpeechSpan(start: piece.start, end: piece.end, kind: .failed)])
        }
        let once = PeopleMapper.droppingRepeats(from: segments)
        let kept = PeopleMapper.droppingEchoes(from: once)
        note("lines: \(kept.count), repeats dropped: \(segments.count - once.count), "
             + "echoes dropped: \(once.count - kept.count), unreadable: \(failed.count)")
        let speaking = Set(kept.compactMap(\.speakerID))
        let marks = Dictionary(grouping: kept, by: \.certainty).mapValues(\.count)
        note("sure \(marks[.sure] ?? 0), likely \(marks[.likely] ?? 0), unclear \(marks[.unclear] ?? 0); "
             + "English \(kept.filter { $0.language == .english }.count)")
        return DeepResult(sessionID: session.id, segments: kept, people: people.filter { speaking.contains($0.id) },
                          spans: SpeechSpan.combine(spans, duration: session.duration), stageSeconds: seconds,
                          voices: prepared.voices?.filter { speaking.contains($0.key) })
    }

    // MARK: Recognising

    private func recognise(_ pieces: [(piece: PlannedUtterance, samples: [Float])], with engines: Engines) async throws
    -> (segments: [TranscriptSegment], failed: [PlannedUtterance]) {
        // IndicConformer first. It gets through an hour in seconds, and knowing what
        // it heard decides how much work whisper has to do.
        let utterances = pieces.map { Utterance(samples: $0.samples, startMediaTime: $0.piece.start, source: $0.piece.source) }
        let others = await hear(utterances, with: engines.indic)
        var first: [[Witness]] = []
        var asked = 0
        var times: [(speech: Double, took: Double)] = []
        let began = Date()
        for (index, utterance) in utterances.enumerated() {
            report("recognising", Double(index) / Double(max(1, utterances.count)))
            var heard: [Witness] = []
            for language in await languages(of: utterance, by: engines) {
                // The second language is only a question while the first is in doubt.
                if let first = heard.first, isBacked(first, by: others[index] + liveText(during: pieces[index].piece)) { break }
                asked += 1
                let started = Date()
                if let witness = try? await engines.whisper.listen(utterance, as: language) { heard.append(witness) }
                times.append((utterance.duration, Date().timeIntervalSince(started)))
            }
            first.append(heard)
        }
        let whispered = Date().timeIntervalSince(began)
        note(String(format: "whisper: %d readings of %d pieces in %.1fs", asked, utterances.count, whispered))
        let sorted = times.map(\.took).sorted()
        if !sorted.isEmpty {
            note(String(format: "one reading: usual %.2fs, slow %.2fs, slowest %.2fs; slowest tenth took %.0f%% of the time",
                        sorted[sorted.count / 2], sorted[sorted.count * 9 / 10], sorted[sorted.count - 1],
                        100 * sorted.suffix(max(1, sorted.count / 10)).reduce(0, +) / sorted.reduce(0, +)))
        }

        var segments: [TranscriptSegment] = [], failed: [PlannedUtterance] = []
        for (index, entry) in pieces.enumerated() {
            let piece = entry.piece
            let live = liveText(during: piece)
            guard let chosen = WitnessChooser.choose(first[index] + others[index] + live,
                                                     preference: ["whisper", "indic", "apple"]),
                  // Nobody was speaking, as far as anyone could tell, and nothing
                  // agrees with what was heard. Recognisers invent words for noise.
                  piece.speakerID != nil || chosen.certainty != .unclear else {
                failed.append(piece)
                continue
            }
            let language = chosen.witness.language == .english ? .english
                : chosen.witness.language == .hindi ? TranscriptLanguage.hindi : engines.script.fallbackLanguage
            segments.append(TranscriptSegment(
                text: chosen.witness.text, startMediaTime: piece.start, endMediaTime: piece.end,
                localeIdentifier: language.localeIdentifier, confidence: chosen.witness.confidence,
                source: piece.source, engineIdentifier: "deep.\(chosen.witness.engine)",
                speakerID: piece.speakerID, certainty: chosen.certainty,
                alternatives: chosen.alternatives.isEmpty ? nil : chosen.alternatives))
        }
        return (segments, failed)
    }

    /// Whether somebody else heard nearly the same thing. Asked for more closely than
    /// when deciding how sure to look, because here a yes means not looking again.
    private func isBacked(_ reading: Witness, by others: [Witness]) -> Bool {
        let sound = SoundSkeleton.make(reading.text)
        return (reading.confidence ?? 0) >= 0.6 && sound.count >= SoundSkeleton.minimumLength
            && others.contains { SoundSkeleton.similarity(sound, SoundSkeleton.make($0.text)) >= 0.7 }
    }

    private func hear(_ utterances: [Utterance], with indic: IndicListener) async -> [[Witness]] {
        var all: [[Witness]] = []
        for utterance in utterances {
            var heard: [Witness] = []
            for language in [TranscriptLanguage.urdu, .hindi] {
                if let witness = try? await indic.listen(utterance, as: language) { heard.append(witness) }
            }
            all.append(heard)
        }
        return all
    }

    private static func part(of loudness: [Float], during piece: PlannedUtterance) -> ArraySlice<Float> {
        let from = min(loudness.count, Int(piece.start / Tracks.hop)), to = min(loudness.count, Int(piece.end / Tracks.hop))
        return loudness[from..<max(from, to)]
    }

    private func family(of samples: [Float]) async -> LanguageRouter.Family? {
        // Under a second is a guess, and a wrong guess would break a sentence.
        guard Double(samples.count) >= Tracks.rate,
              let verdict = try? await engines.detector.identify(samples: samples, startMediaTime: 0),
              verdict.familyMass >= 0.3 else { return nil }
        return verdict.englishProbability >= 0.7 ? .english : verdict.englishProbability <= 0.3 ? .hindustani : nil
    }

    /// Which languages to ask for, likeliest first. Both, unless the detector is sure.
    ///
    /// The small detector takes English with an accent for Urdu, so it is believed only when
    /// it is certain of English. The thresholds are those of `WhisperReader`.
    private func languages(of utterance: Utterance, by engines: Engines) async -> [TranscriptLanguage] {
        if let small = try? await engines.detector.identify(samples: utterance.samples, startMediaTime: 0), small.englishProbability >= 0.95, small.familyMass >= 0.8 { return [.english] }
        guard let odds = try? await engines.whisper.engine.languageOdds(utterance.samples), odds.english + odds.hindustani >= 0.3 else { return [.english, .urdu] }
        let english = odds.english / (odds.english + odds.hindustani)
        if english >= 0.95 { return [.english] }
        if english <= 0.3 { return [.urdu] }
        let likelier: [TranscriptLanguage] = english >= 0.7 ? [.english, .urdu] : [.urdu, .english]
        return utterance.isShort ? [likelier[0]] : likelier
    }

    /// What Apple's recogniser heard live. It listened to everybody at once, so it
    /// can support a reading and is never preferred to one.
    private func liveText(during piece: PlannedUtterance) -> [Witness] {
        let lines = session.transcript.filter {
            $0.engineIdentifier?.hasPrefix("apple") == true
                && (piece.start...piece.end).contains(($0.startMediaTime + $0.endMediaTime) / 2)
        }
        guard !lines.isEmpty else { return [] }
        let sure = lines.compactMap(\.confidence)
        return [Witness(engine: "apple", language: .english, text: lines.map(\.text).joined(separator: " "),
                        confidence: sure.isEmpty ? nil : sure.reduce(0, +) / Double(sure.count))]
    }
}

extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let self else { return nil }
        return try await transform(self)
    }
}

/// Counts and timings only. What was said never goes to a log.
func note(_ message: String) {
    FileHandle.standardError.write(Data("scribe-deep: \(message)\n".utf8))
}

/// Stops this program when the one that started it goes away.
///
/// If Scribe is killed there is nobody left to tell this to stop, and it would sit
/// on the GPU for minutes on behalf of nobody.
///
/// Here rather than in `main.swift`, where everything belongs to the main actor
/// and a timer firing anywhere else is a trap.
func exitWithParent() {
    let parent = getppid()
    Thread.detachNewThread {
        while getppid() == parent { Thread.sleep(forTimeInterval: 1) }
        _exit(1)
    }
}
