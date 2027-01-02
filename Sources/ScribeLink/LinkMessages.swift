import CryptoKit
import Foundation

/// What two of the user's own devices share so that they know each other.
///
/// Shown once as a code on the Mac's screen and read by the phone's camera, so it never
/// travels over any network. Whoever does not have it cannot connect.
public struct LinkSecret: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    var key: Data

    public static func new(name: String) -> LinkSecret {
        LinkSecret(id: UUID(), name: name, key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    init(id: UUID, name: String, key: Data) {
        self.id = id
        self.name = name
        self.key = key
    }

    public static let scheme = "scribe-link"

    public var url: URL {
        var link = URLComponents()
        link.scheme = Self.scheme
        link.host = "pair"
        link.queryItems = [URLQueryItem(name: "i", value: id.uuidString), URLQueryItem(name: "n", value: name),
                           URLQueryItem(name: "k", value: key.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_"))]
        return link.url!
    }

    public init?(url: URL) {
        guard url.scheme == Self.scheme, url.host() == "pair", let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let id = value("i").flatMap(UUID.init(uuidString:)), let name = value("n"), !name.isEmpty,
              let key = value("k").flatMap({ Data(base64Encoded: $0.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")) }), key.count == 32 else { return nil }
        self.init(id: id, name: String(name.prefix(80)), key: key)
    }
}

/// A recording's files, and how to tell that they arrived whole.
public struct LinkManifest: Codable, Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        public var name: String
        public var size: Int
        public var checksum: String
    }

    public var id: UUID
    public var files: [File]

    public init(id: UUID, folder: URL, names: [String]) throws {
        self.id = id
        files = try names.filter(Self.isAllowed).map { name in
            let url = folder.appendingPathComponent(name)
            return File(name: name, size: (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0, checksum: try Self.checksum(of: url))
        }
    }

    var bytes: Int { files.reduce(0) { $0 + $1.size } }

    /// The details and the sound, by plain names. Whatever else a name says, it is not
    /// going to be written anywhere.
    public static func isAllowed(_ name: String) -> Bool {
        guard name.count <= 100, !name.hasPrefix("."), name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_. ".contains($0)) }) else { return false }
        return name == "session.json" || name == "notes.json" || name.hasSuffix(".m4a")
    }

    static func checksum(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let piece = try file.read(upToCount: 1 << 20), !piece.isEmpty { hash.update(data: piece) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// A recording as the Mac has improved it.
public struct LinkResult: Codable, Sendable, Equatable {
    public var id: UUID
    /// Changes when either of the others does.
    public var stamp: String
    /// `session.json` as it is on the Mac.
    public var session: Data
    public var insights: Data?
    /// What the user wrote down during it. Absent from a Mac that does not know about notes.
    public var notes: Data?
    /// The recording was deleted there.
    public var isGone: Bool { session.isEmpty }
    public static func gone(_ id: UUID) -> LinkResult { LinkResult(id: id, stamp: "", session: Data(), insights: nil) }

    public init(id: UUID, stamp: String, session: Data, insights: Data?, notes: Data? = nil) {
        self.id = id
        self.stamp = stamp
        self.session = session
        self.insights = insights
        self.notes = notes
    }
}

enum LinkMessage: Codable {
    case hello(device: String)
    case welcome
    case offer(LinkManifest)
    case want([String])
    /// The bytes come straight after.
    case file(name: String, size: Int)
    case stored
    case alreadyThere
    /// What the phone has, and what its user decided about any of it.
    case ask([UUID: String], choices: [UUID: Data])
    case results([LinkResult])
    case refused(String)
}

public enum LinkError: Error, Equatable {
    case notReachable
    case notPaired
    case closed
    case refused(String)

    public var explanation: String {
        switch self {
        case .notReachable: "Your Mac could not be found. Make sure Scribe is open there and that both are on the same Wi-Fi."
        case .notPaired: "Your Mac did not recognise this iPhone. Pair them again."
        case .closed: "The connection to your Mac was lost. It carries on from where it was next time."
        case .refused(let why): why
        }
    }
}
