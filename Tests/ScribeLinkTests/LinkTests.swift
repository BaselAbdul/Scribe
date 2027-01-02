import CryptoKit
import Foundation
import Network
import Testing
@testable import ScribeLink

/// A recording going from the phone to the Mac and its results coming back, over a
/// real encrypted connection inside this process.
@Suite("Link", .serialized)
struct LinkTests {

    /// A Mac that was not brought up to date yet has never heard of notes.
    @Test("An answer from an older Mac is understood, and has no notes")
    func olderMac() throws {
        let old = #"{"id":"\#(UUID().uuidString)","stamp":"1","session":"cw==","insights":"aQ=="}"#
        let result = try JSONDecoder().decode(LinkResult.self, from: Data(old.utf8))
        #expect(result.notes == nil && result.session == Data("s".utf8))
    }

    final class Desk: LinkDesk, @unchecked Sendable {
        let folder: URL
        private let lock = NSLock()
        private var log: [LinkManifest] = []
        var known: Set<UUID> = []
        var ready: [LinkResult] = []
        var asked: [UUID: String] = [:]
        init(_ folder: URL) { self.folder = folder }
        var received: [LinkManifest] { lock.withLock { log } }

        func staging(for id: UUID) -> URL { folder.appendingPathComponent(id.uuidString) }
        func has(_ id: UUID) -> Bool { known.contains(id) }
        func received(_ manifest: LinkManifest, in folder: URL) throws { lock.withLock { log.append(manifest) } }
        var decided: [UUID: Data] = [:]
        func results(for ids: [UUID: String], choices: [UUID: Data]) -> [LinkResult] { lock.withLock { asked = ids; decided = choices }; return ready }
    }

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("link-\(UUID().uuidString)")

    func pair() async throws -> (server: LinkServer, desk: Desk, secret: LinkSecret, port: NWEndpoint.Port) {
        let secret = LinkSecret.new(name: "Test Mac"), desk = Desk(root.appendingPathComponent("mac"))
        let server = LinkServer(secrets: [secret], desk: desk, advertises: false)
        return (server, desk, secret, try await server.start())
    }

