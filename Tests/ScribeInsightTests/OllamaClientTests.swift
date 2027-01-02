import Foundation
import Testing
@testable import ScribeMind

/// The one connection Scribe opens while thinking, and it ends on this Mac.
@Suite("OllamaClient", .serialized)
struct OllamaClientTests {

    static func client(_ answer: @escaping @Sendable (URLRequest, Data) throws -> (Int, String)) -> OllamaClient {
        Canned.answer = answer
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Canned.self]
        return OllamaClient(model: "gemma4:12b", configuration: configuration)
    }

    static func reply(_ content: String, read: Int = 100, done: String = "stop") -> String {
        let object: [String: Any] = ["message": ["role": "assistant", "content": content], "prompt_eval_count": read, "done_reason": done, "done": true]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    @Test("It asks this Mac, in the way that gets the same answer twice")
    func request() async throws {
        nonisolated(unsafe) var seen: (url: URL?, body: [String: Any]) = (nil, [:])
        let client = Self.client { request, body in
            seen = (request.url, try JSONSerialization.jsonObject(with: body) as! [String: Any])
            return (200, Self.reply("{\"items\":[]}"))
        }
        let data = try await client.reply(system: "s", user: "u", schema: "{\"type\":\"object\"}", window: 8_192)
        #expect(String(decoding: data, as: UTF8.self) == "{\"items\":[]}")
        #expect(seen.url?.absoluteString == "http://127.0.0.1:11434/api/chat")
        let options = try #require(seen.body["options"] as? [String: Any])
        #expect(options["num_ctx"] as? Int == 8_192 && options["temperature"] as? Double == 0 && options["num_predict"] as? Int == OllamaClient.answer)
        #expect(seen.body["stream"] as? Bool == false && seen.body["think"] as? Bool == false)
        #expect((seen.body["format"] as? [String: Any])?["type"] as? String == "object")
    }

    @Test("It has Ollama download the model, and says how far it is")
    func pulls() async throws {
        let seen = Counter(), client = Self.client { request, _ in
            #expect(request.url?.absoluteString == "http://127.0.0.1:11434/api/pull")
            return (200, """
                {"status":"pulling manifest"}
                {"status":"pulling a","digest":"sha256:a","total":300,"completed":150}
                {"status":"pulling a","digest":"sha256:a","total":300,"completed":300}
                {"status":"pulling b","digest":"sha256:b","total":100,"completed":100}
                {"status":"success"}
                """)
        }
        try await client.pull { seen.add(String($0)) }
        #expect(seen["0.5"] == 1 && seen["1.0"] >= 2)
    }

    @Test("A download that broke off is not taken for a model")
    func pullFails() async {
        let broken = Self.client { _, _ in (200, #"{"status":"pulling a","digest":"sha256:a","total":300,"completed":150}"#) }
        await #expect(throws: MindError.badReply) { try await broken.pull { _ in } }
        let refused = Self.client { _, _ in (200, #"{"error":"no space left on device"}"#) }
        await #expect(throws: MindError.badReply) { try await refused.pull { _ in } }
    }

    /// Ollama drops the start of a prompt that does not fit, and says nothing.
    @Test("A prompt that would not fit is refused before it is sent")
    func tooLong() async {
        let client = Self.client { _, _ in Issue.record("it was sent"); return (200, Self.reply("{}")) }
        await #expect(throws: MindError.tooLong) {
            try await client.reply(system: "s", user: String(repeating: "word ", count: 8_000), schema: "{}", window: 4_096)
        }
    }

    @Test("A prompt that was cut short all the same is not trusted")
    func cutShort() async {
        let client = Self.client { _, _ in (200, Self.reply("{}", read: 4_096)) }
        await #expect(throws: MindError.tooLong) {
            try await client.reply(system: "s", user: "u", schema: "{}", window: 4_096)
        }
    }

    @Test("An answer that ran out of room is a bad answer")
    func answerTooLong() async {
        let client = Self.client { _, _ in (200, Self.reply("{\"items\":[", done: "length")) }
        await #expect(throws: MindError.badReply) { try await client.reply(system: "s", user: "u", schema: "{}", window: 4_096) }
    }

    @Test("A missing model and a closed Ollama are told apart")
    func health() async {
        #expect(await Self.client { _, _ in (200, #"{"models":[{"name":"gemma4:12b"}]}"#) }.health() == .ready)
        #expect(await Self.client { _, _ in (200, #"{"models":[{"name":"llama3:8b"}]}"#) }.health() == .modelMissing("gemma4:12b"))
        let closed = await Self.client { _, _ in throw URLError(.cannotConnectToHost) }.health()
        #expect(closed == .notRunning || closed == .notInstalled)
        let missing = Self.client { _, _ in (404, #"{"error":"model not found"}"#) }
        await #expect(throws: MindError.unavailable(.modelMissing("gemma4:12b"))) {
            try await missing.reply(system: "s", user: "u", schema: "{}", window: 4_096)
        }
    }

    @Test("It lets go of the memory when asked")
    func unload() async {
        nonisolated(unsafe) var body: [String: Any] = [:]
        await Self.client { _, data in
            body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return (200, "{}")
        }.unload()
        #expect(body["keep_alive"] as? Int == 0 && body["model"] as? String == "gemma4:12b")
    }

    /// Ollama keeps every part it has read, and never forgets one. In a quarter of an hour
    /// 8 GB became 21, and the whole Mac was slow.
    @Test("A model that has grown too large is started afresh, and one that has not is left alone", arguments: [(21, 1), (9, 0)])
    func grown(gigabytes: Int, expected: Int) async throws {
        nonisolated(unsafe) var unloads = 0, chats = 0, chatsAtUnload = 0
        let client = Self.client { request, data in
            switch request.url?.path() {
            case "/api/ps": return (200, #"{"models":[{"name":"gemma4:12b","size":\#(gigabytes)000000000},{"name":"other","size":90000000000}]}"#)
            case "/api/tags": return (200, #"{"models":[{"name":"gemma4:12b","size":7710000000}]}"#)
            case "/api/generate": unloads += 1; chatsAtUnload = chats; return (200, "{}")
            default: chats += 1; return (200, Self.reply("{}"))
            }
        }
        for _ in 0..<OllamaClient.looksEvery + 1 { _ = try await client.reply(system: "s", user: "u", schema: "{}", window: 4_096) }
        #expect(unloads == expected && chats == OllamaClient.looksEvery + 1 && (expected == 0 || chatsAtUnload == OllamaClient.looksEvery))
    }

    @Test("Nothing can point it anywhere else")
    func onlyHere() {
        #expect(OllamaClient.address.host() == "127.0.0.1" && OllamaClient.address.port == 11434)
    }
}

final class Canned: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (@Sendable (URLRequest, Data) throws -> (Int, String))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
            stream.close()
        }
        do {
            let (status, text) = try Self.answer!(request, body)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}
