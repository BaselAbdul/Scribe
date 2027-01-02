import Foundation
import Testing

/// What the app says about itself, held to by reading its own source.
@Suite("What Scribe promises")
struct PromisesToTheUserTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func files(_ folders: [String]) -> [(name: String, text: String)] {
        folders.flatMap { folder -> [(String, String)] in
            let all = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            return all.filter { $0.pathExtension == "swift" }.compactMap { url in (try? String(contentsOf: url, encoding: .utf8)).map { (url.lastPathComponent, $0) } }
        }
    }

    /// Four ways out of this app: the model on this Mac, the user's own other device,
    /// downloading a model that was asked for, and the look for a newer Scribe, once the user
    /// has said yes to it.
    @Test("Nothing else opens a connection")
    func network() {
        let allowed: Set<String> = ["OllamaClient.swift", "LinkWire.swift", "LinkServer.swift", "LinkClient.swift", "WhisperModelStore.swift", "UpdateViews.swift"]
        let words = ["URLSession(", "URLSession.shared", "NWConnection(", "NWListener(", "NWBrowser(", "CFSocket", "CFStreamCreatePair", "URLRequest("]
        let found = Self.files(["Sources", "iOS", "Deep/Sources"]).filter { file in words.contains { file.text.contains($0) } }.map(\.name)
        #expect(!found.isEmpty, "the search itself is broken")
        #expect(Set(found).subtracting(allowed).isEmpty, "\(Set(found).subtracting(allowed))")
    }

    @Test("Nothing sends a message or an email by itself")
    func sending() {
        let words = ["MFMailCompose", "MFMessageCompose", "NSSharingService(named: .composeEmail", "SMTP", "sendmail", "NSAppleScript("]
        #expect(Self.files(["Sources", "iOS"]).filter { file in words.contains { file.text.contains($0) } }.map(\.name) == [])
    }

    @Test("The look for a newer Scribe asks one address, and carries nothing")
    func updates() {
        let files = Self.files(["Sources/ScribeApp", "Sources/ScribeCore"]), look = files.first { $0.name == "UpdateViews.swift" }!.text, facts = files.first { $0.name == "Update.swift" }!.text
        #expect(look.components(separatedBy: "URLRequest(").count == 2 && look.contains("URLRequest(url: Update.address,") && !look.contains("http:") && !look.contains("https:"))
        #expect(!look.contains("httpBody") && !look.contains("httpMethod") && !look.contains("URLQueryItem"))
        #expect(facts.contains(#"address = URL(string: "https://api.github.com/repos/BaselAbdul/Scribe/releases/latest")"#))
    }

    @Test("The model is only ever asked on this Mac")
    func address() {
        let client = Self.files(["Sources/ScribeMind"]).first { $0.name == "OllamaClient.swift" }!.text
        #expect(client.components(separatedBy: "http").count - 1 == client.components(separatedBy: "http://127.0.0.1").count - 1 + client.components(separatedBy: "httpMethod").count - 1
                + client.components(separatedBy: "httpBody").count - 1)
    }
}