    func recording(_ files: [String: Data]) throws -> (manifest: LinkManifest, folder: URL) {
        let folder = root.appendingPathComponent("phone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: folder.appendingPathComponent(name)) }
        return (try LinkManifest(id: UUID(), folder: folder, names: files.keys.sorted()), folder)
    }

    static let sound = Data((0..<900_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    @Test("Everything arrives, byte for byte")
    func arrives() async throws {
        let (server, desk, secret, port) = try await pair()
        defer { server.stop() }
        let one = try recording(["session.json": Data("{}".utf8), "mic.m4a": Self.sound])
        let client = try await LinkClient.connect(to: .hostPort(host: "127.0.0.1", port: port), secret: secret, device: "Phone")
        nonisolated(unsafe) var progress: [Double] = []
        #expect(try await client.send(one.manifest, from: one.folder) { progress.append($0) } == .stored)
        client.close()
        #expect(desk.received == [one.manifest])
        #expect(try Data(contentsOf: desk.staging(for: one.manifest.id).appendingPathComponent("mic.m4a")) == Self.sound)
        #expect(progress.last == 1 && progress == progress.sorted())
    }

    @Test("Somebody without the key gets nowhere, and nothing is written")
    func stranger() async throws {
        let (server, desk, secret, port) = try await pair()
        defer { server.stop() }
        var wrong = LinkSecret.new(name: "Test Mac")
        wrong.id = secret.id
        await #expect(throws: (any Error).self) { try await LinkClient.connect(to: .hostPort(host: "127.0.0.1", port: port), secret: wrong, device: "Stranger") }
        #expect(desk.received.isEmpty && !FileManager.default.fileExists(atPath: desk.folder.path))
    }

    @Test("What the Mac has already is not sent again, and half a recording carries on")
    func resumes() async throws {
        let (server, desk, secret, port) = try await pair()
        defer { server.stop() }
        let one = try recording(["session.json": Data("{}".utf8), "mic.m4a": Self.sound])
        try FileManager.default.createDirectory(at: desk.staging(for: one.manifest.id), withIntermediateDirectories: true)
        try Self.sound.write(to: desk.staging(for: one.manifest.id).appendingPathComponent("mic.m4a"))
        let client = try await LinkClient.connect(to: .hostPort(host: "127.0.0.1", port: port), secret: secret, device: "Phone")
        // The phone's own copy is gone, so this can only work if it is not asked for.
        try FileManager.default.removeItem(at: one.folder.appendingPathComponent("mic.m4a"))
        #expect(try await client.send(one.manifest, from: one.folder) { _ in } == .stored)

        desk.known = [one.manifest.id]
        #expect(try await client.send(one.manifest, from: one.folder) { _ in } == .alreadyThere)
        client.close()
    }

    @Test("A name that points outside the folder is refused", arguments: ["../evil.json", "/etc/passwd", "a/b.m4a", ".hidden", "run.sh", "x\u{0}.m4a", ""])
    func escaping(_ name: String) {
        #expect(!LinkManifest.isAllowed(name))
        #expect(LinkManifest.isAllowed("session.json") && LinkManifest.isAllowed("notes.json") && LinkManifest.isAllowed("microphone.m4a"))
    }

    @Test("A file that changed on the way is not kept")
    func damaged() async throws {
        let (server, desk, secret, port) = try await pair()
        defer { server.stop() }
        var one = try recording(["mic.m4a": Self.sound])
        one.manifest.files[0].checksum = String(repeating: "0", count: 64)
        let client = try await LinkClient.connect(to: .hostPort(host: "127.0.0.1", port: port), secret: secret, device: "Phone")
        await #expect(throws: (any Error).self) { try await client.send(one.manifest, from: one.folder) { _ in } }
        client.close()
        #expect(desk.received.isEmpty && !FileManager.default.fileExists(atPath: desk.staging(for: one.manifest.id).appendingPathComponent("mic.m4a").path))
    }

    @Test("Results come back for what was asked about")
    func results() async throws {
        let (server, desk, secret, port) = try await pair()
        defer { server.stop() }
        let id = UUID()
        desk.ready = [LinkResult(id: id, stamp: "2", session: Data("s".utf8), insights: Data("i".utf8), notes: Data("n".utf8))]
        let client = try await LinkClient.connect(to: .hostPort(host: "127.0.0.1", port: port), secret: secret, device: "Phone")
        #expect(try await client.results(for: [id: "1"], choices: [id: Data("ticked".utf8)]) == desk.ready && desk.asked == [id: "1"])
        #expect(desk.decided == [id: Data("ticked".utf8)])
        client.close()
    }

    @Test("The code on the Mac's screen carries the whole key, and nothing else passes for one")
    func code() throws {
        let secret = LinkSecret.new(name: "Basel’s Mac & more")
        #expect(LinkSecret(url: secret.url) == secret && secret.key.count == 32)
        for bad in ["scribe-link://pair", "scribe-link://pair?i=x&n=y&k=z", "https://example.com/pair?k=1", "scribe-link://pair?i=\(UUID())&n=Mac&k=AAAA"] { #expect(LinkSecret(url: URL(string: bad)!) == nil) }
    }

    /// The Mac is asleep, or its app hangs. The phone has to be able to give up, or it never
    /// tries again.
    @Test("A Mac that is connected and says nothing is given up on, and stopping stops at once")
    func silence() async throws {
        let secret = LinkSecret.new(name: "Quiet Mac"), listener = try NWListener(using: LinkWire.parameters([secret]))
        nonisolated(unsafe) var open: [NWConnection] = []
        listener.newConnectionHandler = { open.append($0); $0.start(queue: .global()) }
        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume(returning: listener.port!) } }
            listener.start(queue: .global())
        }
        defer { listener.cancel() }
        let clock = ContinuousClock()
        let waited = await clock.measure { await #expect(throws: (any Error).self) { try await LinkClient.connect(to: .hostPort(host: "127.0.0.1", port: port), secret: secret, device: "Phone", patience: 1) } }
        #expect(waited < .seconds(5), "\(waited)")

        let asking = Task { try await LinkClient.connect(to: .hostPort(host: "127.0.0.1", port: port), secret: secret, device: "Phone", patience: 60) }
        try await Task.sleep(for: .milliseconds(500))
        let stopped = await clock.measure { asking.cancel(); _ = await asking.result }
        #expect(stopped < .seconds(2), "\(stopped)")
    }
}
