import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight

/// Promises, followed from one meeting to the next.
@Suite("PromiseLedger")
struct PromiseLedgerTests {

    static func meeting(_ day: Double, _ insights: [Insight], people: [String] = ["Rishi"]) -> LedgerMeeting {
        let id = UUID()
        return LedgerMeeting(id: id, title: "Meeting \(Int(day))", date: Date(timeIntervalSince1970: day * 86_400),
                             people: [SessionPerson(id: "you", isUser: true)] + people.enumerated().map { SessionPerson(id: "speaker-\($0)", name: $1) },
                             insights: MeetingInsights(sessionID: id, transcriptFingerprint: "", modelID: "", brief: [], insights: insights, coverage: []))
    }

    static func promise(_ text: String, owner: String? = "you", due: Double? = nil, phrase: String? = nil, state: InsightState = .open,
                        kind: InsightKind = .commitment) -> Insight {
        Insight(kind: kind, text: text, ownerID: owner, duePhrase: phrase, dueDate: due.map { Date(timeIntervalSince1970: $0 * 86_400) },
                evidence: [Evidence(lineIDs: [UUID()], quote: text, start: 1, end: 2, origin: .speech)], state: state)
    }

    @Test("The same promise a week later is one promise with two proofs, on the newer day")
    func links() {
        let promises = PromiseLedger.build(from: [Self.meeting(1, [Self.promise("Send the vendor contract to Rishi", due: 5)]),
                                                  Self.meeting(8, [Self.promise("Send Rishi the vendor contract", due: 12)])])
        #expect(promises.count == 1)
        #expect(promises[0].proofs.count == 2 && promises[0].dueDate == Date(timeIntervalSince1970: 12 * 86_400))
        #expect(promises[0].status == .moved)
    }

    @Test("Different promises, and different people's, stay apart")
    func apart() {
        let promises = PromiseLedger.build(from: [Self.meeting(1, [Self.promise("Send the vendor contract"), Self.promise("Send the newsletter")]),
                                                  Self.meeting(8, [Self.promise("Send the vendor contract", owner: "speaker-0")])])
        #expect(promises.count == 3)
    }

    @Test("A person is followed by name, because the numbers change each meeting")
    func names() {
        let promises = PromiseLedger.build(from: [Self.meeting(1, [Self.promise("Check hosting costs", owner: "speaker-0")], people: ["Rishi"]),
                                                  Self.meeting(8, [Self.promise("Check hosting costs", owner: "speaker-1")], people: ["Tara", "Rishi"])])
        #expect(promises.count == 1 && promises[0].owner == "Rishi" && !promises[0].isMine)
    }

    @Test("Hearing that something is done suggests it, and never closes it alone")
    func suggestsDone() {
        let promises = PromiseLedger.build(from: [Self.meeting(1, [Self.promise("Send the vendor contract")]),
                                                  Self.meeting(8, [Self.promise("The vendor contract was sent", owner: nil, kind: .keyFact)])])
        #expect(promises[0].status == .open && promises[0].maybeDone?.quote == "The vendor contract was sent")
    }

    @Test("Ticked off once is ticked off, until it is promised again")
    func done() {
        var promises = PromiseLedger.build(from: [Self.meeting(1, [Self.promise("Send the vendor contract", state: .done)])])
        #expect(promises[0].status == .done)
        promises = PromiseLedger.build(from: [Self.meeting(1, [Self.promise("Send the vendor contract", state: .done)]),
                                              Self.meeting(8, [Self.promise("Send the vendor contract")])])
        #expect(promises.map(\.status).contains(.open))
    }

    @Test("Three meetings with the same people and no word of it: it has gone quiet")
    func quiet() {
        let first = Self.meeting(1, [Self.promise("Look into hosting costs")])
        let later = (2...4).map { Self.meeting(Double($0), []) }
        #expect(PromiseLedger.build(from: [first] + later).first?.status == .quiet)
        #expect(PromiseLedger.build(from: [first] + later.prefix(2)).first?.status == .open)
        #expect(PromiseLedger.build(from: [first] + (2...4).map { Self.meeting(Double($0), [], people: ["Omar"]) }).first?.status == .open)
        #expect(PromiseLedger.build(from: [Self.meeting(1, [Self.promise("Look into hosting costs", due: 9)])] + later).first?.status == .open)
    }

    @Test("Told two are not the same, it remembers")
    func unlinked() {
        let a = Self.promise("Send the vendor contract"), b = Self.promise("Send the vendor contract")
        #expect(PromiseLedger.build(from: [Self.meeting(1, [a]), Self.meeting(8, [b])], apart: [PromiseLink(a.id, b.id)]).count == 2)
    }

    @Test("Deleting a meeting takes its proof and not the promise")
    func deletion() {
        let meetings = [Self.meeting(1, [Self.promise("Send the vendor contract")]), Self.meeting(8, [Self.promise("Send the vendor contract")])]
        #expect(PromiseLedger.build(from: Array(meetings.dropFirst())).first?.proofs.count == 1)
    }

    @Test("What was removed as wrong does not come back here")
    func dismissed() {
        #expect(PromiseLedger.build(from: [Self.meeting(1, [Self.promise("Send it", state: .dismissed(.wrong))])]).isEmpty)
    }
}

/// The first thing the user sees each day.
@Suite("TodayModel")
struct TodayModelTests {
    static let now = Date(timeIntervalSince1970: 1_798_621_200)     // Wednesday 30 December 2026

    static func promise(_ text: String, dueIn days: Double?, mine: Bool = true, status: Promise.Status = .open) -> Promise {
        Promise(id: UUID(), text: text, owner: mine ? "You" : "Rishi", isMine: mine, duePhrase: nil,
                dueDate: days.map { now.addingTimeInterval($0 * 86_400) }, status: status, proofs: [], maybeDone: nil)
    }

    @Test("Late first, then today, then what is coming")
    func order() {
        let today = TodayModel.make(promises: [Self.promise("soon", dueIn: 3), Self.promise("today", dueIn: 0), Self.promise("late", dueIn: -2),
                                               Self.promise("later", dueIn: 30), Self.promise("theirs", dueIn: -2, mine: false)], hasInsights: true, unread: 0, now: Self.now)
        #expect(today.overdue.map(\.text) == ["late"] && today.dueToday.map(\.text) == ["today"] && today.comingUp.map(\.text) == ["soon"])
        #expect(today.waitingOn.map(\.text) == ["theirs"])
        #expect(today.headline == "2 things need you today")
    }

    @Test("Nothing due says so plainly")
    func nothing() {
        #expect(TodayModel.make(promises: [Self.promise("soon", dueIn: 3)], hasInsights: true, unread: 0, now: Self.now).headline == "You owe nothing today")
        #expect(TodayModel.make(promises: [Self.promise("x", dueIn: 0)], hasInsights: true, unread: 0, now: Self.now).headline == "1 thing needs you today")
        #expect(TodayModel.make(promises: [Self.promise("x", dueIn: -1, status: .done)], hasInsights: true, unread: 0, now: Self.now).headline == "You owe nothing today")
    }

    @Test("With nothing read yet it offers to begin, and does not claim that nothing is owed")
    func firstTime() {
        let today = TodayModel.make(promises: [], hasInsights: false, unread: 12, now: Self.now)
        #expect(today.headline == "Let Scribe read your meetings" && today.offersToRead == 5)
        #expect(TodayModel.make(promises: [], hasInsights: false, unread: 2, now: Self.now).offersToRead == 2)
        #expect(TodayModel.make(promises: [], hasInsights: false, unread: 0, now: Self.now).offersToRead == 0)
    }
}
