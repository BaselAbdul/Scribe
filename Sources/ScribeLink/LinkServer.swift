import CryptoKit
import Foundation
import Network
import os

/// What the Mac does with what arrives.
public protocol LinkDesk: AnyObject, Sendable {
    /// Where a recording is put together, before it is one.
    func staging(for id: UUID) -> URL
    func has(_ id: UUID) -> Bool
    /// Everything is there and every checksum is right.
    func received(_ manifest: LinkManifest, in folder: URL) throws
    /// What is newer here than what the phone has, after taking in what was ticked off
    /// there.
    func results(for ids: [UUID: String], choices: [UUID: Data]) -> [LinkResult]
}

/// Listens for the user's own phone on the home network.
public final class LinkServer: @unchecked Sendable {
    public static let service = "_scribe-link._tcp"

    private let log = Logger(subsystem: "com.scribe.link", category: "Server")
    private let secrets: [LinkSecret]
    private weak var desk: (any LinkDesk)?
    private let advertises: Bool
    private let lock = NSLock()
    private var listener: NWListener?
    private var open: [ObjectIdentifier: LinkWire] = [:]

    public init(secrets: [LinkSecret], desk: any LinkDesk, advertises: Bool = true) {
        self.secrets = secrets
        self.desk = desk
        self.advertises = advertises
    }

    @discardableResult
    public func start() async throws -> NWEndpoint.Port {
        let listener = try NWListener(using: LinkWire.parameters(secrets))
        // The name says which Mac this is to a phone that knows it, and nothing to
        // anybody else.
        if advertises, let secret = secrets.first { listener.service = NWListener.Service(name: secret.id.uuidString, type: Self.service) }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let wire = LinkWire(connection)
            self.lock.withLock { self.open[ObjectIdentifier(wire)] = wire }
            Task { [weak self] in
                do { try await wire.open(within: 10); try await self?.serve(wire) } catch { self?.log.info("a connection ended: \(String(describing: error), privacy: .public)") }
                wire.close()
                self?.forget(wire)
            }
        }
        return try await withCheckedThrowingContinuation { done in
            nonisolated(unsafe) var isDone = false
            listener.stateUpdateHandler = { state in
                guard !isDone else { return }
                switch state {
                case .ready: isDone = true; done.resume(returning: listener.port ?? .any)
                case .failed(let error): isDone = true; done.resume(throwing: error)
                default: break
                }
            }
            lock.withLock { self.listener = listener }
            listener.start(queue: DispatchQueue(label: "scribe.link.server"))
        }
    }

    public func stop() {
        let wires = lock.withLock { () -> [LinkWire] in
            listener?.cancel()
            listener = nil
            defer { open = [:] }
            return Array(open.values)
        }
        for wire in wires { wire.close() }
    }

    private func forget(_ wire: LinkWire) { lock.withLock { open[ObjectIdentifier(wire)] = nil } }

    // MARK: One phone

    private func serve(_ wire: LinkWire) async throws {
        guard case .hello(let device) = try await wire.receive() else { throw LinkError.closed }
        log.notice("connected: \(device.count, privacy: .public) letters of a name")
        try await wire.send(.welcome)
        while let desk {
            switch try await wire.receive() {
            case .offer(let manifest): try await take(manifest, from: wire, for: desk)
            case .ask(let ids, let choices): try await wire.send(.results(desk.results(for: ids, choices: choices)))
            default: throw LinkError.closed
            }
        }
    }

    private func take(_ manifest: LinkManifest, from wire: LinkWire, for desk: any LinkDesk) async throws {
        guard !manifest.files.isEmpty, manifest.files.count <= 16, manifest.files.allSatisfy({ LinkManifest.isAllowed($0.name) && $0.size >= 0 }) else {
            return try await wire.send(.refused("That recording could not be understood."))
        }
        if desk.has(manifest.id) { return try await wire.send(.alreadyThere) }
        let folder = desk.staging(for: manifest.id)
        let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? .max
        guard manifest.bytes < free - 500_000_000 else { return try await wire.send(.refused("There is not enough room on your Mac for this recording.")) }

        let missing = manifest.files.filter { file in (try? LinkManifest.checksum(of: folder.appendingPathComponent(file.name))) != file.checksum }
        try await wire.send(.want(missing.map(\.name)))
        for file in missing {
            guard case .file(let name, let size) = try await wire.receive(), name == file.name, size == file.size else { throw LinkError.closed }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let part = folder.appendingPathComponent("arriving.part")
            FileManager.default.createFile(atPath: part.path, contents: nil)
            let handle = try FileHandle(forWritingTo: part)
            var left = size, hash = SHA256()
            do {
                while left > 0 {
                    let piece = try await wire.pull(atMost: left)
                    try handle.write(contentsOf: piece)
                    hash.update(data: piece)
                    left -= piece.count
                }
                try handle.close()
            } catch {
                try? handle.close()
                try? FileManager.default.removeItem(at: part)
                throw error
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == file.checksum else {
                try? FileManager.default.removeItem(at: part)
                return try await wire.send(.refused("A file was damaged on the way. Try again."))
            }
            let place = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: place)
            try FileManager.default.moveItem(at: part, to: place)
        }
        do {
            try desk.received(manifest, in: folder)
            try await wire.send(.stored)
        } catch { try await wire.send(.refused("Your Mac could not save this recording: \(error.localizedDescription)")) }
    }
}
