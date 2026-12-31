import Foundation
import Testing
@testable import ScribeInsight
@testable import ScribeMind

/// Reading a meeting in English when it was not held in it.
@Suite("Translator")
struct TranslatorTests {

    @Test("Only what is not already English is sent, and each line comes back as itself")
    func lines() async throws {
        let sent = Counter()
        let ids = (0..<3).map { _ in UUID() }
        let result = try await Translator(model: Scripted { _, user in
            if user.contains("We ship on Monday") { sent.add("english") }
            return #"{"lines":[{"number":1,"english":"I will do it tomorrow."},{"number":2,"english":"Okay."},{"number":9,"english":"Nobody said this."}]}"#
        }).english([(ids[0], "میں کل کر دوں گا"), (ids[1], "We ship on Monday"), (ids[2], "ठीक है")])
        #expect(result == [ids[0]: "I will do it tomorrow.", ids[2]: "Okay."])
        #expect(sent["english"] == 0)
    }

    @Test("Roman Urdu is translated too, since nobody would call it English")
    func romanUrdu() async throws {
        let id = UUID()
        let result = try await Translator(model: Scripted { _, _ in #"{"lines":[{"number":1,"english":"This is very important."}]}"# })
            .english([(id, "ye bohot zaroori hai")])
        #expect(result[id] == "This is very important.")
    }

    @Test("A long meeting goes in pieces, and a piece that fails is left as it was spoken")
    func pieces() async throws {
        let calls = Counter()
        let lines = (0..<90).map { (UUID(), "یہ لائن نمبر \($0) ہے") }
        let result = try await Translator(model: Scripted { _, _ in
            if calls.add("piece") == 2 { throw MindError.badReply }
            return #"{"lines":[{"number":1,"english":"This is a line."}]}"#
        }).english(lines)
        #expect(calls["piece"] == 3 && result.count == 2)
    }
}
