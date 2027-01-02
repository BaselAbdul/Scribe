import FluidAudio
import Foundation
import IndicSpeech
import ScribeCore
import ScribeTranscribe

/// The models, each here only while it is needed.
///
/// Together they take more memory than a Mac with 8 or 16 GB has to spare beside a
/// meeting, and no two of them are needed at the same moment.
actor Engines {
    nonisolated let models: URL
    nonisolated let script: ScriptPreference
    /// The user's own words, as they write them, and those they have put right before.
    nonisolated let names: [String], learned: [String]
    private let vocabulary: Vocabulary
    private let whisperModel: (model: WhisperModel, url: URL)
    private let detectorModel: (model: LanguageIDModel, url: URL)

    private var separator: PeopleStage?
    private var indic: IndicListener?
    private var ear: MixedListener?
    private var whisper: WhisperListener?
    private var detector: AcousticLanguageIdentifier?

    /// - Throws: when something that cannot be done without is not there.
    init(models: URL) async throws {
        let (vocabulary, script, learned) = await Self.preferences()
        let store = WhisperModelStore(directory: models)
        guard let model = await store.resolvedModel(preferring: "large-v3-turbo-q8_0"), let modelURL = await store.installedURL(for: model),
              let small = await store.resolvedLanguageIDModel(preferring: "lid-tiny"), let smallURL = await store.installedURL(for: small) else {
            throw DeepFailure(message: "The transcription models are not downloaded yet. Open Settings, then Transcription.")
        }
        (self.models, self.vocabulary, self.script, whisperModel, detectorModel) = (models, vocabulary, script, (model, modelURL), (small, smallURL))
        names = vocabulary.terms.filter { $0.language == .english }.map(\.text)
        self.learned = learned
    }

    func people() async throws -> PeopleStage {
        if let separator { return separator }
        let new = try await PeopleStage(models: models)
        separator = new
        return new
    }

    func second() async throws -> IndicListener {
        if let indic { return indic }
        let new = IndicListener(engine: try await IndicConformerEngine(modelDirectory: models.appendingPathComponent("deep/indic")))
        indic = new
        return new
    }

    /// `nil` on a Mac that does not have it.
    func mixed() async throws -> MixedListener? {
        if let ear { return ear }
        guard let file = MixedListener.installed(in: models) else { return nil }
        ear = try await MixedListener(modelURL: file)
        return ear
    }

    func whispering() async throws -> WhisperListener {
        if let whisper { return whisper }
        let engine = WhisperEngine(model: whisperModel.model, modelURL: whisperModel.url)
        try await engine.prepare(languages: [])
        let new = WhisperListener(engine: engine, vocabulary: vocabulary)
        whisper = new
        return new
    }

    func language() async throws -> AcousticLanguageIdentifier {
        if let detector { return detector }
        let new = AcousticLanguageIdentifier(model: detectorModel.model, modelURL: detectorModel.url)
        try await new.prepare()
        detector = new
        return new
    }

    enum Kind { case people, second, mixed, whisper }
    func release(_ kind: Kind) async {
        switch kind {
        case .people: separator = nil
        case .second: indic = nil
        case .mixed:
            await ear?.close()
            ear = nil
        case .whisper:
            await whisper?.engine.teardown()
            whisper = nil
        }
    }

    @MainActor
    private static func preferences() -> (Vocabulary, ScriptPreference, learned: [String]) {
        // The app's own settings, read and never written.
        let settings = Settings(defaults: UserDefaults(suiteName: "com.scribe.app") ?? .standard)
        return (settings.vocabulary, settings.scriptPreference, settings.learnedWords)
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
    /// For measuring: everybody is asked about everything, and it is written here.
    var everything: URL?
    /// How likely the new ear thought its own words for each piece.
    private final class Odds: @unchecked Sendable { var of: [Int: Double] = [:] }
    private let odds = Odds()

    /// Everything up to recognising, which does not depend on how that is done.
    struct Prepared {
        var pieces: [(piece: PlannedUtterance, samples: [Float])]
        var people: [SessionPerson]
        var spans: [[SpeechSpan]]
        var seconds: [String: Double]
        var voices: [String: [Float]]?
        /// How much of the speech is in English, Urdu or Hindi.
        var ours = 1.0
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
        let separator = try await engines.people()
        let near = try await tracks.microphone.asyncMap { try await separator.voices(in: $0, source: .microphone) } ?? []
        report("people", 0.5)
        let far = try await tracks.call.asyncMap { try await separator.voices(in: $0, source: .systemAudio) } ?? []
        let mix = try await tracks.mixed.asyncMap { try await separator.voices(in: $0, source: .mixed) } ?? []
        let (people, found) = PeopleMapper.map(microphone: near, call: far, mixed: mix)
        let turns = PeopleMapper.settled(found)
        note("people: \(people.count), turns: \(found.count), settled to \(turns.count)")
        await engines.release(.people)
        lap("people")

        // Cut each track on its own, so that two people talking at once are two
        // pieces rather than one muddle.
        var pieces: [(piece: PlannedUtterance, samples: [Float])] = []
        var spans: [[SpeechSpan]] = []
        var known: [Double] = []
        let detector = try await engines.language()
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
                let (family, mass) = await family(of: Tracks.slice(samples, piece.start...piece.end), by: detector)
                languages.append(family)
                if let mass { known.append(mass) }
            }
            pieces += UtterancePlan.joiningThoughts(cut, languages: languages).map { UtterancePlan.tightened($0, loudness: loudness, hop: Tracks.hop) }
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
        let ours = known.isEmpty ? 1 : known.sorted()[known.count / 2]
        note(String(format: "in English, Urdu or Hindi: %.2f", ours))
        lap("cutting")
        return Prepared(pieces: pieces, people: people, spans: spans, seconds: seconds, voices: keepsVoices ? VoiceBook.prints(of: found) : nil, ours: ours)
    }

    func finish(_ prepared: Prepared, with engines: Engines) async throws -> DeepResult {
        var (spans, seconds) = (prepared.spans, prepared.seconds)
        let people = prepared.people, clock = Date()
        let (segments, failed) = try await recognise(prepared, with: engines)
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

    private func recognise(_ prepared: Prepared, with engines: Engines) async throws -> (segments: [TranscriptSegment], failed: [PlannedUtterance]) {
        let pieces = prepared.pieces
        // IndicConformer first. It gets through an hour in seconds, and what it heard is what
        // everything else is held against.
        let utterances = pieces.map { Utterance(samples: $0.samples, startMediaTime: $0.piece.start, source: $0.piece.source) }
        report("recognising", 0)
        let others = await hear(utterances, with: try await engines.second())
        await engines.release(.second)

        let expected = ExpectedWords.gather(corrections: engines.learned, vocabulary: engines.names, attendees: (session.people ?? []).compactMap(\.name) + (session.invited ?? []),
                                            screen: (session.screenText ?? []).map(\.text))
        note("words expected: \(expected.terms.count)")
        // Then the ear for sentences in two languages. Another language would come out of it
        // as Hindi, so such a meeting goes to Whisper, which knows a hundred.
        var first: [[Witness]]
        let detector = try await engines.language()
        var sounds: [LanguageRouter.Family?] = []
        for entry in pieces { sounds.append(await family(of: entry.samples, by: detector).0) }
        if prepared.ours >= 0.3, let ear = try await engines.mixed() {
            first = try await listen(pieces, sounds: sounds, expecting: expected, with: ear)
            await engines.release(.mixed)
            try await settle(&first, others: others, pieces: pieces, sounds: sounds, with: engines)
        } else {
            first = try await ask(utterances, others: others, pieces: pieces, by: try await engines.whispering(), and: try await engines.language())
        }
        if let everything { try await writeEverything(to: everything, pieces, utterances, packed: first, others, engines) }
        await engines.release(.whisper)

        var segments: [TranscriptSegment] = [], failed: [PlannedUtterance] = []
        for (index, entry) in pieces.enumerated() {
            let piece = entry.piece, all = first[index] + others[index] + liveText(during: piece)
            guard let chosen = WitnessChooser.choose(all, preference: ["tara", "whisper", "indic", "apple"]),
                  // Recognisers invent words for noise, and the best of them invents whole
                  // sentences. Where a voice was found, somebody else has to have heard
                  // something too. Where none was, they have to have heard the same.
                  piece.speakerID == nil ? chosen.isBacked : all.contains(where: { $0.engine != chosen.witness.engine && !$0.text.isEmpty }) else {
                failed.append(piece)
                continue
            }
            let (text, heard) = written(chosen.witness, beside: all, script: engines.script, names: expected.terms)
            let language: TranscriptLanguage = chosen.witness.language == .english ? .english : engines.script.fallbackLanguage
            segments.append(TranscriptSegment(
                text: text, startMediaTime: piece.start, endMediaTime: piece.end,
                localeIdentifier: language.localeIdentifier, confidence: chosen.witness.confidence,
                source: piece.source, engineIdentifier: "deep.\(chosen.witness.engine)",
                speakerID: piece.speakerID, certainty: chosen.certainty,
                alternatives: chosen.alternatives.isEmpty ? nil : chosen.alternatives, heard: heard))
        }
        return (segments, failed)
    }

    private func writeEverything(to file: URL, _ pieces: [(piece: PlannedUtterance, samples: [Float])], _ utterances: [Utterance], packed: [[Witness]], _ others: [[Witness]], _ engines: Engines) async throws {
        var rows: [[String: Any]] = []
        let whisper = try await engines.whispering()
        for (index, entry) in pieces.enumerated() {
            var row: [String: Any] = ["start": entry.piece.start, "end": entry.piece.end, "speaker": entry.piece.speakerID ?? "", "source": entry.piece.source.rawValue]
            row["tara"] = packed[index].first { $0.engine == "tara" }?.text ?? ""
            row["tara-p"] = odds.of[index] ?? 0
            let heard = await family(of: entry.samples, by: try await engines.language())
            row["language"] = "\(heard.0.map { "\($0)" } ?? "unsure") \(heard.mass ?? 0)"
            for (name, language) in [("indic-ur", TranscriptLanguage.urdu), ("indic-hi", .hindi)] {
                let one = others[index].first { $0.language == language }
                row[name] = one?.text ?? ""
                row[name + "-p"] = one?.confidence ?? 0
            }
            for (name, language) in [("turbo-en", TranscriptLanguage.english), ("turbo-ur", .urdu)] {
                let one = try? await whisper.listen(utterances[index], as: language)
                row[name] = one?.text ?? ""
                row[name + "-p"] = one?.confidence ?? 0
            }
            rows.append(row)
        }
        await engines.release(.whisper)
        if let ear = try await engines.mixed() {
            for index in rows.indices { rows[index]["alone"] = try await ear.hear(pieces[index].samples).text }
            await engines.release(.mixed)
        }
        try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(to: file)
    }

    /// A reading as it goes on the page: in the letters the user reads, and in sentences.
    private func written(_ reading: Witness, beside all: [Witness], script: ScriptPreference, names: [String]) -> (text: String, heard: String?) {
        // Whisper writes its own, and has done so all along.
        guard reading.engine != "whisper" else { return (reading.text, nil) }
        let whisper = (all.first { $0.engine == "whisper" } ?? all.first { $0.engine == "apple" })?.text ?? "", second = all.first { $0.engine == "indic" && $0.language == .urdu }?.text ?? ""
        let letters = script.fallbackLanguage == .urdu ? UrduLetters.write(reading.text, like: [second, whisper]).text : reading.text
        return (Sentences.tidy(letters, like: whisper, names: names), letters == reading.text ? nil : reading.text)
    }

    /// One reading of everything, in windows that are as full as they can be.
    private func listen(_ pieces: [(piece: PlannedUtterance, samples: [Float])], sounds: [LanguageRouter.Family?], expecting expected: ExpectedWords, with ear: MixedListener) async throws -> [[Witness]] {
        let began = Date(), marker = SpokenMarker.make()
        var out = [[Witness]](repeating: [], count: pieces.count), loops = 0, done = 0
        func keep(_ heard: Heard, for index: Int) {
            done += 1
            guard !heard.words.isEmpty else { return }
            guard !heard.wasLooping, !SpeechLoop.isStuck(heard.text) else { loops += 1; return }
            let letters = heard.text.unicodeScalars.filter(\.properties.isAlphabetic), roman = letters.count { $0.value < 0x250 }
            odds.of[index] = heard.words.reduce(0) { $0 + $1.probability } / Double(heard.words.count)
            out[index].append(Witness(engine: "tara", language: Double(roman) >= 0.7 * Double(letters.count) ? .english : .hindi, text: heard.text, confidence: nil))
        }
        let english = pieces.indices.filter { sounds[$0] == .english }, other = pieces.indices.filter { sounds[$0] != .english }
        var count = Windowed()
        for (group, markers) in [(english, [marker.english, marker.hindi]), (other, [marker.hindi, marker.english])] {
            try await inWindows(group, of: pieces, markers: markers.compactMap(\.self), count: &count) { try await ear.hear($0, expecting: expected) } keep: { heard, index in
                keep(heard, for: index)
                report("recognising", 0.05 + 0.5 * Double(done) / Double(pieces.count))
            }
        }
        // Of several pieces heard at once, the ear sometimes leaves some out. By themselves it
        // hears them. Where no voice was found, there is nothing to have swallowed.
        let swallowed = pieces.indices.filter { out[$0].isEmpty && pieces[$0].piece.speakerID != nil && Double(pieces[$0].samples.count) >= 0.8 * Tracks.rate }
        for index in swallowed {
            try Task.checkCancellation()
            keep(try await ear.hear(pieces[index].samples, expecting: expected), for: index)
        }
        note(String(format: "the new ear: %d pieces in %.1fs. %d windows cut, %d asked again, %d pieces by themselves, %d swallowed, %d loops", pieces.count, Date().timeIntervalSince(began), count.cut, count.again, count.alone, swallowed.count, loops))
        return out
    }

    private struct Windowed { var cut = 0, again = 0, alone = 0 }

    /// Listens to some of the pieces, as many at once as fit.
    private func inWindows(_ group: [Int], of pieces: [(piece: PlannedUtterance, samples: [Float])], markers: [[Float]], count: inout Windowed,
                           hear: ([Float]) async throws -> Heard, keep: (Heard, Int) -> Void) async throws {
        let longest = Double(markers.map(\.count).max() ?? 0) / Tracks.rate
        var waiting = WindowPacker.pack(group.map { Double(pieces[$0].samples.count) / Tracks.rate }, marker: longest, limit: markers.isEmpty ? 0 : 27).map { $0.map { group[$0] } }
        waiting.reverse()
        // Some voices and some models swallow the marker. Then asking is wasted, and it is
        // noticed after a few times.
        var tried = 0, cut = 0
        while let window = waiting.popLast() {
            try Task.checkCancellation()
            if window.count > 1, tried < 6 || cut * 5 >= tried * 2 {
                tried += 1
                let heard = try await hear(WindowPacker.sound(of: window.map { pieces[$0].samples }, marker: markers[count.again % markers.count]))
                if !heard.wasLooping, let back = WindowPacker.cut(heard, into: window.count) {
                    cut += 1
                    count.cut += 1
                    for (index, words) in zip(window, back) { keep(Heard(words: words), index) }
                    continue
                }
                // Half as many have half as many markers to lose. The next one is asked with
                // the other voice.
                count.again += 1
                if window.count > 3 { waiting.append(Array(window[(window.count / 2)...])); waiting.append(Array(window[..<(window.count / 2)])); continue }
            }
            count.alone += window.count
            for index in window { keep(try await hear(pieces[index].samples), index) }
        }
    }

    /// Asks Whisper wherever the first two do not agree, and lets the three settle it word by
    /// word.
    private func settle(_ first: inout [[Witness]], others: [[Witness]], pieces: [(piece: PlannedUtterance, samples: [Float])], sounds: [LanguageRouter.Family?], with engines: Engines) async throws {
        let whisper = try await engines.whispering()
        let began = Date(), letters = engines.script.fallbackLanguage, second = others.map { $0.first { $0.language == letters } }
        let disputed = pieces.indices.filter { index in
            guard let reading = first[index].first else { return true }
            // IndicConformer writes English by ear, so about English it cannot be asked. Apple's
            // recogniser, which wrote the live text, can.
            if reading.language == .english, let live = liveText(during: pieces[index].piece).first {
                let sound = SoundSkeleton.make(reading.text)
                if sound.count >= SoundSkeleton.minimumLength, SoundSkeleton.similarity(sound, SoundSkeleton.make(live.text)) >= 0.85 { return false }
            }
            guard reading.language != .english, let other = second[index] else { return true }
            return WordVote.isDisputed(reading.text, by: other.text)
        }
        var changed = 0, done = 0, count = Windowed(), all = first
        func keep(_ text: String, _ language: TranscriptLanguage, _ confidence: Double?, _ index: Int) {
            done += 1
            report("recognising", 0.55 + 0.45 * Double(done) / Double(disputed.count))
            guard !text.isEmpty, !SpeechLoop.isStuck(text) else { return }
            if let reading = all[index].first, let other = second[index] {
                let voted = WordVote.settle(reading.text, other.text, text)
                if voted != reading.text { changed += 1; all[index][0].text = voted }
            }
            all[index].append(Witness(engine: "whisper", language: language, text: text, confidence: confidence))
        }
        let marker = SpokenMarker.make()
        for language in [TranscriptLanguage.english, .urdu] {
            let group = disputed.filter { Referee.languages(reading: first[$0].first?.language, sound: sounds[$0]).contains(language) }
            var sure: Double?
            try await inWindows(group, of: pieces, markers: [language == .english ? marker.english : marker.hindi].compactMap(\.self), count: &count) { sound in
                let witness = try? await whisper.listen(Utterance(samples: sound, startMediaTime: 0, source: .mixed), as: language, isSecond: sound.count < Int(8 * Tracks.rate))
                sure = witness?.confidence
                return Heard(words: (witness?.text ?? "").split(whereSeparator: \.isWhitespace).map { HeardWord(text: String($0), probability: 0) })
            } keep: { heard, index in keep(heard.text, language, sure, index) }
        }
        first = all
        note(String(format: "whisper was asked about %d of %d pieces, in %.1fs. %d windows cut, %d pieces by themselves. Words settled in %d", disputed.count, pieces.count, Date().timeIntervalSince(began), count.cut, count.alone, changed))
    }

    /// How it was done before there was a better ear, and still is on a Mac without it.
    private func ask(_ utterances: [Utterance], others: [[Witness]], pieces: [(piece: PlannedUtterance, samples: [Float])], by whisper: WhisperListener, and detector: AcousticLanguageIdentifier) async throws -> [[Witness]] {
        var first: [[Witness]] = [], asked = 0
        let began = Date()
        for (index, utterance) in utterances.enumerated() {
            report("recognising", Double(index) / Double(max(1, utterances.count)))
            var heard: [Witness] = []
            for language in await languages(of: utterance, by: whisper, and: detector) {
                // The second language is only a question while the first is in doubt.
                if let first = heard.first, isBacked(first, by: others[index] + liveText(during: pieces[index].piece)) { break }
                asked += 1
                if let witness = try? await whisper.listen(utterance, as: language) { heard.append(witness) }
            }
            first.append(heard)
        }
        note(String(format: "whisper: %d readings of %d pieces in %.1fs", asked, utterances.count, Date().timeIntervalSince(began)))
        return first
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

    private func family(of samples: [Float], by detector: AcousticLanguageIdentifier) async -> (LanguageRouter.Family?, mass: Double?) {
        // Under a second is a guess, and a wrong guess would break a sentence.
        guard Double(samples.count) >= Tracks.rate, let verdict = try? await detector.identify(samples: samples, startMediaTime: 0) else { return (nil, nil) }
        guard verdict.familyMass >= 0.3 else { return (nil, verdict.familyMass) }
        return (verdict.englishProbability >= 0.7 ? .english : verdict.englishProbability <= 0.3 ? .hindustani : nil, verdict.familyMass)
    }

    /// Which languages to ask for, likeliest first. Both, unless the detector is sure.
    ///
    /// The small detector takes English with an accent for Urdu, so it is believed only when
    /// it is certain of English. The thresholds are those of `WhisperReader`.
    private func languages(of utterance: Utterance, by whisper: WhisperListener, and detector: AcousticLanguageIdentifier) async -> [TranscriptLanguage] {
        if let small = try? await detector.identify(samples: utterance.samples, startMediaTime: 0), small.englishProbability >= 0.95, small.familyMass >= 0.8 { return [.english] }
        guard let odds = try? await whisper.engine.languageOdds(utterance.samples), odds.english + odds.hindustani >= 0.3 else { return [.english, .urdu] }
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
