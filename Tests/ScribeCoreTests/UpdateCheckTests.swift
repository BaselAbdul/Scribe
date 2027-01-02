import Foundation
import Testing
@testable import ScribeCore

/// Says when there is a better Scribe. Asks first, and once a day at most.
@Suite("UpdateCheck")
struct UpdateCheckTests {
    static func answer(_ tag: String, draft: Bool = false, body: String = "## What is new\n- **AI:** better\n- Faster\n\nmore") -> Data {
        try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "body": body, "html_url": "https://github.com/BaselAbdul/Scribe/releases/tag/\(tag)", "draft": draft, "prerelease": false])
    }

    @Test("A newer one is an update, and the same, an older or a strange one is not", arguments: [("v1.1.0", true), ("1.0.10", true), ("v1.0.6", false), ("v1.0.5", false), ("v2", true), ("nightly", false), ("", false)])
    func compares(tag: String, isNew: Bool) { #expect((Update.read(Self.answer(tag), installed: "1.0.6") != nil) == isNew) }

    @Test("It says what is new, in a few plain lines")
    func notes() throws {
        let update = try #require(Update.read(Self.answer("v1.1.0"), installed: "1.0.6"))
        #expect(update.version == "1.1.0" && update.news == ["AI: better", "Faster"] && update.page.absoluteString.hasSuffix("v1.1.0"))
        #expect(Update.read(Self.answer("v1.1.0", body: (0..<20).map { "- line \($0)" }.joined(separator: "\n")), installed: "1.0.6")?.news.count == 4)
    }

    @Test("An answer that leads anywhere but to Scribe's own page is thrown away")
    func elsewhere() throws {
        let bad = try JSONSerialization.data(withJSONObject: ["tag_name": "v9", "body": "", "html_url": "https://example.com/Scribe.dmg", "draft": false, "prerelease": false])
        #expect(Update.read(bad, installed: "1.0.6") == nil && Update.read(Data("no".utf8), installed: "1.0.6") == nil && Update.read(Self.answer("v9", draft: true), installed: "1.0.6") == nil)
    }

    @Test("Never without a yes, never twice a day, and never while recording", arguments: [(nil, 48.0, false, false), (false, 48, false, false), (true, 48, false, true), (true, 5, false, false), (true, 48, true, false)] as [(Bool?, Double, Bool, Bool)])
    func when(allowed: Bool?, hours: Double, isRecording: Bool, expected: Bool) {
        let now = Date()
        #expect(Update.mayLook(allowed: allowed, last: now.addingTimeInterval(-hours * 3_600), isRecording: isRecording, now: now) == expected)
    }
}
