import Foundation
import Network

/// One encrypted connection, as something that can be awaited.
final class LinkWire: @unchecked Sendable {
    private let connection: NWConnection
    private static let mostJSON = 64 << 20

    /// How long the other end may say nothing before it is taken to be gone.
    private let patience: Double

    init(_ connection: NWConnection, patience: Double = 90) {
        self.connection = connection
        self.patience = patience
    }

    /// TLS with a key both ends already have. No certificates, no authority, and nobody
    /// in the middle.
    static func parameters(_ secrets: [LinkSecret]) -> NWParameters {
        let tls = NWProtocolTLS.Options(), options = tls.securityProtocolOptions
        for secret in secrets {
            let key = secret.key.withUnsafeBytes { DispatchData(bytes: $0) }, name = Data(secret.id.uuidString.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
            sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, name as __DispatchData)
        }
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        let parameters = NWParameters(tls: tls, tcp: tcp)
        // Between the user's own devices, in the same place. Never over a mobile network.
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.includePeerToPeer = true
        return parameters
    }

    func open(within seconds: Double) async throws {
        let connection = connection
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                        nonisolated(unsafe) var isDone = false
                        connection.stateUpdateHandler = { state in
                            guard !isDone else { return }
                            switch state {
                            case .ready: isDone = true; done.resume()
                            case .failed(let error): isDone = true; done.resume(throwing: Self.meaning(of: error))
                            case .waiting(let error): if case .tls = error { isDone = true; done.resume(throwing: LinkError.notPaired) }
                            case .cancelled: isDone = true; done.resume(throwing: LinkError.notReachable)
                            default: break
                            }
                        }
                        connection.start(queue: DispatchQueue(label: "scribe.link"))
                    }
                } onCancel: { connection.cancel() }
            }
            group.addTask { try await Task.sleep(for: .seconds(seconds)); throw LinkError.notReachable }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private static func meaning(of error: NWError) -> LinkError {
        if case .tls = error { return .notPaired }
        return .notReachable
    }

    func close() { connection.cancel() }

    /// Waits for the network, and not for ever.
    ///
    /// Closing the connection is what ends the wait: whatever was waiting on it is then told
    /// so, once. That is also how a stopped task gets out.
    private func waiting<T>(_ start: (CheckedContinuation<T, any Error>) -> Void) async throws -> T {
        try Task.checkCancellation()
        let connection = connection, patience = patience
        let watch = Task { try await Task.sleep(for: .seconds(patience)); connection.cancel() }
        defer { watch.cancel() }
        do { return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { start($0) } } onCancel: { connection.cancel() } } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    // MARK: Sending

    func send(_ message: LinkMessage) async throws {
        let body = try JSONEncoder().encode(message)
        var frame = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        frame.append(body)
        try await push(frame)
    }

    func push(_ data: Data) async throws {
        try await waiting { (done: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if error != nil { done.resume(throwing: LinkError.closed) } else { done.resume() }
            })
        }
    }

    // MARK: Receiving

    func receive() async throws -> LinkMessage {
        let head = try await pull(exactly: 4), length = head.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= Self.mostJSON else { throw LinkError.closed }
        return try JSONDecoder().decode(LinkMessage.self, from: await pull(exactly: length))
    }

    func pull(exactly count: Int) async throws -> Data {
        var data = Data()
        while data.count < count { data.append(try await pull(atMost: count - data.count)) }
        return data
    }

    func pull(atMost count: Int) async throws -> Data {
        try await waiting { (done: CheckedContinuation<Data, any Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: min(count, 1 << 18)) { data, _, isComplete, error in
                if let data, !data.isEmpty { done.resume(returning: data) } else { _ = isComplete; _ = error; done.resume(throwing: LinkError.closed) }
            }
        }
    }
}
