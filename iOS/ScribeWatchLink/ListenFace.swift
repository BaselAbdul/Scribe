import Foundation

/// What the watch face and the controls need to know about listening.
struct ListenFace: Codable, Sendable, Equatable {
    var isListening: Bool
    var isPaused: Bool
    /// The system counts from here by itself, so the time is right while the app
    /// sleeps.
    var countsFrom: Date?
    var endsAt: Date?
    var writtenAt: Date

    static let idle = ListenFace(isListening: false, isPaused: false, countsFrom: nil, endsAt: nil, writtenAt: .distantPast)

    private static let key = "scribe.watch.listening"
    private static var store: UserDefaults? { UserDefaults(suiteName: ComplicationStore.appGroup) }

    static func write(_ face: ListenFace) {
        guard let data = try? WatchLink.encoder.encode(face) else { return }
        store?.set(data, forKey: key)
    }

    static func read() -> ListenFace {
        store?.data(forKey: key).flatMap { try? WatchLink.decoder.decode(ListenFace.self, from: $0) } ?? .idle
    }
}

/// Opens the watch app and starts it listening.
enum ListenLink {
    static let start = URL(string: "scribe-watch://listen")!
    static let stop = URL(string: "scribe-watch://stop")!
}

/// The names under which parts, notes and answers travel.
enum ListenWire {
    static let part = "listen.part", note = "listen.note", receipt = "listen.receipt", noteReceipt = "listen.noteReceipt"

    struct Receipt: Codable, Sendable, Equatable {
        var recording: UUID
        var index: Int
        var checksum: String
    }

    static func pack<T: Encodable>(_ value: T, as key: String) -> [String: Any] { (try? WatchLink.encoder.encode(value)).map { [key: $0] } ?? [:] }
    static func unpack<T: Decodable>(_ type: T.Type, _ key: String, from message: [String: Any]) -> T? {
        (message[key] as? Data).flatMap { try? WatchLink.decoder.decode(type, from: $0) }
    }
}
