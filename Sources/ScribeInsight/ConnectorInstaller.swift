// The Mac only. A phone has no other app's settings to change.
#if os(macOS)
import Foundation

/// Tells Claude or ChatGPT where the connector is, by adding it to that app's own
/// settings.
///
/// Somebody else's file, so: shown before it is changed, copied before it is
/// changed, and refused if it cannot be understood.
public struct ConnectorInstaller: Sendable {
    public enum App: String, Sendable, CaseIterable {
        case claude, chatGPT
        public var name: String { self == .claude ? "Claude" : "ChatGPT" }

        public var config: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return self == .claude ? home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
                : home.appendingPathComponent(".codex/config.toml")
        }
    }

    public enum Failure: Error, Equatable {
        case notInstalled(String), unreadable(String)
        public var explanation: String {
            switch self {
            case .notInstalled(let app): "\(app) does not seem to be installed for this user."
            case .unreadable(let app): "\(app)'s settings file could not be understood, so it was left exactly as it is. You can add the lines by hand."
            }
        }
    }

    public let app: App
    public let config: URL
    public let command: String

    public init(app: App, config: URL? = nil, command: String) {
        self.app = app
        // Often a link into a folder that is kept in step between Macs. Written to as it
        // stands, the link would become a file of its own.
        self.config = (config ?? app.config).resolvingSymlinksInPath()
        self.command = command
    }

    private static let table = "[mcp_servers.scribe]"

    /// Exactly what will be added.
    public var lines: String {
        switch app {
        case .claude:
            "\"mcpServers\": {\n  \"scribe\": {\n    \"command\": \"\(command)\",\n    \"args\": [\"--for\", \"claude\"]\n  }\n}"
        case .chatGPT:
            "\(Self.table)\ncommand = \"\(command)\"\nargs = [\"--for\", \"chatGPT\"]\ndefault_tools_approval_mode = \"writes\"\n"
        }
    }

    public var isConnected: Bool {
        switch app {
        case .claude: ((try? claude())?["mcpServers"] as? [String: Any])?["scribe"] != nil
        case .chatGPT: (try? String(contentsOf: config, encoding: .utf8))?.split(whereSeparator: \.isNewline).contains { Self.table(in: $0) == "mcp_servers.scribe" } == true
        }
    }

    /// The name of the table that a line begins, however it was typed.
    private static func table(in line: some StringProtocol) -> String? {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("["), !line.hasPrefix("[["), let end = line.firstIndex(of: "]") else { return line.hasPrefix("[[") ? line : nil }
        return line[line.index(after: line.startIndex)..<end].filter { !" \t\"'".contains($0) }
    }

    public func connect() throws {
        guard FileManager.default.fileExists(atPath: config.deletingLastPathComponent().path) else { throw Failure.notInstalled(app.name) }
        guard !isConnected else { return }
        switch app {
        case .claude:
            var settings = try claude()
            var servers: [String: Any] = [:]
            if let existing = settings["mcpServers"] {
                guard let existing = existing as? [String: Any] else { throw Failure.unreadable(app.name) }
                servers = existing
            }
            servers["scribe"] = ["command": command, "args": ["--for", "claude"]]
            settings["mcpServers"] = servers
            try backUp()
            try write(settings)
        case .chatGPT:
            let text = try chatGPT()
            try backUp()
            // A blank line of its own in front, so that taking the block out again
            // leaves the file as it was found.
            try write(Data((text + (text.isEmpty ? "" : "\n") + lines).utf8))
        }
    }

    public func disconnect() throws {
        guard isConnected else { return }
        try backUp()
        switch app {
        case .claude:
            var settings = try claude(), servers = settings["mcpServers"] as? [String: Any] ?? [:]
            servers["scribe"] = nil
            settings["mcpServers"] = servers
            try write(settings)
        case .chatGPT:
            var text = try chatGPT()
            if let block = text.range(of: "\n" + lines) ?? text.range(of: lines) { text.removeSubrange(block) } else {
                // Edited by hand since. Our own lines go, up to the next table or to a
                // remark, which is about whatever comes after it.
                var kept = "", isOurs = false
                text.enumerateSubstrings(in: text.startIndex..., options: [.byLines]) { line, _, whole, _ in
                    guard let line else { return }
                    if let table = Self.table(in: line) { isOurs = table == "mcp_servers.scribe" || table.hasPrefix("mcp_servers.scribe.") } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("#") { isOurs = false }
                    if !isOurs { kept += text[whole] }
                }
                text = kept
            }
            try write(Data(text.utf8))
        }
    }

    private func claude() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: config.path) else { return [:] }
        let data = try Data(contentsOf: config)
        if data.isEmpty { return [:] }
        guard let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable(app.name) }
        return settings
    }

    private func chatGPT() throws -> String {
        guard FileManager.default.fileExists(atPath: config.path) else { return "" }
        guard let text = try? String(contentsOf: config, encoding: .utf8) else { throw Failure.unreadable(app.name) }
        return text
    }

    private func write(_ settings: [String: Any]) throws {
        try write(JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
    }

    /// All of it or none of it, and readable by the same people as before. These files can
    /// hold keys.
    private func write(_ data: Data) throws {
        let mode = try? FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions]
        try data.write(to: config, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: mode ?? 0o600], ofItemAtPath: config.path)
    }

    private func backUp() throws {
        guard FileManager.default.fileExists(atPath: config.path) else { return }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)).replacingOccurrences(of: ":", with: "")
        var copy = config.deletingLastPathComponent().appendingPathComponent("\(config.lastPathComponent).before-scribe-\(stamp)"), number = 2
        while FileManager.default.fileExists(atPath: copy.path) { copy = copy.deletingLastPathComponent().appendingPathComponent("\(config.lastPathComponent).before-scribe-\(stamp)-\(number)"); number += 1 }
        try FileManager.default.copyItem(at: config, to: copy)
    }
}
#endif
