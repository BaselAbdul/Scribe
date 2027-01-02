import AVFoundation
import Foundation
import ScribeCore
import ScribeTranscribe

/// Makes and scores the gold set: short clips from real meetings, corrected by a
/// person, that every claim of improvement is measured against.
///
/// Everything here stays in Application Support. The clips are private
/// conversations, and the console output is numbers only.
enum GoldSet {

    static let clipSeconds = 45.0
    static let clipsPerStratum = 5

    enum Stratum: String, Codable, CaseIterable { case english, hindustani, mixed, leak, fast, urdu, cafe, overlap, silence }

    struct Turn: Codable { var start, end: Double; var speaker: String; var text: String }

    struct Clip: Codable {
        var clip: String
        var sessionID: UUID
        var start, duration: Double
        var stratum: Stratum
        /// Clip-relative. Starts as today's transcript and is corrected in place.
        var turns: [Turn]
        var done: Bool
    }

    /// What some version of Scribe heard, clip by clip.
    typealias Hypothesis = [String: [Turn]]

    // MARK: Export

    static func export(to folder: URL, store: SessionStore = SessionStore()) throws {
        let goldURL = folder.appendingPathComponent("gold.json")
        // Hours of somebody's listening may be in this file.
        guard !FileManager.default.fileExists(atPath: goldURL.path) else {
            print("gold.json already exists in \(folder.path). Move it away first to start again.")
            exit(1)
        }
        let audio = folder.appendingPathComponent("audio")
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)

        let meetings = store.loadAll().filter { session in
            session.duration >= 300 && !session.transcript.isEmpty && !session.tracks.isEmpty
                && session.tracks.allSatisfy { isLocal(store.url(for: $0, in: session)) }
        }.filter { session in
            // A call saved at the wrong speed is chopped up inside the mix as well,
            // so nobody could correct a clip of it.
            session.tracks.allSatisfy { rate(of: $0, in: session) == $0.sampleRate }
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        var windows = meetings.flatMap(candidates)
        print("\(meetings.count) meetings with their audio on this Mac, \(windows.count) possible clips")

        // Leak is a property of the recording, so one look per meeting is enough.
        let leaks = measureLeaks(meetings.filter { hasBothSides($0) }, store: store)
        let loud = leaks.values.filter { $0 >= 0.5 }.count
        print("call heard loudly through the microphone in \(loud) of \(leaks.count) meetings checked")
        for index in windows.indices where (leaks[windows[index].session.id] ?? 0) >= 0.5 {
            windows[index].leaks = true
        }

        var used = Set<UUID>()
        var clips: [Clip] = []
        var today: Hypothesis = [:]
        for stratum in [Stratum.leak, .mixed, .hindustani, .english] {
            let fitting = windows.filter { $0.fits(stratum) }.sorted { $0.rank < $1.rank }
            var taken = 0
            // One clip per meeting while there are meetings left, then a second.
            for allowRepeat in [false, true] {
                for window in fitting where taken < clipsPerStratum {
                    guard allowRepeat || !used.contains(window.session.id) else { continue }
                    guard !clips.contains(where: {
                        $0.sessionID == window.session.id && abs($0.start - window.start) < clipSeconds * 2
                    }) else { continue }
                    let name = String(format: "%02d", clips.count + 1)
                    guard try writeAudio(of: window, named: name, to: audio, store: store) else { continue }
                    used.insert(window.session.id)
                    taken += 1
                    let turns = window.turns
                    clips.append(Clip(clip: name, sessionID: window.session.id, start: window.start,
                                      duration: clipSeconds, stratum: stratum, turns: turns, done: false))
                    today[name] = turns
                }
            }
            print("  \(stratum.rawValue): \(taken) of \(clipsPerStratum)")
        }
        try write(clips, to: goldURL)
        try write(today, to: folder.appendingPathComponent("heard-today.json"))
        print("wrote \(clips.count) clips to \(folder.path)")
    }

    struct Window {
        var session: Session
        var start: Double
        var turns: [Turn]
        var hindustani: Double
        var englishConfidence: Double
        var leaks = false
        /// Fixed but unrelated to content, so the clips are not all the easy ones.
        var rank: UInt64

