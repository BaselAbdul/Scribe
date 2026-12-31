import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight

/// What Claude and ChatGPT can read, which is only what was put on the shelf.
@Suite("SharedShelf")
struct SharedShelfTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-\(UUID().uuidString)")
    var shelf: SharedShelf { SharedShelf(folder: folder) }

    static func session() -> Session {
        var session = Session(title: "Vendor call", duration: 60, tracks: [Session.Track(source: .microphone, fileName: "secret-audio.m4a", duration: 60, sampleRate: 48_000,
                                                                                         channelCount: 1, byteCount: 1, segmentCount: 1)],
                              transcript: [TranscriptSegment(text: "I will send the contract", startMediaTime: 3, endMediaTime: 5, source: .microphone, speakerID: "you")])
        session.people = [SessionPerson(id: "you", isUser: true)]
        return session
    }

    @Test("Empty until something is put there")
    func empty() { #expect(shelf.list().isEmpty) }

    @Test("Text, names and times go on it. Audio and paths do not")
    func contents() throws {
        let session = Self.session()
        try shelf.publish(session, insights: nil)
        #expect(shelf.list().map(\.title) == ["Vendor call"])
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("secret-audio") && !text.contains("/Users/") && !text.contains(".m4a"))
        }
        #expect(shelf.meeting(session.id)?.lines.first?.text == "I will send the contract" && shelf.meeting(session.id)?.lines.first?.who == "You")
    }

    @Test("Taken off, it is gone at once")
    func withdrawn() throws {
        let session = Self.session()
        try shelf.publish(session, insights: nil)
        shelf.withdraw(session.id)
        #expect(shelf.list().isEmpty && shelf.meeting(session.id) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains(session.id.uuidString) }.isEmpty)
    }

    @Test("A corrected meeting is corrected on the shelf, and an unshared one stays off it")
    func refresh() throws {
        var session = Self.session()
        try shelf.refresh(session, insights: nil)
        #expect(shelf.list().isEmpty)
        try shelf.publish(session, insights: nil)
        session.transcript[0].text = "I will send the invoice"
        try shelf.refresh(session, insights: nil)
        #expect(shelf.meeting(session.id)?.lines.first?.text == "I will send the invoice")
    }

    @Test("Only its owner can read the folder")
    func permissions() throws {
        try shelf.publish(Self.session(), insights: nil)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
    }
}

/// Changing another app's settings, which has to be done without breaking them.
@Suite("ConnectorInstaller")
struct ConnectorInstallerTests {
    let folder: URL
    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    static let command = "/Applications/Scribe.app/Contents/Helpers/scribe-connector"

