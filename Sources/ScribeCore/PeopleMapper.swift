import Foundation

/// One stretch of one voice on one track.
public struct VoiceTurn: Sendable, Codable, Equatable {
    public var start: TimeInterval
    public var end: TimeInterval
    /// Before mapping, whatever the voice separator called it. After, the id of a
    /// `SessionPerson`.
    public var voiceID: String
    public var source: AudioSource
    /// How the voice sounds, as numbers. Only while it is being worked out.
    public var print: [Float]?

    public init(start: TimeInterval, end: TimeInterval, voiceID: String, source: AudioSource, print: [Float]? = nil) {
        self.print = print
        self.start = start
        self.end = end
        self.voiceID = voiceID
        self.source = source
    }
}

/// Turns anonymous voices into the people of a meeting.
///
/// The one thing the tracks themselves can say about identity is that the
/// microphone is on this user's desk. So the voice that dominates it is "You",
/// and only if it really dominates: with two people round one laptop, guessing
/// would put a colleague's promises under the user's name.
public enum PeopleMapper {

    /// Puts the names the user typed on the people of a newer transcript.
    ///
    /// Voices are numbered afresh each time, so a person is found by when they spoke. Only
    /// where that is clear: a wrong name is worse than having to type one again.
    public static func keepingNames(of old: [SessionPerson], _ before: [TranscriptSegment], on new: [SessionPerson], _ after: [TranscriptSegment]) -> [SessionPerson] {
        let named = old.filter { $0.name != nil && !$0.isUser }
        guard !named.isEmpty else { return new }
        var claims: [(old: Int, new: Int, share: Double)] = []
        for (place, person) in new.enumerated() where person.name == nil && !person.isUser {
            let lines = after.filter { $0.speakerID == person.id }, total = lines.reduce(0) { $0 + $1.duration }
            for (index, one) in named.enumerated() where total > 0 {
                let shared = before.filter { $0.speakerID == one.id }.reduce(0.0) { sum, line in
                    sum + lines.reduce(0.0) { $0 + max(0, min($1.endMediaTime, line.endMediaTime) - max($1.startMediaTime, line.startMediaTime)) }
                }
                if shared / total >= 0.5 { claims.append((index, place, shared / total)) }
            }
        }
        var result = new, used: Set<Int> = []
        for claim in claims.sorted(by: { $0.share > $1.share }) where result[claim.new].name == nil && used.insert(claim.old).inserted { result[claim.new].name = named[claim.old].name }
        return result
    }

    /// Share of the microphone's speech one voice needs before it is the user.
    static let ownerShare = 0.8
    /// A voice with less speech than this is not worth a number of its own.
    static let shortestVoice: TimeInterval = 5

    public static func map(microphone: [VoiceTurn],
                           call: [VoiceTurn],
                           mixed: [VoiceTurn]) -> (people: [SessionPerson], turns: [VoiceTurn]) {
        var turns = relabel(microphone, prefix: "room", owner: true)
                  + relabel(call, prefix: "speaker", owner: false)
        if turns.isEmpty { turns = relabel(mixed, prefix: "speaker", owner: false) }
        turns.sort { ($0.start, $0.end) < ($1.start, $1.end) }

        var seen = Set<String>()
        let people = turns.map(\.voiceID).filter { seen.insert($0).inserted }
            .map { SessionPerson(id: $0, isUser: $0 == SessionPerson.userID) }
        return (people, turns)
    }

    private static func relabel(_ turns: [VoiceTurn], prefix: String, owner: Bool) -> [VoiceTurn] {
        let ordered = turns.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        var speech: [String: TimeInterval] = [:]
        for turn in ordered { speech[turn.voiceID, default: 0] += turn.end - turn.start }
        let total = speech.values.reduce(0, +)
        // In a very short recording every voice is short, and they are still people.
        let anyoneSubstantial = speech.values.contains { $0 >= shortestVoice }

        var labels: [String: String] = [:]
        var number = 0
        for voice in ordered.map(\.voiceID) where labels[voice] == nil {
            let time = speech[voice] ?? 0
            if owner, time >= total * ownerShare {
                labels[voice] = SessionPerson.userID
            } else if anyoneSubstantial, time < shortestVoice {
                labels[voice] = SessionPerson.someoneID
            } else {
                number += 1
                labels[voice] = "\(prefix)-\(number)"
            }
        }
        return ordered.map { turn in
            var turn = turn
            turn.voiceID = labels[turn.voiceID] ?? SessionPerson.someoneID
            return turn
        }
    }

    // MARK: Flicker

    private static let step: TimeInterval = 0.05
    /// How far either side to look when deciding who has the floor.
    private static let reach = 6

