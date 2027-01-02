import Foundation
import ScribeCore
@testable import ScribeInsight
@testable import ScribeMind

/// Stands in for the model, and says exactly what a test needs it to say.
struct Scripted: ThinkingModel {
    let id = "scripted"
    let answer: @Sendable (_ system: String, _ user: String) throws -> String

    func reply(system: String, user: String, schema: String, window: Int) async throws -> Data {
        // The first argument is everything the model was told, wherever it was put.
        Data(try answer(system + "\n" + user, user).utf8)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Int] = [:]
    @discardableResult func add(_ key: String) -> Int { lock.withLock { values[key, default: 0] += 1; return values[key]! } }
    subscript(_ key: String) -> Int { lock.withLock { values[key] ?? 0 } }
}

enum Sample {
    static let people = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1"),
                         SessionPerson(id: "speaker-2", name: "Sana")]

    static func meeting(_ lines: [(String, String)], unclear: Set<Int> = [], gap: Double = 5) -> MeetingText {
        MeetingText(lines: lines.enumerated().map { index, line in
            EvidenceLine(id: UUID(), text: line.1, start: Double(index) * gap, end: Double(index) * gap + gap - 1,
                         origin: line.0 == "screen" ? .screen : .speech, speakerID: line.0 == "screen" ? nil : line.0,
                         isUnclear: unclear.contains(index))
        }, people: people, duration: Double(lines.count) * gap,
                    // Wednesday 30 December 2026.
                    startedAt: Date(timeIntervalSince1970: 1_798_621_200), speech: nil)
    }

    static func item(_ kind: String, _ text: String, _ quote: String, owner: String = "unassigned", due: String = "") -> String {
        let object = ["kind": kind, "text": text, "quote": quote, "owner": owner, "due": due]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    /// What a part was about.
    static let part = #"{"title":"The release","gist":"They talked about the release.","kind":"work"}"#

    static func items(_ items: [String]) -> String { "{\"items\":[\(items.joined(separator: ","))]}" }
}
