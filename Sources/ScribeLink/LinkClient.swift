import Foundation
import Network

/// The phone's end.
public final class LinkClient: Sendable {
    public enum Outcome: Equatable, Sendable { case stored, alreadyThere }

    private let wire: LinkWire
    private init(_ wire: LinkWire) { self.wire = wire }

    public static func connect(to endpoint: NWEndpoint, secret: LinkSecret, device: String, patience: Double = 90) async throws -> LinkClient {
        let wire = LinkWire(NWConnection(to: endpoint, using: LinkWire.parameters([secret])), patience: patience)
        do {
            try await wire.open(within: 8)
            try await wire.send(.hello(device: device))
            guard case .welcome = try await wire.receive() else { throw LinkError.notPaired }
            return LinkClient(wire)
        } catch {
            wire.close()
            throw error
        }
    }

    /// Looks for the paired Mac on the network it is on now.
    public static func find(_ secret: LinkSecret, device: String, within seconds: Double = 5) async throws -> LinkClient {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: LinkServer.service, domain: nil), using: parameters)
        defer { browser.cancel() }
        let found: AsyncStream<NWEndpoint> = AsyncStream { stream in
            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    if case .service(let name, _, _, _) = result.endpoint, name.hasPrefix(secret.id.uuidString) { stream.yield(result.endpoint) }
                }
            }
            browser.stateUpdateHandler = { if case .failed = $0 { stream.finish() } }
            browser.start(queue: DispatchQueue(label: "scribe.link.browser"))
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { stream.finish() }
        }
        for await endpoint in found { return try await connect(to: endpoint, secret: secret, device: device) }
        throw LinkError.notReachable
    }

    public func send(_ manifest: LinkManifest, from folder: URL, progress: @Sendable (Double) -> Void) async throws -> Outcome {
        try await wire.send(.offer(manifest))
        switch try await wire.receive() {
        case .alreadyThere: progress(1); return .alreadyThere
        case .refused(let why): throw LinkError.refused(why)
        case .want(let names):
            let files = manifest.files.filter { names.contains($0.name) }, total = Double(max(1, files.reduce(0) { $0 + $1.size }))
            var sent = 0
            for file in files {
                try Task.checkCancellation()
                try await wire.send(.file(name: file.name, size: file.size))
                let handle = try FileHandle(forReadingFrom: folder.appendingPathComponent(file.name))
                defer { try? handle.close() }
                var left = file.size
                while left > 0 {
                    guard let piece = try handle.read(upToCount: min(left, 1 << 18)), !piece.isEmpty else { throw LinkError.refused("This recording changed while it was being sent. Try again.") }
                    try await wire.push(piece)
                    left -= piece.count
                    sent += piece.count
                    progress(min(0.99, Double(sent) / total))
                }
            }
            switch try await wire.receive() {
            case .stored: progress(1); return .stored
            case .refused(let why): throw LinkError.refused(why)
            default: throw LinkError.closed
            }
        default: throw LinkError.closed
        }
    }

    /// - Parameter ids: what this phone has, with the stamp of what it was last given.
    ///   - choices: its insights, for the ones that were changed on it.
    public func results(for ids: [UUID: String], choices: [UUID: Data] = [:]) async throws -> [LinkResult] {
        try await wire.send(.ask(ids, choices: choices))
        guard case .results(let results) = try await wire.receive() else { throw LinkError.closed }
        return results
    }

    public func close() { wire.close() }
}