    /// Gives the floor to one person at a time on each track.
    ///
    /// On a noisy call the voice separator changes its mind every tenth of a second,
    /// and marks two people over a moment in which there is one sound. Each moment
    /// goes to whoever was speaking most around it, so a flicker disappears and a
    /// real change of speaker stays where it was.
    public static func settled(_ turns: [VoiceTurn]) -> [VoiceTurn] {
        Dictionary(grouping: turns, by: \.source).values.flatMap(settledTrack)
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    private static func settledTrack(_ turns: [VoiceTurn]) -> [VoiceTurn] {
        guard let source = turns.first?.source, let end = turns.map(\.end).max(), end > 0 else { return [] }
        let voices = Array(Set(turns.map(\.voiceID))).sorted()
        let count = Int((end / step).rounded(.up))
        // Running totals, so that looking around costs the same however far.
        var spoken = voices.map { _ in [Int](repeating: 0, count: count + 1) }
        var anyone = [Bool](repeating: false, count: count)
        for (voice, id) in voices.enumerated() {
            var active = [Bool](repeating: false, count: count)
            for turn in turns where turn.voiceID == id {
                let from = max(0, Int((turn.start / step).rounded())), to = min(count, Int((turn.end / step).rounded()))
                for index in from..<max(from, to) { active[index] = true; anyone[index] = true }
            }
            for index in 0..<count { spoken[voice][index + 1] = spoken[voice][index] + (active[index] ? 1 : 0) }
        }
        var settled: [VoiceTurn] = []
        var floor: Int?
        for index in 0..<count {
            guard anyone[index] else { floor = nil; continue }
            let from = max(0, index - reach), to = min(count, index + reach + 1)
            let around = spoken.map { $0[to] - $0[from] }
            let most = around.max() ?? 0
            // A tie goes to whoever is already speaking.
            let holder = floor.flatMap { around[$0] == most ? $0 : nil } ?? around.firstIndex(of: most)!
            let start = Double(index) * step, stop = min(end, start + step)
            if holder == floor, !settled.isEmpty {
                settled[settled.count - 1].end = stop
            } else {
                settled.append(VoiceTurn(start: start, end: stop, voiceID: voices[holder], source: source))
            }
            floor = holder
        }
        return settled
    }

    // MARK: Echo

    /// How alike two lines must sound for one to be thrown away as the other's
    /// echo. Well above `SoundSkeleton.corroboration`, because that decides how
    /// sure to look and this decides whether a line survives.
    static let echoSimilarity = 0.6
    private static let echoSlack: TimeInterval = 0.5

    /// Drops a line whose words are already in a longer line over the same moment
    /// on the same track.
    ///
    /// Voices are sometimes marked as overlapping when only one person is
    /// speaking. There is one sound on the track, so its words come back under both
    /// names. Two people really talking at once say different things, and stay.
    public static func droppingRepeats(from segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let sounds = segments.map { SoundSkeleton.make($0.text) }
        return segments.indices.filter { index in
            let line = segments[index]
            guard line.duration > 0 else { return true }
            return !segments.indices.contains { other in
                let longer = segments[other]
                guard other != index, longer.source == line.source,
                      // Of two the same, the first stays.
                      (sounds[other].count, -other) > (sounds[index].count, -index) else { return false }
                let shared = min(line.endMediaTime, longer.endMediaTime) - max(line.startMediaTime, longer.startMediaTime)
                return shared >= line.duration * 0.5
                    && SoundSkeleton.containment(of: sounds[index], in: sounds[other]) >= 0.75
            }
        }.map { segments[$0] }
    }

    /// Drops microphone lines that are only the call coming out of the speakers.
    ///
    /// Short lines are never dropped. Two people saying "yes" together is
    /// agreement, and it matters who agreed.
    public static func droppingEchoes(from segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let call = segments.filter { $0.source == .systemAudio }
            .map { (line: $0, sound: SoundSkeleton.make($0.text)) }
            .filter { $0.sound.count >= SoundSkeleton.minimumLength }
        return segments.filter { segment in
            guard segment.source == .microphone else { return true }
            let sound = SoundSkeleton.make(segment.text)
            guard sound.count >= SoundSkeleton.minimumLength else { return true }
            return !call.contains {
                $0.line.startMediaTime < segment.endMediaTime + echoSlack
                    && segment.startMediaTime < $0.line.endMediaTime + echoSlack
                    && SoundSkeleton.similarity($0.sound, sound) >= echoSimilarity
            }
        }
    }
}

extension SessionPerson {
    public static let userID = "you"
    public static let someoneID = "someone"

    /// The name somebody gave them, or a description until then.
    public var displayName: String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if id == Self.userID { return "You" }
        let parts = id.split(separator: "-")
        guard parts.count == 2 else { return "Someone" }
        return parts[0] == "room" ? "In the room \(parts[1])" : "Speaker \(parts[1])"
    }
}

extension Session {
    /// Who said a line, when voices were told apart.
    public func person(for segment: TranscriptSegment) -> SessionPerson? {
        guard let id = segment.speakerID else { return nil }
        return people?.first { $0.id == id }
    }

    /// Says who somebody is, or with a blank name, takes it back.
    public mutating func namePerson(_ id: String, as name: String) {
        guard let index = people?.firstIndex(where: { $0.id == id }) else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        people?[index].name = name.isEmpty ? nil : name
    }
}
