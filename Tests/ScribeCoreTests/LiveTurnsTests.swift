import Foundation
import Testing
@testable import ScribeCore

@Suite struct LiveTurnsTests {
    private func line(_ text: String, _ start: Double, _ end: Double, final: Bool = true) -> TranscriptSegment {
        TranscriptSegment(text: text, startMediaTime: start, endMediaTime: end, source: .mixed, isFinal: final)
    }

    @Test func theSideThatSoundedIsTheOneThatSpoke() {
        var who = WhoSpoke()
        for tenth in 0..<300 {
            let you: Float = (50..<100).contains(tenth) ? 0.08 : 0.001, others: Float = (150..<220).contains(tenth) ? 0.12 : 0.0004
            who.add(you: you, others: others)
        }
        #expect(who.speakers([(5, 10), (15, 22), (25, 28)]) == [.you, .others, .unattributed])
    }

    @Test func aWordOfYoursDoesNotTakeTheLineOfTheOthers() {
        var who = WhoSpoke()
        for tenth in 0..<200 { who.add(you: (30..<34).contains(tenth) ? 0.1 : 0.001, others: (10..<60).contains(tenth) ? 0.1 : 0.0005) }
        #expect(who.speakers([(1, 6)]) == [.others])
    }

    @Test func bothAtOnceIsNobodysLine() {
        var who = WhoSpoke()
        for tenth in 0..<200 { let now = (10..<60).contains(tenth); who.add(you: now ? 0.1 : 0.001, others: now ? 0.1 : 0.0005) }
        #expect(who.speakers([(1, 6)]) == [.unattributed])
    }

    @Test func withoutACallThereIsNobodyToTellApart() {
        var who = WhoSpoke()
        for _ in 0..<100 { who.add(you: 0.1, others: 0) }
        #expect(who.speakers([(1, 6)]) == [.unattributed])
    }

    @Test func whatOneSideSaysInARowIsOneTurn() {
        let lines = [line("Then please update the client", 28, 29), line("that the meeting has moved", 29, 29.8), line("to Thursday.", 29.9, 30.5), line("Okay.", 31, 31.4)]
        let turns = LiveTurn.make(lines, speakers: [.others, .others, .others, .you])
        #expect(turns.map(\.text) == ["Then please update the client that the meeting has moved to Thursday.", "Okay."])
        #expect(turns.map(\.speaker) == [.others, .you])
        #expect(turns.map(\.start) == [28, 31])
    }

    @Test func aPauseOrOtherLettersBeginANewTurn() {
        let lines = [line("First thing.", 0, 2), line("Much later.", 9, 10), line("مجھے لگتا ہے", 10.2, 12), line("जी", 12.1, 12.5)]
        #expect(LiveTurn.make(lines, speakers: Array(repeating: .others, count: 4)).count == 4)
    }

    @Test func aLongSpeechIsCutIntoParagraphs() {
        let lines = (0..<60).map { line("This is sentence number \($0) of a long speech.", Double($0), Double($0) + 0.9) }
        let turns = LiveTurn.make(lines, speakers: Array(repeating: .others, count: 60))
        #expect(turns.count > 3 && turns.allSatisfy { $0.text.count < 700 })
        #expect(turns.flatMap(\.segments).count == 60)
    }

    @Test func whatIsStillBeingSaidKeepsItsPlace() {
        let turns = LiveTurn.make([line("I will send", 0, 1), line("it on Mon", 1.1, 2, final: false)], speakers: [.you, .you])
        #expect(turns.count == 1)
        #expect(turns[0].settled == "I will send" && turns[0].unsettled == "it on Mon")
    }
}
