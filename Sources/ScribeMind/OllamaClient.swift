import Foundation

/// Talks to a model running in Ollama on this Mac.
///
/// The address is a constant and there is no setting for it, because "your meetings
/// are read on this Mac" has to be true by construction and not by configuration.
public struct OllamaClient: ThinkingModel {
    public static let address = URL(string: "http://127.0.0.1:11434")!
    public static let defaultModel = "gemma4:12b"

    public let id: String
    private let session: URLSession, downloads: URLSession
    /// Room left for the answer. The longest useful one in a meeting of 49 minutes had 1,247
    /// tokens. Once in most meetings the model repeats itself until it is stopped, and with
    /// 4,096 that took over a minute.
    static let answer = 2_560
    private let growth = Growth()

    /// How many questions go by before its size is looked at.
    static let looksEvery = 12
    /// Ollama keeps every part it has read in memory, and never lets one go. What it may
    /// take on top of the model itself. Starting again costs about as much as one question.
    private static let allowance: Int64 = ProcessInfo.processInfo.physicalMemory > 20_000_000_000 ? 5_500_000_000 : 3_500_000_000
    private final class Growth: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        func isTimeToLook() -> Bool { lock.withLock { defer { asked += 1 }; return asked > 0 && asked % OllamaClient.looksEvery == 0 } }
    }

    private func startAfreshIfGrown() async {
        struct Models: Decodable { struct Model: Decodable { var name: String; var size: Int64? }; var models: [Model] }
        func size(_ path: String) async -> Int64? {
            guard let (data, status) = try? await send(path, nil), status == 200 else { return nil }
            return (try? JSONDecoder().decode(Models.self, from: data))?.models.first { $0.name == id || $0.name == "\(id):latest" }?.size
        }
        guard let now = await size("/api/ps"), let itself = await size("/api/tags"), now > itself + Self.allowance else { return }
        await unload()
    }

    public init(model: String = Self.defaultModel) {
        self.init(model: model, configuration: .ephemeral)
    }

    init(model: String, configuration: URLSessionConfiguration) {
        id = model
        // Reading an hour takes a while on battery, and nothing is sent back until
        // the end, so a long silence is normal.
        configuration.timeoutIntervalForRequest = 900
        configuration.timeoutIntervalForResource = 1_800
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: StaysHere(), delegateQueue: nil)
        // Gigabytes, over whatever line there is.
        let patient = configuration.copy() as! URLSessionConfiguration
        patient.timeoutIntervalForResource = 86_400
        downloads = URLSession(configuration: patient, delegate: StaysHere(), delegateQueue: nil)
    }

    public func reply(system: String, user: String, schema: String, window: Int) async throws -> Data {
        // Whatever does not fit is dropped from the front, silently: first the rules,
        // then the start of the meeting. So it is counted before and checked after.
        let room = min(Self.answer, window / 2)
        guard (Double(system.utf8.count) + Double(user.unicodeScalars.count)) / 6 <= Double(window - room) else { throw MindError.tooLong }

        if growth.isTimeToLook() { await startAfreshIfGrown() }
        let format = try JSONSerialization.jsonObject(with: Data(schema.utf8))
        let body: [String: Any] = [
            "model": id, "stream": false, "think": false, "format": format, "keep_alive": "5m",
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "options": ["num_ctx": window, "num_predict": room, "temperature": 0, "seed": 7],
        ]
        let (data, status) = try await send("/api/chat", body)
        if status == 404 { throw MindError.unavailable(.modelMissing(id)) }
        struct Reply: Decodable {
            struct Message: Decodable { var content: String }
            var message: Message
            var prompt_eval_count: Int?
            var done_reason: String?
        }
        guard status == 200, let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw MindError.badReply }
        if let read = reply.prompt_eval_count, read >= window - 1 { throw MindError.tooLong }
        guard reply.done_reason != "length" else { throw MindError.badReply }
        return Data(reply.message.content.utf8)
    }

    public func health() async -> Health {
        guard let (data, status) = try? await send("/api/tags", nil), status == 200 else {
            return Self.isInstalled ? .notRunning : .notInstalled
        }
        struct Tags: Decodable { struct Model: Decodable { var name: String }; var models: [Model] }
        let names = (try? JSONDecoder().decode(Tags.self, from: data))?.models.map(\.name) ?? []
        return names.contains(id) || names.contains("\(id):latest") ? .ready : .modelMissing(id)
    }

    /// Gives back the memory the model was using, at once.
    public func unload() async {
        _ = try? await send("/api/generate", ["model": id, "keep_alive": 0])
    }

    /// Whether a model of this name is there.
    public func isReady() async -> Bool { await health() == .ready }

    /// Has Ollama download the model, so that nobody has to open Terminal. Scribe itself still
    /// speaks to nobody but this Mac. Goes on where it stopped when it is asked again.
    ///
    /// - Parameter progress: how much of it is there, from 0 to 1.
    public func pull(progress: @Sendable (Double) -> Void) async throws {
        var request = URLRequest(url: Self.address.appending(path: "/api/pull"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": id, "stream": true])
        struct Line: Decodable { var status, error, digest: String?; var total, completed: Int64? }
        var parts: [String: (total: Int64, done: Int64)] = [:], isDone = false
        do {
            let (bytes, response) = try await downloads.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MindError.badReply }
            for try await text in bytes.lines {
                guard let line = try? JSONDecoder().decode(Line.self, from: Data(text.utf8)) else { continue }
                if line.error != nil { throw MindError.badReply }
                if let digest = line.digest, let total = line.total { parts[digest] = (total, max(line.completed ?? 0, parts[digest]?.done ?? 0)) }
                let total = parts.values.reduce(0) { $0 + $1.total }
                if total > 0 { progress(Double(parts.values.reduce(0) { $0 + $1.done }) / Double(total)) }
                if line.status == "success" { isDone = true }
            }
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw [.cannotConnectToHost, .networkConnectionLost, .cannotFindHost].contains(error.code) ? MindError.unavailable(.notRunning) : MindError.badReply
        }
        try Task.checkCancellation()
        guard isDone else { throw MindError.badReply }
    }

    /// Gives Ollama a model from files on this Mac, so that nobody has to open Terminal.
    ///
    /// - Parameter files: each with its checksum, which is what Ollama calls it by.
    public func create(from files: [(url: URL, sha256: String)]) async throws {
        for file in files {
            var request = URLRequest(url: Self.address.appending(path: "/api/blobs/sha256:\(file.sha256)"))
            request.httpMethod = "HEAD"
            if let (_, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 { continue }
            request.httpMethod = "POST"
            let (_, response) = try await session.upload(for: request, fromFile: file.url)
            guard [200, 201].contains((response as? HTTPURLResponse)?.statusCode ?? 0) else { throw MindError.badReply }
        }
        let (_, status) = try await send("/api/create", ["model": id, "stream": false, "files": Dictionary(files.map { ($0.url.lastPathComponent, "sha256:" + $0.sha256) }, uniquingKeysWith: { a, _ in a })])
        guard status == 200 else { throw MindError.badReply }
    }

    /// Places in the space of meanings, for texts or for sounds.
    fileprivate func embed(_ input: [Any]) async throws -> [[Float]] {
        guard !input.isEmpty else { return [] }
        let (data, status) = try await send("/api/embed", ["model": id, "input": input, "keep_alive": "1m"])
        if status == 404 { throw MindError.unavailable(.modelMissing(id)) }
        struct Reply: Decodable { var embeddings: [[Float]] }
        guard status == 200, let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.embeddings.count == input.count else { throw MindError.badReply }
        return reply.embeddings
    }

    private static var isInstalled: Bool {
        ["/Applications/Ollama.app", "/opt/homebrew/bin/ollama", "/usr/local/bin/ollama"].contains { FileManager.default.fileExists(atPath: $0) }
    }

    private func send(_ path: String, _ body: [String: Any]?) async throws -> (Data, Int) {
        var request = URLRequest(url: Self.address.appending(path: path))
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else {
            request.timeoutInterval = 5
        }
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            if [.cannotConnectToHost, .networkConnectionLost, .cannotFindHost].contains(error.code) {
                throw MindError.unavailable(Self.isInstalled ? .notRunning : .notInstalled)
            }
            throw MindError.badReply
        }
    }

    /// Refuses to be sent anywhere else, whatever answers on that port.
    private final class StaysHere: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

/// EmbeddingGemma 2, which puts a sentence and the sound of it near each other, whatever
/// language either is in.
public struct OllamaMeaning: MeaningModel {
    public static let name = "scribe-meaning"
    private let client: OllamaClient
    public init(model: String = Self.name) { client = OllamaClient(model: model) }

    public func words(_ texts: [String]) async throws -> [[Float]] { try await client.embed(texts) }
    public func sounds(_ clips: [Data]) async throws -> [[Float]] { try await client.embed(clips.map { ["audio": $0.base64EncodedString()] }) }
    public func isReady() async -> Bool { await client.isReady() }
    public func unload() async { await client.unload() }
    public func create(from files: [(url: URL, sha256: String)]) async throws { try await client.create(from: files) }
}
