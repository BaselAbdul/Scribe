import Foundation
import ScribeCore

/// A line worth asking about.
public struct UnclearMoment: Sendable, Equatable, Identifiable {
    public var lineID: UUID
    public var start: TimeInterval
    public var end: TimeInterval
    /// What it might have been, the reading in use first.
    public var readings: [String]
    /// What rests on it, if anything does.
    public var why: String
    public var id: UUID { lineID }
}

/// Picks the few unclear moments that are worth a person's time.
///
/// An hour of meeting can hold dozens. Asking about all of them would be a chore
/// nobody finishes, so it asks about the ones that something depends on.
public enum UnclearQueue {

    public static func make(session: Session, insights: MeetingInsights?, corrections: Corrections, limit: Int = 8) -> [UnclearMoment] {
        var uses: [UUID: InsightKind] = [:]
        for insight in insights?.insights ?? [] where !insight.isDismissed {
            for id in insight.evidence.flatMap(\.lineIDs) where uses[id] == nil || insight.kind == .commitment { uses[id] = insight.kind }
        }
        let chatter = (insights?.coverage ?? []).filter { $0.status == .smallTalk }
        let names = (session.people ?? []).compactMap { $0.name?.lowercased() }

        return session.transcript.filter { line in
            line.certainty == .unclear && !line.text.trimmingCharacters(in: .whitespaces).isEmpty && !corrections.covers(line)
                && !chatter.contains { $0.start <= line.startMediaTime && line.startMediaTime < $0.end }
        }.map { line -> (moment: UnclearMoment, rank: Int) in
            let words = EvidenceMatcher.plainWords(line.text)
            let (rank, why): (Int, String) = switch uses[line.id] {
            case .commitment: (0, "A promise rests on this")
            case .some: (1, "Something Scribe found rests on this")
            case nil where words.contains(where: EvidenceMatcher.matters): (2, "There is a number or a day in it")
            case nil where words.contains(where: names.contains): (3, "Somebody is named in it")
            case nil: (4, "Scribe was not sure of the words")
            }
            return (UnclearMoment(lineID: line.id, start: line.startMediaTime, end: line.endMediaTime, readings: readings(of: line), why: why), rank)
        }.sorted { ($0.rank, $0.moment.start) < ($1.rank, $1.moment.start) }.prefix(limit).map(\.moment)
    }

    private static func readings(of line: TranscriptSegment) -> [String] {
        var seen: Set<[String]> = [], out: [String] = []
        for text in [line.text] + (line.alternatives ?? []).map(\.text) {
            let words = EvidenceMatcher.plainWords(text)
            if !words.isEmpty, seen.insert(words).inserted { out.append(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        return Array(out.prefix(3))
    }
}

/// What the user said a line really was, kept beside the recording.
///
/// Kept apart from the transcript because the transcript can be made again. A line
/// of the new one has a new id and slightly different times, so a correction finds
/// its line by when it was said and how it sounds.
public struct Corrections: Codable, Sendable, Equatable {
    public struct One: Codable, Sendable, Equatable {
        public var heard: String
        public var said: String
        public var start: TimeInterval
        public var end: TimeInterval
    }

    public private(set) var all: [One] = []

    public init() {}

    public mutating func set(_ said: String, for line: TranscriptSegment) {
        // Correcting a correction still remembers what was first heard, since that is
        // what a later transcript will resemble.
        let earlier = all.first { $0.start == line.startMediaTime && $0.end == line.endMediaTime }
        all.removeAll { $0.start == line.startMediaTime && $0.end == line.endMediaTime }
        all.append(One(heard: earlier?.heard ?? line.text, said: said.trimmingCharacters(in: .whitespacesAndNewlines),
                       start: line.startMediaTime, end: line.endMediaTime))
    }

    public func covers(_ line: TranscriptSegment) -> Bool { all.contains { Self.fits($0, line) } }

    /// - Returns: how many lines changed.
    public func apply(to session: inout Session) -> Int {
        var changed = 0
        for one in all {
            guard let index = session.transcript.indices.filter({ Self.fits(one, session.transcript[$0]) })
                .min(by: { abs(session.transcript[$0].startMediaTime - one.start) < abs(session.transcript[$1].startMediaTime - one.start) }) else { continue }
            var line = session.transcript[index]
            let words = EvidenceMatcher.words(line.text)
            if let part = Self.part(of: line.text, heardAs: one) {
                // Only the words it was about. A new transcript may have more in this line.
                line.text = part.count >= words.count ? one.said : line.text.replacingCharacters(in: words[part.lowerBound].range.lowerBound..<words[part.upperBound - 1].range.upperBound, with: one.said)
                line.romanizedText = nil
                if part.count * 10 >= words.count * 7 { line.certainty = .sure }
            } else if words.map(\.plain) == EvidenceMatcher.plainWords(one.said) { line.certainty = .sure }
            guard line != session.transcript[index] else { continue }
            session.transcript[index] = line
            changed += 1
        }
        return changed
    }

    private static func fits(_ one: One, _ line: TranscriptSegment) -> Bool {
        guard line.startMediaTime < one.end + 1, one.start < line.endMediaTime + 1 else { return false }
        return isSaid(one, in: line.text) || part(of: line.text, heardAs: one) != nil
    }

    private static func isSaid(_ one: One, in text: String) -> Bool {
        (" " + EvidenceMatcher.plainWords(text).joined(separator: " ") + " ").contains(" " + EvidenceMatcher.plainWords(one.said).joined(separator: " ") + " ")
    }

    /// Which words of a line are the ones that were put right. `nil` when they are not in it,
    /// or are right already.
    private static func part(of text: String, heardAs one: One) -> Range<Int>? {
        let words = EvidenceMatcher.words(text), length = EvidenceMatcher.words(one.heard).count, sound = SoundSkeleton.make(one.heard)
        guard length > 0, !words.isEmpty, !isSaid(one, in: text) else { return nil }
        var best: (range: Range<Int>, alike: Double)?
        for count in [length, length - 1, length + 1] where (1...words.count).contains(count) {
            for start in 0...(words.count - count) {
                let alike = SoundSkeleton.similarity(SoundSkeleton.make(String(text[words[start].range.lowerBound..<words[start + count - 1].range.upperBound])), sound)
                if alike >= 0.8, alike > best?.alike ?? 0 { best = (start..<start + count, alike) }
            }
        }
        return best?.range
    }

    // MARK: File

    static func url(_ id: UUID, in store: SessionStore) -> URL { store.directory(for: id).appendingPathComponent("corrections.json") }

    public static func load(_ id: UUID, from store: SessionStore) -> Corrections {
        (try? Data(contentsOf: url(id, in: store))).flatMap { try? JSONDecoder().decode(Corrections.self, from: $0) } ?? Corrections()
    }

    public func save(_ id: UUID, to store: SessionStore) throws {
        try JSONEncoder().encode(self).write(to: Self.url(id, in: store), options: .atomic)
    }
}