        func fits(_ stratum: Stratum) -> Bool {
            switch stratum {
            case .leak: leaks
            // Tagged English with little confidence is mostly Urdu the router
            // missed, so it is not evidence of an English clip.
            case .english: !leaks && hindustani < 0.1 && englishConfidence >= 0.7
            case .hindustani: !leaks && hindustani > 0.7
            case .mixed: !leaks && (0.25...0.7).contains(hindustani)
            // Made by make-test-meetings, and never picked from real ones.
            case .fast, .urdu, .cafe, .overlap, .silence: false
            }
        }
    }

    private static func gaps(of track: Session.Track, in session: Session) -> [Session.MicrophoneGap] {
        track.source == .microphone ? session.microphoneGaps ?? [] : []
    }

    private static func rate(of track: Session.Track, in session: Session) -> Double? {
        let muted = TrackTimeline.mutedSeconds(gaps(of: track, in: session), duration: session.duration)
        // A few seconds of microphone say nothing about its speed.
        guard session.duration - muted > 30 else { return track.sampleRate }
        return TrackTimeline.trueRate(trackSeconds: track.duration, recordingSeconds: session.duration - muted,
                                      labelled: track.sampleRate)
    }

    /// One stretch of the meeting from one track, silent where it was muted.
    private static func hear(_ track: Session.Track, in session: Session, from start: Double, seconds: Double,
                             store: SessionStore) throws -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * 16_000))
        for piece in TrackTimeline.pieces(from: start, to: start + seconds, gaps: gaps(of: track, in: session)) {
            let samples = try read(store.url(for: track, in: session), from: piece.file, seconds: piece.length)
            let at = Int((piece.media - start) * 16_000)
            let count = min(samples.count, out.count - at)
            if count > 0 { out.replaceSubrange(at..<at + count, with: samples.prefix(count)) }
        }
        return out
    }

    private static func candidates(in session: Session) -> [Window] {
        let lines = session.transcript.sorted { $0.startMediaTime < $1.startMediaTime }
        var windows: [Window] = []
        var next = 60.0
        for line in lines where line.startMediaTime >= next {
            // Starting with a line, so no clip opens in the middle of a word.
            let start = max(0, line.startMediaTime - 0.3)
            guard start + clipSeconds < session.duration - 5 else { break }
            let inside = lines.filter {
                (start..<start + clipSeconds).contains(($0.startMediaTime + $0.endMediaTime) / 2)
            }
            let talk = inside.reduce(0) { $0 + $1.duration }
            next = start + 90
            guard talk >= clipSeconds * 0.5 else { continue }
            let hindustani = inside.filter { $0.language?.isHindustani == true }.reduce(0) { $0 + $1.duration }
            let english = inside.filter { $0.language == .english }.compactMap(\.confidence)
            windows.append(Window(
                session: session, start: start,
                turns: grouped(inside.map {
                    Turn(start: max(0, $0.startMediaTime - start), end: min(clipSeconds, $0.endMediaTime - start),
                         speaker: "", text: $0.text)
                }),
                hindustani: hindustani / talk,
                englishConfidence: english.isEmpty ? 0 : english.reduce(0, +) / Double(english.count),
                rank: scramble(session.id, start)))
        }
        return windows
    }

    /// Joins fragments into lines somebody can listen to and correct.
    ///
    /// The live transcript arrives two or three words at a time, which came to
    /// 455 lines over twenty clips. Nobody would finish that carefully.
    private static func grouped(_ turns: [Turn]) -> [Turn] {
        var lines: [Turn] = []
        for turn in turns {
            if let last = lines.last, turn.start - last.end < 0.6, turn.end - last.start <= 7 {
                lines[lines.count - 1].end = max(last.end, turn.end)
                lines[lines.count - 1].text += " " + turn.text
            } else {
                lines.append(turn)
            }
        }
        return lines
    }

    private static func scramble(_ id: UUID, _ start: Double) -> UInt64 {
        "\(id.uuidString)-\(Int(start))".utf8.reduce(14_695_981_039_346_656_037) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
    }

    private static func hasBothSides(_ session: Session) -> Bool {
        Set(session.tracks.map(\.source)).isSuperset(of: [.microphone, .systemAudio])
    }

    private static func measureLeaks(_ meetings: [Session], store: SessionStore) -> [UUID: Double] {
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: meetings.count) { index in
            let session = meetings[index]
            let at = session.duration * 0.4
            func side(_ source: AudioSource) -> [Float]? {
                session.tracks.first { $0.source == source }.flatMap {
                    try? hear($0, in: session, from: at, seconds: 90, store: store)
                }
            }
            guard let near = side(.microphone), let far = side(.systemAudio) else { return }
            results.set(session.id, TrackAlignment.measure(microphone: near, call: far, sampleRate: 16_000).leak)
        }
        return results.values
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var values: [UUID: Double] = [:]
        func set(_ id: UUID, _ value: Double) { lock.withLock { values[id] = value } }
    }

    // MARK: Today

    /// Puts made-up meetings through the transcriber Scribe uses today, over the
    /// mix, which is what it listens to. The result is also saved as each
    /// meeting's live transcript, because the deep pass reads that too.
    @MainActor
    /// - Parameter way: `today`, or `whisper` and `whisper-live` for the two ways in which
    ///   Whisper writes everything.
    static func hearToday(_ folder: URL, way: String = "today") async throws {
        let store = SessionStore(root: folder.appendingPathComponent("library"))
        let gold = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: folder.appendingPathComponent("gold.json")))
        let defaults = UserDefaults(suiteName: "com.scribe.app.probe")!
        defaults.removePersistentDomain(forName: "com.scribe.app.probe")
        var heard: Hypothesis = [:]
        for clip in gold {
            var session = try store.load(id: clip.sessionID)
            guard let mix = session.primaryTrack else { continue }
            let settings = Settings(defaults: defaults), startedAt = Date()
            settings.transcriptionEngine = way == "today" ? .dualRouted : .whisperOnly
            settings.whisperModelID = "large-v3-turbo-q8_0"
            let coordinator = TranscriptionCoordinator(settings: settings)
            coordinator.readsSavedWithWhisperAlone = way == "whisper"
            session.transcript = await coordinator.transcribeAudioFile(store.url(for: mix, in: session), source: .mixed)
            try store.save(session)
            heard[clip.clip] = session.transcript.map {
                Turn(start: $0.startMediaTime, end: $0.endMediaTime, speaker: "", text: $0.text)
            }
            print("\(clip.stratum): \(session.transcript.count) lines in \(Int(Date().timeIntervalSince(startedAt)))s of \(Int(session.duration))s \(coordinator.lastError ?? "")")
        }
        try write(heard, to: folder.appendingPathComponent("heard-\(way).json"))
    }

    /// Reads part of real recordings again without saving anything, and prints numbers only.
    ///
    /// A line that Whisper translated sounds nothing like what was heard before at that
    /// moment, whatever letters either is in. One that it wrote down does.
    @MainActor
    static func measureReal(_ count: Int, from start: Double = 60, seconds: Double = 150) async {
        let store = SessionStore()
        let meetings = store.loadAll().filter { session in
            (300...2_600).contains(session.duration) && session.transcript.count > 60 && session.primaryTrack.map { isLocal(store.url(for: $0, in: session)) } == true
        }.sorted { $0.createdAt > $1.createdAt }.prefix(count)
        let defaults = UserDefaults(suiteName: "com.scribe.app.probe")!
        defaults.removePersistentDomain(forName: "com.scribe.app.probe")
        for (number, session) in meetings.enumerated() {
            let settings = Settings(defaults: defaults), piece = FileManager.default.temporaryDirectory.appendingPathComponent("piece-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: piece) }
            guard let samples = try? read(store.url(for: session.primaryTrack!, in: session), from: start, seconds: seconds), (try? writeWave(samples, to: piece)) != nil else { continue }
            settings.whisperModelID = "large-v3-turbo-q8_0"
            let coordinator = TranscriptionCoordinator(settings: settings), startedAt = Date()
            coordinator.earlier = session.transcript.map { var line = $0; line.startMediaTime -= start; line.endMediaTime -= start; return line }
            let lines = await coordinator.transcribeAudioFile(piece, source: .mixed), took = Date().timeIntervalSince(startedAt)
            let before = session.transcript.filter { $0.startMediaTime >= start && $0.startMediaTime < start + seconds }
            func words(_ lines: [TranscriptSegment]) -> Int { lines.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count } }
            func share(_ lines: [TranscriptSegment]) -> Int { 100 * words(lines.filter { TextScript.classify($0.text) != .latin }) / max(1, words(lines)) }
            print(String(format: "%d. %.0f s in %.0f s, %d readings of %.1f s. Words %d before, %d now. Not in Roman letters %d%% before, %d%% now",
                         number + 1, seconds, took, coordinator.metrics.whisperInferences, coordinator.metrics.whisperTotalSeconds / Double(max(1, coordinator.metrics.whisperInferences)), words(before), words(lines), share(before), share(lines)))
            // Where Apple's recogniser was sure of itself it was hearing English, and it knows
            // nothing of Whisper. What it heard then has to be here as well.
            let known = before.filter { $0.engineIdentifier?.hasPrefix("apple") == true && ($0.confidence ?? 0) >= 0.8 && SoundSkeleton.make($0.text).count >= 8 }.map { line in
                SoundSkeleton.containment(of: SoundSkeleton.make(line.text), in: SoundSkeleton.make(lines.filter { $0.startMediaTime < line.endMediaTime - start + 2 && $0.endMediaTime > line.startMediaTime - start - 2 }.map(\.text).joined(separator: " ")))
            }.sorted()
            if !known.isEmpty { print(String(format: "   Of %d lines Apple was sure of: median likeness %.2f, not found again %d", known.count, known[known.count / 2], known.count { $0 < 0.45 })) }
            fflush(stdout)
        }
    }

    /// Scores the old way and the new one on a real recording, against the lines on which two
    /// unrelated recognisers agreed. Numbers only.
    @MainActor
    static func measureAgainst(_ reference: URL, from start: Double, seconds: Double) async throws {
        let store = SessionStore(), deep = try DeepResult.read(from: Data(contentsOf: reference)), session = try store.load(id: deep.sessionID)
        let defaults = UserDefaults(suiteName: "com.scribe.app.probe")!, piece = FileManager.default.temporaryDirectory.appendingPathComponent("piece-\(UUID().uuidString).wav")
        defaults.removePersistentDomain(forName: "com.scribe.app.probe")
        defer { try? FileManager.default.removeItem(at: piece) }
        try writeWave(try read(store.url(for: session.primaryTrack!, in: session), from: start, seconds: seconds), to: piece)
        let agreed = deep.segments.filter { $0.certainty == .sure && $0.startMediaTime > start && $0.endMediaTime < start + seconds && SoundSkeleton.make($0.text).count >= 8 }
        func score(_ name: String, _ lines: [TranscriptSegment], _ took: Double) {
            var likeness: [Double] = [], same = 0
            for line in agreed {
                let near = lines.filter { $0.startMediaTime < line.endMediaTime - start + 1.5 && $0.endMediaTime > line.startMediaTime - start - 1.5 }, isRoman = TextScript.classify(line.text) == .latin
                likeness.append(SoundSkeleton.containment(of: SoundSkeleton.make(line.text), in: SoundSkeleton.make(near.map(\.text).joined(separator: " "))))
                if near.max(by: { min($0.endMediaTime, line.endMediaTime - start) - max($0.startMediaTime, line.startMediaTime - start) < min($1.endMediaTime, line.endMediaTime - start) - max($1.startMediaTime, line.startMediaTime - start) })
                    .map({ (TextScript.classify($0.text) == .latin) == isRoman }) == true { same += 1 }
            }
            let count = Double(max(1, agreed.count))
            print(String(format: "%@: %.0f s for %.0f s. Of %d agreed lines: likeness %.2f on average, found %.0f%%, same language %.0f%%", name, took, seconds, agreed.count, likeness.reduce(0, +) / count, 100 * Double(likeness.count { $0 >= 0.6 }) / count, 100 * Double(same) / count))
            fflush(stdout)
        }
        for (name, choice, alone) in [("old way", TranscriptionEngineChoice.dualRouted, false), ("Whisper, live", .whisperOnly, false), ("Whisper, saved", .whisperOnly, true)] {
            let settings = Settings(defaults: defaults), startedAt = Date()
            settings.whisperModelID = "large-v3-turbo-q8_0"
            settings.transcriptionEngine = choice
            let coordinator = TranscriptionCoordinator(settings: settings)
            coordinator.readsSavedWithWhisperAlone = alone
            coordinator.earlier = session.transcript.map { var line = $0; line.startMediaTime -= start; line.endMediaTime -= start; return line }
            score(name, await coordinator.transcribeAudioFile(piece, source: .mixed), Date().timeIntervalSince(startedAt))
        }
    }

    private static func writeWave(_ samples: [Float], to url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!, buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16], commonFormat: .pcmFormatFloat32, interleaved: false).write(from: buffer)
    }

    // MARK: Score

    static func score(_ folder: URL, name: String) throws {
        let gold = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: folder.appendingPathComponent("gold.json")))
        let heard = try JSONDecoder().decode(Hypothesis.self,
                                             from: Data(contentsOf: folder.appendingPathComponent("heard-\(name).json")))
        let finished = gold.filter(\.done)
        guard !finished.isEmpty else {
            print("No clips are marked as finished yet.")
            exit(1)
        }
        print("\(name): \(finished.count) of \(gold.count) clips corrected\n")
        print("                clips  words   errors  missing  invented  wrong speaker")
        func row(_ title: String, _ clips: [Clip]) {
            guard !clips.isEmpty else { return }
            var total = WordScore(referenceWords: 0, substituted: 0, missing: 0, invented: 0)
            var wrong = 0.0, spoken = 0.0
            for clip in clips {
                let guess = heard[clip.clip] ?? []
                total = total + Scoring.words(reference: clip.turns.map(\.text).joined(separator: " "),
                                              heard: guess.map(\.text).joined(separator: " "))
                let truth = clip.turns.filter { $0.end > $0.start && !$0.speaker.isEmpty }
                let time = truth.reduce(0) { $0 + $1.end - $1.start }
                let labelled = guess.filter { $0.end > $0.start && !$0.speaker.isEmpty }
                wrong += time * Scoring.speakerError(reference: truth.map { ($0.start...$0.end, $0.speaker) },
                                                     heard: labelled.map { ($0.start...$0.end, $0.speaker) })
                spoken += time
            }
            func percent(_ part: Double, _ whole: Double) -> String {
                whole > 0 ? String(format: "%5.1f%%", 100 * part / whole) : "    –"
            }
            let words = Double(total.referenceWords)
            print(title.padding(toLength: 16, withPad: " ", startingAt: 0)
                  + String(format: "%5d  %5d   ", clips.count, total.referenceWords)
                  + percent(total.errorRate * words, words) + "   " + percent(Double(total.missing), words)
                  + "    " + percent(Double(total.invented), words) + "         " + percent(wrong, spoken))
        }
        for stratum in Stratum.allCases { row(stratum.rawValue, finished.filter { $0.stratum == stratum && !$0.turns.isEmpty }) }
        row("all", finished.filter { !$0.turns.isEmpty })
        // Where nobody spoke, every word is one that nobody said.
        for clip in finished where clip.turns.isEmpty {
            let words = (heard[clip.clip] ?? []).map { $0.text.split(whereSeparator: \.isWhitespace).count }.reduce(0, +)
            print(heard[clip.clip] == nil ? "\(clip.stratum.rawValue): not listened to" : "\(clip.stratum.rawValue): \(words) words in \(Int(clip.duration / 60)) minutes in which nobody spoke")
        }
    }

    /// Makes a round of the ear test from two versions' readings of the same clips.
    static func earRound(_ folder: URL, old: String, new: String, name: String) throws {
        func read<T: Decodable>(_ type: T.Type, _ file: String) throws -> T { try JSONDecoder().decode(type, from: Data(contentsOf: folder.appendingPathComponent(file))) }
        let clips = try read([Clip].self, "gold.json"), before = try read(Hypothesis.self, "heard-\(old).json"), after = try read(Hypothesis.self, "heard-\(new).json")
        let pairs = clips.flatMap { clip in
            EarTestPlan.stretches(old: (before[clip.clip] ?? []).map { ($0.start, $0.end, $0.text) }, new: (after[clip.clip] ?? []).map { ($0.start, $0.end, $0.text) }).enumerated().map { index, part in
                EarPair(id: String(format: "%@-%03d", clip.clip, index), meeting: clip.sessionID.uuidString, audio: "../\(folder.lastPathComponent)/audio/\(clip.clip)-mixed.wav",
                        start: part.start, end: part.end, old: part.old, new: part.new)
            }
        }
        let ear = folder.deletingLastPathComponent().appendingPathComponent("ear")
        try FileManager.default.createDirectory(at: ear, withIntermediateDirectories: true)
        try write(EarRound(name: name, pairs: pairs), to: ear.appendingPathComponent("round.json"))
        let questions = EarTest.open(ear)?.questions ?? []
        print("\(pairs.count) stretches, \(questions.count) questions from \(Set(questions.map(\.pair.meeting)).count) meetings, \(questions.count(where: \.newIsFirst)) with the new one first")
    }

    /// The totals of the ear test, and nothing of what was said.
    static func earResult(_ folder: URL) {
        guard let test = EarTest.open(folder) else { print("There is no ear test here."); return }
        let result = test.result
        print(String(format: "%@: %d of %d answered, %d chose one. The new one %.0f%% (%.0f to %.0f%%), both wrong %.0f%%. Verdict: %@", test.round.name, test.answered, test.questions.count,
                     result.decided, 100 * result.preferred, 100 * result.low, 100 * result.high, 100 * result.bothWrong, "\(result.verdict)"))
    }

    /// In which of the clips the live text would be made with the microphone turned down, and how
    /// much of the sound of each side that touches.
    static func echo(_ folder: URL) throws {
        for clip in try JSONDecoder().decode([Clip].self, from: Data(contentsOf: folder.appendingPathComponent("gold.json"))) {
            let at = folder.appendingPathComponent("library/\(clip.sessionID.uuidString)")
            func side(_ name: String) throws -> [Float] { try read(at.appendingPathComponent(name + ".m4a"), from: 0, seconds: clip.duration).flatMap { [$0, $0, $0] } }
            let near = try side("microphone"), far = try side("systemAudio"); var gate = EchoGate(), all: Float = 0, kept: Float = 0, closed = 0, steps = 0
            let yours = clip.turns.filter { $0.speaker.lowercased() == "you" }
            var yoursAll: Float = 0, yoursKept: Float = 0
            for from in stride(from: 0, to: min(near.count, far.count) - 4799, by: 4800) {
                let piece = Array(near[from..<from + 4800])
                for (i, gain) in gate.gains(microphone: piece, call: Array(far[from..<from + 4800])).enumerated() {
                    let energy = piece[i * 960..<(i + 1) * 960].reduce(0) { $0 + $1 * $1 }, now = Double(from + i * 960) / 48_000
                    all += energy; kept += gain * gain * energy; steps += 1; closed += gain < 1 ? 1 : 0
                    if yours.contains(where: { now > $0.start + 0.1 && now < $0.end - 0.1 }) { yoursAll += energy; yoursKept += gain * gain * energy }
                }
            }
            print("\(clip.stratum.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0)) " + String(format: "closed %3.0f%% of the time, keeps %3.0f%% of the microphone, %3.0f%% of you", 100 * Double(closed) / Double(max(1, steps)), 100 * kept / max(all, 1e-9), 100 * yoursKept / max(yoursAll, 1e-9)))
        }
    }

    // MARK: Files

    private static func isLocal(_ url: URL) -> Bool {
        // Never pulls a recording back from iCloud just to look at it.
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) == 0
    }

    private static func write(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    private static func writeAudio(of window: Window, named name: String, to folder: URL,
                                   store: SessionStore) throws -> Bool {
        for track in window.session.tracks {
            guard let samples = try? hear(track, in: window.session, from: window.start,
                                          seconds: clipSeconds, store: store) else { return false }
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                       channels: 1, interleaved: false)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
            buffer.frameLength = buffer.frameCapacity
            samples.withUnsafeBufferPointer {
                buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count)
            }
            let file = try AVAudioFile(
                forWriting: folder.appendingPathComponent("\(name)-\(track.source.rawValue).wav"),
                settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                           AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16],
                commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }
        return true
    }

    /// One stretch of a file as 16 kHz mono, without decoding the rest.
    static func read(_ url: URL, from start: Double, seconds: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        // Labels are rounded, and a request past the end is an empty answer.
        guard start >= 0, start * rate < Double(file.length) else { return [] }
        file.framePosition = AVAudioFramePosition(start * rate)
        let wanted = AVAudioFrameCount(min(seconds * rate, Double(file.length - file.framePosition)))
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                   channels: 1, interleaved: false)!
        guard wanted > 0, let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: wanted),
              let output = AVAudioPCMBuffer(pcmFormat: target,
                                            frameCapacity: AVAudioFrameCount(Double(wanted) * 16_000 / rate) + 4096),
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else { return [] }
        try file.read(into: input, frameCount: wanted)
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            guard let buffer = pending else { status.pointee = .endOfStream; return nil }
            pending = nil
            status.pointee = .haveData
            return buffer
        }
        if let failure { throw failure }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}
