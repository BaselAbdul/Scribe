import Foundation

/// Something that can read and answer in JSON.
public protocol ThinkingModel: Sendable {
    var id: String { get }
    /// - Parameters:
    ///   - schema: a JSON schema the reply has to fit.
    ///   - window: tokens to make room for, prompt and reply together.
    func reply(system: String, user: String, schema: String, window: Int) async throws -> Data
    func health() async -> Health
    /// Gives back whatever memory it holds.
    func unload() async
}

extension ThinkingModel {
    public func health() async -> Health { .ready }
    public func unload() async {}
}

public enum MindError: Error, Equatable, Sendable {
    /// The text did not fit, and part of it would have been dropped unread.
    case tooLong
    case badReply
    case unavailable(Health)
    /// A recording comes first.
    case recording

    public var explanation: String {
        switch self {
        case .recording: "Scribe is recording, and the model would take power away from that. Ask again when it has stopped."
        case .tooLong: "Part of this meeting was too long to read in one go."
        case .badReply: "The model on this Mac gave an answer that could not be used. Try again."
        case .unavailable(let health): health.explanation
        }
    }
}

/// Whether the model on this Mac can be used, in words that say what to do.
public enum Health: Equatable, Sendable {
    case ready
    case notInstalled
    case notRunning
    case modelMissing(String)

    public var explanation: String {
        switch self {
        case .ready: "Ready. Everything is read on this Mac."
        case .notInstalled: "Ollama is not installed. Scribe uses it to read meetings on this Mac. Get it from ollama.com, then come back."
        case .notRunning: "Ollama is not open. Open it and Scribe will carry on."
        case .modelMissing(let name): "The model \(name) is not downloaded yet."
        }
    }
}

extension ThinkingModel {
    /// Asks, decodes, and asks once more if the answer could not be read.
    public func ask<Reply: Decodable>(_ type: Reply.Type, system: String, user: String, schema: String, window: Int) async throws -> Reply {
        for attempt in 0...1 {
            try Task.checkCancellation()
            let data = try await reply(system: system, user: user, schema: schema, window: window)
            if let reply = try? JSONDecoder().decode(Reply.self, from: data) { return reply }
            if attempt == 1 { break }
        }
        throw MindError.badReply
    }
}
