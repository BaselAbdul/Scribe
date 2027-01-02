import Foundation

/// One piece of one track to hand to the recognisers.
public struct PlannedUtterance: Sendable, Equatable {
    public var start: TimeInterval
    public var end: TimeInterval
    /// `nil` when something was audible but no voice was assigned to it.
    public var speakerID: String?
    public var source: AudioSource

    public init(start: TimeInterval, end: TimeInterval, speakerID: String?, source: AudioSource) {
        self.start = start
        self.end = end
        self.speakerID = speakerID
        self.source = source
    }

    /// The audio to read: a little either side, because a recogniser does worse
    /// on speech cut flush against its first and last sound. The same padding the
    /// live path uses.
    public func audioRange(within duration: TimeInterval) -> ClosedRange<TimeInterval> {
        let padding = 0.15
        return max(0, start - padding)...min(duration, end + padding)
    }
}

/// What happened to one stretch of a recording.
public struct SpeechSpan: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable {
        /// Sent to the recognisers.
        case speech
        /// Judged silent, and therefore not sent. Written down so that a wrong
        /// judgement can be found.
        case noSpeech
        /// Sent, and nothing could read it.
        case failed
    }

    public var start: TimeInterval
    public var end: TimeInterval
    public var kind: Kind

    public init(start: TimeInterval, end: TimeInterval, kind: Kind) {
        self.start = start
        self.end = end
        self.kind = kind
    }

    /// One account of a meeting from the accounts of its tracks.
    ///
    /// Failure outranks speech, and speech outranks silence. If the call could not
    /// be read while the user was talking, that minute is not fully understood,
    /// however clear the user was.
    public static func combine(_ tracks: [[SpeechSpan]], duration: TimeInterval) -> [SpeechSpan] {
        guard duration > 0 else { return [] }
        let edges = Set(tracks.joined().flatMap { [$0.start, $0.end] } + [0, duration])
            .filter { (0...duration).contains($0) }.sorted()
        var combined: [SpeechSpan] = []
        for (start, end) in zip(edges, edges.dropFirst()) {
            let kinds = tracks.joined().filter { $0.start < end && $0.end > start }.map(\.kind)
            let kind: Kind = kinds.contains(.failed) ? .failed
                : kinds.contains(.speech) ? .speech : .noSpeech
            if combined.last?.kind == kind {
                combined[combined.count - 1].end = end
            } else {
                combined.append(SpeechSpan(start: start, end: end, kind: kind))
            }
        }
        return combined
    }
}

/// Cuts a track into pieces a recogniser can handle and accounts for the rest.
///
/// Voice detection decides who is speaking. It does not get to decide what is
/// silence. Dropping audio on a detector's word is how quiet speakers vanish from
/// transcripts, so anything audible is listened to whether or not a voice claimed
/// it, and what is skipped is recorded as skipped.
public enum UtterancePlan {

    /// Takes off what is before the first and after the last sound that is anywhere near as
    /// loud as the speech in a piece.
    ///
    /// Voices are found generously, so that a quiet one is not lost, and in a noisy place a
    /// piece can begin long before anybody speaks.
    public static func tightened(_ piece: PlannedUtterance, loudness: [Float], hop: Double) -> PlannedUtterance {
        let from = min(loudness.count, Int(piece.start / hop)), to = min(loudness.count, Int(piece.end / hop))
        guard to - from > 25 else { return piece }
        let part = Array(loudness[from..<to]), sorted = part.sorted()
        // Speech is some way above what is behind it. Where nothing is, there is nothing to
        // go by.
        let loud = sorted[sorted.count * 19 / 20], behind = sorted[sorted.count / 10], floor = max(loud - 18, behind + 0.4 * (loud - behind))
        guard loud - behind >= 10 else { return piece }
        // Three in a row, because a click is not a voice.
        func isSpeech(_ index: Int) -> Bool { (index..<index + 3).allSatisfy { part.indices.contains($0) && part[$0] >= floor } }
        guard let first = part.indices.first(where: isSpeech), let last = part.indices.last(where: isSpeech) else { return piece }
        var tight = piece
        let margin = 0.25
        tight.start = max(piece.start, Double(from + first) * hop - margin)
        tight.end = min(piece.end, Double(from + last + 3) * hop + margin)
        return tight
    }

    static let shortest: TimeInterval = 1
    public static let longest: TimeInterval = 12
    /// Never cut before this if the turn allows it. Recognisers need context.
    private static let earliestCut: TimeInterval = 4
    /// A breath. Longer than this and it is a pause between turns.
    private static let breath: TimeInterval = 0.35
    /// How long one person can pause and still be in the same sentence, provided
    /// nobody else speaks meanwhile.
    private static let thought: TimeInterval = 1
    private static let shortestStray: TimeInterval = 0.3

