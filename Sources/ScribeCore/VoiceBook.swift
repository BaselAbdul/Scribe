import Foundation

/// Voices the user has put a name to, so that they can be recognised next time.
///
/// Off unless it is switched on, because a voice print is personal data about
/// somebody who is not the user. It is kept on this Mac, outside the recordings, and
/// only ever leads to a question: "Is this Rishi?"
public struct VoiceBook: Codable, Sendable, Equatable {
    /// How alike two voices must be to be suggested, and how much more alike than the
    /// next name. Both strict: a wrong name in a meeting is worse than none.
    static let alike: Float = 0.75, apart: Float = 0.12
    private static let printsEach = 8, meetingsKept = 20

    private struct Named: Codable, Sendable, Equatable { var name: String; var prints: [[Float]] }
    private struct Meeting: Codable, Sendable, Equatable { var id: UUID; var voices: [String: [Float]] }

    private var named: [Named] = []
    /// Voices of recent meetings, waiting to be named.
    private var recent: [Meeting] = []

    public init() {}

    public var names: [String] { named.map(\.name).sorted() }

    public mutating func heard(_ voices: [String: [Float]], in session: UUID) {
        recent.removeAll { $0.id == session }
        recent.append(Meeting(id: session, voices: voices))
        recent = Array(recent.suffix(Self.meetingsKept))
    }

    public mutating func named(_ person: String, _ name: String, in session: UUID) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let voice = recent.first(where: { $0.id == session })?.voices[person] else { return }
        let index = named.firstIndex { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame } ?? { named.append(Named(name: name, prints: [])); return named.count - 1 }()
        named[index].prints = Array((named[index].prints + [voice]).suffix(Self.printsEach))
    }

    public func suggestion(for person: String, in session: UUID) -> String? {
        guard let voice = recent.first(where: { $0.id == session })?.voices[person] else { return nil }
        let ranked = named.map { one in (one.name, one.prints.map { Self.likeness($0, voice) }.max() ?? 0) }.sorted { $0.1 > $1.1 }
        guard let best = ranked.first, best.1 >= Self.alike, best.1 - (ranked.dropFirst().first?.1 ?? 0) >= Self.apart else { return nil }
        return best.0
    }

    /// Removes a person's voice, wherever it is.
    public mutating func forget(_ name: String) {
        let prints = named.filter { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }.flatMap(\.prints)
        named.removeAll { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        for index in recent.indices { recent[index].voices = recent[index].voices.filter { voice in !prints.contains { Self.likeness($0, voice.value) >= Self.alike } } }
    }

    /// The meeting is gone, and with it how people sounded there.
    public mutating func forgetMeeting(_ session: UUID) { recent.removeAll { $0.id == session } }

    static func likeness(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, one: Float = 0, other: Float = 0
        for i in a.indices { dot += a[i] * b[i]; one += a[i] * a[i]; other += b[i] * b[i] }
        return one > 0 && other > 0 ? dot / (one * other).squareRoot() : 0
    }

    /// One print for each voice, the longer turns counting for more.
    public static func prints(of turns: [VoiceTurn]) -> [String: [Float]] {
        var sums: [String: (print: [Float], time: Float)] = [:]
        for turn in turns where turn.voiceID != SessionPerson.someoneID {
            guard let print = turn.print, !print.isEmpty else { continue }
            let time = Float(turn.end - turn.start), known = sums[turn.voiceID] ?? ([Float](repeating: 0, count: print.count), 0)
            guard known.print.count == print.count else { continue }
            sums[turn.voiceID] = (zip(known.print, print).map { $0 + $1 * time }, known.time + time)
        }
        return sums.compactMapValues { sum in sum.time > 0 ? sum.print.map { $0 / sum.time } : nil }
    }

    // MARK: File

    public static func load(from url: URL) -> VoiceBook { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(VoiceBook.self, from: $0) } ?? VoiceBook() }

    /// Readable by its owner and nobody else.
    public func save(to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