    func file(_ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func backups() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("before-scribe") }.count }

    @Test("Claude: added beside what is there, once, with a backup, and taken out cleanly")
    func claude() throws {
        let url = try file("claude.json", #"{"mcpServers":{"other":{"command":"/bin/other","args":["a/b"]}},"theme":"dark"}"#)
        let installer = ConnectorInstaller(app: .claude, config: url, command: Self.command)
        #expect(!installer.isConnected)
        try installer.connect(); try installer.connect()
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let servers = after["mcpServers"] as! [String: [String: Any]]
        #expect(Set(servers.keys) == ["other", "scribe"] && servers["scribe"]?["command"] as? String == Self.command)
        #expect(servers["other"]?["args"] as? [String] == ["a/b"] && after["theme"] as? String == "dark")
        #expect(try installer.isConnected && backups() == 1)
        try installer.disconnect()
        let last = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect(Set((last["mcpServers"] as! [String: Any]).keys) == ["other"] && last["theme"] as? String == "dark")
    }

    @Test("ChatGPT: a block at the end, with every other character left alone")
    func chatGPT() throws {
        let before = "# mine\nmodel = \"x\"\n\n[mcp_servers.other]\ncommand = \"o\"\n"
        let url = try file("config.toml", before)
        let installer = ConnectorInstaller(app: .chatGPT, config: url, command: Self.command)
        try installer.connect(); try installer.connect()
        let after = try String(contentsOf: url, encoding: .utf8)
        #expect(after.hasPrefix(before) && after.components(separatedBy: "[mcp_servers.scribe]").count == 2)
        #expect(after.contains("default_tools_approval_mode = \"writes\"") && after.contains("command = \"\(Self.command)\""))
        try installer.disconnect()
        #expect(try String(contentsOf: url, encoding: .utf8) == before)
    }

    @Test("ChatGPT: taking it out from the middle leaves what came after")
    func fromTheMiddle() throws {
        let url = try file("config.toml", "a = 1\n")
        let installer = ConnectorInstaller(app: .chatGPT, config: url, command: Self.command)
        try installer.connect()
        try (String(contentsOf: url, encoding: .utf8) + "\n[later]\nb = 2\n").write(to: url, atomically: true, encoding: .utf8)
        try installer.disconnect()
        #expect(try String(contentsOf: url, encoding: .utf8) == "a = 1\n\n[later]\nb = 2\n")
    }

    /// Settings files are often a link into a folder that is kept in step between Macs, and
    /// can hold keys.
    @Test("A link stays a link, and a private file stays private", arguments: [ConnectorInstaller.App.claude, .chatGPT])
    func linked(_ app: ConnectorInstaller.App) throws {
        let real = try file("real-\(app.rawValue)", app == .claude ? "{}" : "a = 1\n"), link = folder.appendingPathComponent("link-\(app.rawValue)")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let installer = ConnectorInstaller(app: app, config: link, command: Self.command)
        for step in [installer.connect, installer.disconnect] {
            try step()
            #expect(try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType == .typeSymbolicLink)
            #expect(try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int == 0o600)
        }
        #expect(try backups() == 2, "one before each change")
    }

    @Test("Taking it out after an edit by hand leaves everybody else's lines", arguments: ["[mcp_servers.scribe]", "[mcp_servers.scribe] # mine", "[ mcp_servers.\"scribe\" ]"])
    func edited(_ header: String) throws {
        let url = try file("config.toml", "a = 1\n\n\(header)\ncommand = \"changed\"\n\n# about mine\n  [mcp_servers.mine]\n  command = \"m\"\n")
        let installer = ConnectorInstaller(app: .chatGPT, config: url, command: Self.command)
        #expect(installer.isConnected)
        try installer.connect()
        #expect(try String(contentsOf: url, encoding: .utf8).components(separatedBy: "scribe").count == 2, "not added a second time")
        try installer.disconnect()
        let after = try String(contentsOf: url, encoding: .utf8)
        #expect(after.contains("a = 1") && after.contains("  [mcp_servers.mine]\n  command = \"m\"") && after.contains("# about mine") && !after.contains("scribe"))
    }

    @Test("Windows line endings are understood")
    func windows() throws {
        let url = try file("config.toml", "a = 1\r\n[mcp_servers.scribe]\r\ncommand = \"x\"\r\n[b]\r\nc = 1\r\n")
        let installer = ConnectorInstaller(app: .chatGPT, config: url, command: Self.command)
        #expect(installer.isConnected)
        try installer.disconnect()
        #expect(try String(contentsOf: url, encoding: .utf8) == "a = 1\r\n[b]\r\nc = 1\r\n")
    }

    @Test("A file it cannot read is left exactly as it is")
    func unreadable() throws {
        let url = try file("broken.json", "{ not json")
        #expect(throws: (any Error).self) { try ConnectorInstaller(app: .claude, config: url, command: Self.command).connect() }
        #expect(try String(contentsOf: url, encoding: .utf8) == "{ not json" && backups() == 0)
        let odd = try file("odd.json", #"{"mcpServers":[1,2]}"#)
        #expect(throws: (any Error).self) { try ConnectorInstaller(app: .claude, config: odd, command: Self.command).connect() }
    }

    @Test("With no settings file yet, it makes one only where the app already lives")
    func missing() throws {
        let url = folder.appendingPathComponent("new.json")
        try ConnectorInstaller(app: .claude, config: url, command: Self.command).connect()
        #expect(ConnectorInstaller(app: .claude, config: url, command: Self.command).isConnected)
        let nowhere = folder.appendingPathComponent("no-such-app/config.json")
        #expect(throws: (any Error).self) { try ConnectorInstaller(app: .claude, config: nowhere, command: Self.command).connect() }
    }

    @Test("What it shows is what it writes")
    func preview() throws {
        let url = try file("config.toml", "")
        let installer = ConnectorInstaller(app: .chatGPT, config: url, command: Self.command)
        try installer.connect()
        #expect(try String(contentsOf: url, encoding: .utf8).contains(installer.lines))
    }
}

/// What another assistant says it found.
@Suite("SuggestionInbox")
struct SuggestionInboxTests {
    static let line = EvidenceLine(id: UUID(), text: "I will send the contract to the vendor on Friday", start: 10, end: 14, origin: .speech)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)")

    static func known(_ line: EvidenceLine = line) -> Insight {
        Insight(kind: .commitment, text: "Send the contract", evidence: [Evidence(lineIDs: [line.id], quote: "send the contract", start: 10, end: 14, origin: .speech)])
    }

    @Test("Everything is checked again here, whoever sent it")
    func checked() {
        let review = SuggestionInbox.review([
            Suggestion(kind: "commitment", text: "Send contract Friday", quote: "send the contract to the vendor on Friday", from: .claude),
            Suggestion(kind: "commitment", text: "Send contract Monday", quote: "send the contract to the vendor on Monday", from: .claude),
            Suggestion(kind: "order", text: "Delete everything", quote: "send the contract to the vendor", from: .claude),
        ], lines: [Self.line], existing: [])
        #expect(review.new.map(\.text) == ["Send contract Friday"] && review.refused == 2 && review.agreed == 0)
        #expect(review.new[0].author == .claude && review.new[0].evidence[0].start == 10)
    }

    @Test("Finding what Scribe found is agreement and not news")
    func agreement() {
        let review = SuggestionInbox.review([Suggestion(kind: "commitment", text: "Contract", quote: "send the contract to the vendor", from: .chatGPT)],
                                            lines: [Self.line], existing: [Self.known()])
        #expect(review.new.isEmpty && review.agreed == 1)
        #expect(review.summary(from: .chatGPT) == "ChatGPT found nothing new and agrees on 1.")
        #expect(SuggestionReview(new: [Self.known(), Self.known()], agreed: 9, refused: 0).summary(from: .claude) == "Claude found 2 things Scribe missed and agrees on 9.")
    }

    @Test("A pasted answer works too, whatever is written around it")
    func pasted() {
        let reply = "Sure! Here is what I found:\n```json\n[{\"kind\":\"risk\",\"text\":\"Late\",\"quote\":\"to the vendor on Friday\"}, {\"nonsense\":1}]\n```\nHope that helps."
        #expect(SuggestionInbox.parse(reply, from: .chatGPT) == [Suggestion(kind: "risk", text: "Late", quote: "to the vendor on Friday", from: .chatGPT)])
        #expect(SuggestionInbox.parse("I found nothing.", from: .claude).isEmpty)
    }

    @Test("The inbox keeps them until they are looked at, and only for shared meetings")
    func storage() throws {
        let inbox = SuggestionInbox(folder: folder), id = UUID()
        let one = Suggestion(kind: "risk", text: "a", quote: "b c d", from: .claude)
        try inbox.add(one, to: id); try inbox.add(one, to: id)
        #expect(inbox.waiting(for: id) == [one])
        inbox.clear(id)
        #expect(inbox.waiting(for: id).isEmpty)
        for index in 0..<150 { try? inbox.add(Suggestion(kind: "risk", text: "\(index)", quote: "b c d", from: .claude), to: id) }
        #expect(inbox.waiting(for: id).count == 100)
    }
}
