import Foundation
import Testing
@testable import ScribeInsight

@Suite struct StandingQuestionTests {
    // Saturday 2 January 2027, noon.
    private let now = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 12))!
    private func day(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: now)! }
    private func read(_ question: String, people: [String] = ["Rishi Mehta", "Tara"]) -> StandingQuestion? { .read(question, people: people, now: now) }

    @Test(arguments: [
        ("What did I promise this week?", StandingQuestion.About.mine), ("my promises", .mine), ("What do I have to do today?", .mine), ("Who is waiting for me?", .mine), ("What are my action items", .mine),
        ("What did Rishi promise?", .theirs), ("Who owes me something?", .theirs), ("What am I waiting for?", .theirs), ("What did the others promise last week", .theirs),
        ("What did we decide last month?", .decisions), ("decisions this week", .decisions), ("What is still open?", .open), ("open questions", .open), ("What are the risks?", .risks),
        ("maine is hafte kya wada kiya?", .mine), ("hum ne pichle mahine kya faisla kiya", .decisions),
    ]) func isRecognised(_ question: String, _ about: StandingQuestion.About) { #expect(read(question)?.about == about, "\(question)") }

    /// With a subject in it, the words have to be looked for.
    @Test(arguments: ["What did we decide about the budget?", "What did I promise the client about the login page?", "Who talked about Kubernetes?", "When is the launch?", "Why did we move to Tuesday?", "What is still open with the client?"])
    func aSubjectNeedsMoreThanAList(_ question: String) { #expect(read(question) == nil, "\(question)") }

    private func promise(_ text: String, mine: Bool = true, owner: String = "You", said: Int, due: Int? = nil, status: Promise.Status = .open) -> Promise {
        Promise(id: UUID(), text: text, owner: owner, isMine: mine, duePhrase: nil, dueDate: due.map(day), status: status,
                proofs: [.init(sessionID: UUID(), title: "Meeting", date: day(said), insightID: UUID(), evidence: Evidence(lineIDs: [], quote: text, start: 0, end: 1, origin: .speech))], maybeDone: nil)
    }

    @Test func allOfThemAndNotTheFirstFour() {
        let promises = (0..<9).map { promise("Thing \($0)", said: -1) } + [promise("Old", said: -40)]
        let found = read("What did I promise this week?")!.promises(among: promises, now: now)
        #expect(found.count == 9)
    }

    @Test func whatIsToBeDoneTodayIsWhatIsDueAndWhatIsLate() {
        let promises = [promise("late", said: -20, due: -3), promise("today", said: -5, due: 0), promise("next week", said: -1, due: 6), promise("no day", said: -1), promise("done", said: -5, due: 0, status: .done)]
        #expect(read("What do I have to do today?")!.promises(among: promises, now: now).map(\.text) == ["late", "today"])
    }

    @Test func oneDoesNotShowWhatIsDoneUnlessAskedWhatWasPromised() {
        let promises = [promise("open", said: -1), promise("done", said: -1, status: .done)]
        #expect(read("Who is waiting for me?")!.promises(among: promises, now: now).map(\.text) == ["open"])
        #expect(read("What did I promise this week?")!.promises(among: promises, now: now).count == 2)
    }

    @Test func thePersonWhoWasNamedIsTheOneMeant() {
        let promises = [promise("a", mine: false, owner: "Rishi Mehta", said: -1), promise("b", mine: false, owner: "Tara", said: -1), promise("c", said: -1)]
        #expect(read("What did Rishi promise?")!.promises(among: promises, now: now).map(\.text) == ["a"])
        #expect(read("What did the others promise?")!.promises(among: promises, now: now).count == 2)
    }
}