    /// - Parameter loudness: decibels, one value every `hop` seconds.
    public static func make(turns: [VoiceTurn],
                            loudness: [Float],
                            hop: TimeInterval,
                            duration: TimeInterval,
                            source: AudioSource? = nil)
    -> (utterances: [PlannedUtterance], spans: [SpeechSpan]) {
        guard duration > 0 else { return ([], []) }
        let source = source ?? turns.first?.source ?? .mixed
        let claimed = joined(turns, duration: duration)
        let stray = strays(outside: claimed, loudness: loudness, hop: hop, duration: duration)

        let stretches = (claimed + stray).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        let utterances = stretches.indices.flatMap { index -> [Stretch] in
            // Silence next to somebody is shared with them, since they may need to
            // grow into it as well. At either end of the recording there is nobody.
            let stretch = stretches[index]
            let before = stretches[..<index].map(\.end).max().map { (min($0, stretch.start) + stretch.start) / 2 } ?? 0
            let after = index + 1 < stretches.count
                ? (max(stretches[index + 1].start, stretch.end) + stretch.end) / 2 : duration
            return fitted(stretch, between: before, and: after, loudness: loudness, hop: hop)
        }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            .map { PlannedUtterance(start: $0.start, end: $0.end, speakerID: $0.speaker, source: source) }
        return (utterances, account(for: utterances, duration: duration))
    }

    private struct Stretch { var start, end: TimeInterval; var speaker: String? }

    /// One person's turns with the breaths between them closed up.
    private static func joined(_ turns: [VoiceTurn], duration: TimeInterval) -> [Stretch] {
        var bySpeaker: [String: [Stretch]] = [:]
        let ordered = turns.sorted { $0.start < $1.start }
        for turn in ordered {
            let start = max(0, turn.start), end = min(duration, turn.end)
            guard end > start else { continue }
            if let last = bySpeaker[turn.voiceID]?.last, start - last.end <= breath,
               !ordered.contains(where: {
                   $0.voiceID != turn.voiceID && isInside($0.start, $0.end, gapFrom: last.end, to: start)
               }) {
                bySpeaker[turn.voiceID]![bySpeaker[turn.voiceID]!.count - 1].end = max(last.end, end)
            } else {
                bySpeaker[turn.voiceID, default: []]
                    .append(Stretch(start: start, end: end, speaker: turn.voiceID))
            }
        }
        return bySpeaker.values.flatMap { $0 }
    }

    /// Whether somebody spoke in a pause, rather than over the person pausing.
    ///
    /// Taking a turn ends a sentence. Talking over somebody does not end theirs.
    private static func isInside(_ start: TimeInterval, _ end: TimeInterval,
                                 gapFrom: TimeInterval, to gapTo: TimeInterval) -> Bool {
        start >= gapFrom - 0.05 && end <= gapTo + 0.05
    }

    // MARK: Second thoughts

    /// Joins pieces that are one sentence with a pause in it.
    ///
    /// Recognisers do much better on a sentence than on the halves of one, and
    /// every piece costs the same however short. But only within one language.
    /// Given a line that starts in English and ends in Hindi, whisper translates
    /// the end into English and is confident about it.
    ///
    /// - Parameter languages: what each piece is in, `nil` where that cannot be
    ///   told. Not knowing is no reason to break a sentence.
    public static func joiningThoughts(_ pieces: [PlannedUtterance],
                                       languages: [LanguageRouter.Family?]) -> [PlannedUtterance] {
        var joined: [(piece: PlannedUtterance, language: LanguageRouter.Family?)] = []
        // Where each person's latest line is, since others may have come between.
        var latest: [String: Int] = [:]
        for (piece, language) in zip(pieces, languages) {
            if let speaker = piece.speakerID, let index = latest[speaker] {
                let last = joined[index]
                if piece.start - last.piece.end <= thought, piece.end - last.piece.start <= longest,
                   last.language == nil || language == nil || last.language == language,
                   !pieces.contains(where: {
                       $0.speakerID != speaker && isInside($0.start, $0.end, gapFrom: last.piece.end, to: piece.start)
                   }) {
                    joined[index].piece.end = max(last.piece.end, piece.end)
                    joined[index].language = last.language ?? language
                    continue
                }
            }
            if let speaker = piece.speakerID { latest[speaker] = joined.count }
            joined.append((piece, language))
        }
        return joined.map(\.piece)
    }

