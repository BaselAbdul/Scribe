import Foundation

/// Talks to a model running in Ollama on this Mac.
///
/// The address is a constant and there is no setting for it, because "your meetings
/// are read on this Mac" has to be true by construction and not by configuration.
public struct OllamaClient: ThinkingModel {
    public static let address = URL(string: "http://127.0.0.1:11434")!
    public static let defaultModel = "gemma4:12b"

    public let id: String
    private let session: URLSession
    /// Room left for the answer.
    private static let answer = 4_096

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
    }

    public func reply(system: String, user: String, schema: String, window: Int) async throws -> Data {
        // Whatever does not fit is dropped from the front, silently: first the rules,
        // then the start of the meeting. So it is counted before and checked after.
        let room = min(Self.answer, window / 2)
        guard (Double(system.utf8.count) + Double(user.unicodeScalars.count)) / 6 <= Double(window - room) else { throw MindError.tooLong }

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
