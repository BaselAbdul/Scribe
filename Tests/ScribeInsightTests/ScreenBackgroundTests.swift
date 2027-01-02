import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight
@testable import ScribeMind

/// What is on the screen helps to understand what is said. By itself it is not news.
@Suite("ScreenBackground")
struct ScreenBackgroundTests {

    static func line(_ text: String, _ start: Double, _ origin: Evidence.Origin = .speech) -> EvidenceLine {
        EvidenceLine(id: UUID(), text: text, start: start, end: start + 4, origin: origin, speakerID: origin == .speech ? "you" : nil)
    }
    static func meeting(_ lines: [EvidenceLine]) -> MeetingText {
        MeetingText(lines: lines.sorted { $0.start < $1.start }, people: Sample.people, duration: 240, startedAt: .now, speech: nil)
    }
    static func wordCount(_ meeting: MeetingText, _ origin: Evidence.Origin) -> Int {
        meeting.lines.filter { $0.origin == origin }.map { EvidenceMatcher.words($0.text).count }.reduce(0, +)
    }

    func found(_ item: String, in lines: [EvidenceLine]) async throws -> (kept: Int, refused: Int) {
        let reply = Sample.items([item]), meeting = Self.meeting(lines)
        let result = try await MeetingAnalyst(model: Scripted { _, _ in reply }).extract(Chapter(lines: meeting.lines, tokens: 0), of: meeting)
        return (result.kept.count, result.refused.count)
    }

    @Test("Something that is only on the screen is not a finding, and not something unproved either")
    func onlyOnScreen() async throws {
        let calendar = Sample.item("keyFact", "The calendar shows December 24", "Thursday December 24 8 items")
        let result = try await found(calendar, in: [Self.line("the plants in the office need water", 10), Self.line("Thursday December 24 · 8 items", 12, .screen)])
        #expect(result == (0, 0))
    }

    @Test("It counts when somebody was talking about it", arguments: [(20.0, 1), (70.0, 1), (200.0, 0)])
    func spokenAbout(at: Double, kept: Int) async throws {
        let budget = Sample.item("keyFact", "The budget is 40 thousand rupees", "Budget: 40 thousand rupees")
        let result = try await found(budget, in: [Self.line("so the budget stays at 40 thousand then", at), Self.line("Budget: 40 thousand rupees", 15, .screen)])
        #expect(result.kept == kept)
    }

    @Test("One word in common is a coincidence")
    func coincidence() async throws {
        let budget = Sample.item("keyFact", "The budget is 40 thousand rupees", "Budget: 40 thousand rupees")
        #expect(try await found(budget, in: [Self.line("I have no budget for lunch", 20), Self.line("Budget: 40 thousand rupees", 15, .screen)]).kept == 0)
    }

    /// Found in an invented meeting: while the refunds of one city were talked about, every
    /// other row with that city or that number in it was listed too.
    @Test("A row of a table that shares a word or two with what was said is still only a row")
    func rows() async throws {
        let said = Self.line("now look at the refunds for Lahore there are 46 of them waiting", 20)
        for (row, kept) in [("Product 714 Lahore Paid 46 days", 0), ("Branch 694 Lahore Paid 43 days", 0), ("Refunds Lahore 46 waiting", 1)] {
            #expect(try await found(Sample.item("keyFact", "A row", row), in: [Self.line(row, 15, .screen), said, Self.line("that is the branch and after it the status", 25)]).kept == kept, "\(row)")
        }
    }

    /// Four minutes, 500 words spoken and 4,700 on the screen, which is what a real one had.
    static let crowded: MeetingText = {
        let menu = "File · Edit · View · Window · Help · Inbox · Drafts · Share"
        // In small steps: in one expression, a slower Mac gives up on working out the types.
        let shown = (0..<10).map { (page: Int) -> EvidenceLine in
            let rows: [String] = (0..<80).map { "row \(page) \($0) of some other table" }
            var text = ([menu] + rows).joined(separator: " · ")
            if page == 4 { text += " · Launch moved to 14 March by Ravi" }
            return line(text, Double(page) * 24, .screen)
        }
        let said = (0..<50).map { line($0 == 21 ? "and Ravi has moved the launch to 14 March now" : "we talk about this and that for a while now", Double($0) * 4.8) }
        return meeting(shown + said)
    }()

    @Test("A crowded screen does not drown a short meeting")
    func budget() {
        let after = Self.crowded.condensingScreen()
        #expect(Self.wordCount(Self.crowded, .screen) > 4_700)
        #expect(Self.wordCount(after, .screen) <= 300)
        #expect(Self.wordCount(after, .speech) == Self.wordCount(Self.crowded, .speech), "What was said is never cut")
        #expect(after.lines.filter { $0.origin == .screen }.allSatisfy { EvidenceMatcher.words($0.text).count <= 40 })
    }

    @Test("What was talked about is what stays, and menus go")
    func telling() {
        let shown = Self.crowded.condensingScreen().lines.filter { $0.origin == .screen }.map(\.text).joined(separator: "\n")
        #expect(shown.contains("Launch moved to 14 March by Ravi"))
        #expect(!shown.contains("Drafts") && !shown.contains("Window"))
    }

    @Test("A small slide is left as it is, and a screen with nothing left is not a line")
    func small() {
        let slide = Self.meeting([Self.line("Release 4.2 · Payment cases: 18 of 20 passing · Target: Monday", 14, .screen), Self.line("so this is where we are with the release and it is going well I think and we will see what comes of it", 20)])
        #expect(slide.condensingScreen().lines == slide.lines)
        let menus = Self.meeting((0..<4).map { Self.line("File · Edit · View", Double($0) * 10, .screen) } + [Self.line("hello there everybody", 2)])
        #expect(menus.condensingScreen().lines.count == 1)
    }
}