    /// Drops what is left of the call in a microphone it has been removed from.
    ///
    /// The remover leaves a trace where the call was loudest, and a recogniser
    /// makes words of it. A trace is both much quieter than the user and there only
    /// while somebody else is speaking. Either on its own is an ordinary person.
    public static func droppingResidue(_ pieces: [PlannedUtterance],
                                       level: (PlannedUtterance) -> Float,
                                       callShare: (PlannedUtterance) -> Double) -> [PlannedUtterance] {
        let levels = pieces.map(level)
        // Loud end of the range, so that a microphone full of traces does not
        // lower the idea of how loud the user is.
        guard let usual = levels.sorted().dropFirst(pieces.count * 3 / 4).first else { return [] }
        return zip(pieces, levels).filter { piece, level in
            level > usual - residueGap || callShare(piece) < 0.5
        }.map(\.0)
    }

    private static let residueGap: Float = 14

    /// The level above which somebody may be speaking.
    ///
    /// The quietest tenth is the room. Capped, so that a fan running all
    /// meeting is not mistaken for the level below which nobody is speaking,
    /// and floored, so that the hiss of an unused track is not speech.
    static func audible(_ loudness: [Float]) -> Float {
        guard !loudness.isEmpty else { return -55 }
        return max(-55, min(-45, loudness.sorted()[loudness.count / 10]) + 6)
    }

    /// Audible stretches that no voice was assigned to.
    private static func strays(outside claimed: [Stretch], loudness: [Float],
                               hop: TimeInterval, duration: TimeInterval) -> [Stretch] {
        guard !loudness.isEmpty, hop > 0 else { return [] }
        let audible = audible(loudness)

        var free = loudness.map { $0 > audible }
        for stretch in claimed {
            let from = max(0, Int(stretch.start / hop))
            let to = min(free.count, Int((stretch.end / hop).rounded(.up)))
            for index in from..<max(from, to) { free[index] = false }
        }
        var found: [(stretch: Stretch, loud: TimeInterval)] = []
        for index in free.indices where free[index] {
            let start = Double(index) * hop, end = min(duration, start + hop)
            if let last = found.last, start - last.stretch.end <= breath {
                found[found.count - 1].stretch.end = end
                found[found.count - 1].loud += hop
            } else {
                found.append((Stretch(start: start, end: end, speaker: nil), hop))
            }
        }
        return found.filter { $0.loud >= shortestStray }.map(\.stretch)
    }

    /// Grows a stretch that is too short and cuts one that is too long.
    ///
    /// It grows only into silence. Reaching a second by taking somebody else's last
    /// word means that word is written down twice.
    private static func fitted(_ stretch: Stretch, between before: TimeInterval, and after: TimeInterval,
                               loudness: [Float], hop: TimeInterval) -> [Stretch] {
        var rest = stretch
        let missing = shortest - (rest.end - rest.start)
        if missing > 0 {
            let front = max(0, rest.start - before), back = max(0, after - rest.end)
            // Half on each side, and what one side cannot give the other does.
            let early = min(front, max(missing / 2, missing - back))
            rest.start -= early
            rest.end += min(back, missing - early)
            return [rest]
        }
        var pieces: [Stretch] = []
        while rest.end - rest.start > longest {
            let latest = min(rest.start + longest, rest.end - shortest)
            let cut = quietest(from: rest.start + earliestCut, to: latest, loudness: loudness, hop: hop)
            pieces.append(Stretch(start: rest.start, end: cut, speaker: rest.speaker))
            rest.start = cut
        }
        return pieces + [rest]
    }

    /// The middle of the quietest tenth of a second in a range, which is a pause
    /// between words rather than the instant of silence inside a consonant.
    static func quietest(from: TimeInterval, to: TimeInterval,
                                 loudness: [Float], hop: TimeInterval) -> TimeInterval {
        guard hop > 0 else { return to }
        let reach = max(1, Int(0.05 / hop))
        let first = max(reach, Int((from / hop).rounded(.up)))
        let last = min(loudness.count - 1 - reach, Int(to / hop) - 1)
        guard first <= last else { return to }
        let quiet = (first...last).min { a, b in
            func level(_ index: Int) -> Float { loudness[index - reach...index + reach].reduce(0, +) }
            return level(a) < level(b)
        }
        return quiet.map { (Double($0) + 0.5) * hop } ?? to
    }

    private static func account(for utterances: [PlannedUtterance],
                                duration: TimeInterval) -> [SpeechSpan] {
        SpeechSpan.combine([utterances.map { SpeechSpan(start: $0.start, end: $0.end, kind: .speech) }],
                           duration: duration)
    }
}
