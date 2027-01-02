import Foundation
import Testing
@testable import ScribeCore

/// Who a voice may be, from what can be shown. A wrong name is worse than none.
@Suite("NameFinder")
struct NameFinderTests {
    static let people = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1"), SessionPerson(id: "speaker-2")]

    static func find(_ lines: [(String, String)], people: [SessionPerson] = people, invited: [String] = ["Rishi Mehta", "Sana Khan", "Omar Ali"], gap: Double = 3) -> [String: NameSuggestion] {
        NameFinder.suggestions(in: lines.enumerated().map { TranscriptSegment(text: $1.1, startMediaTime: Double($0) * gap, endMediaTime: Double($0) * gap + 2, source: .mixed, speakerID: $1.0) }, people: people, invited: invited)
    }

    @Test("Somebody who is asked by name and answers has that name, and not the one who asked")
    func asked() {
        let found = Self.find([("speaker-1", "Rishi, can you look at it?"), ("speaker-2", "Yes, I will do it today.")])
        #expect(found["speaker-2"]?.name == "Rishi" && found["speaker-1"] == nil)
        #expect(found["speaker-2"]?.reason == "They answered when somebody said \u{201C}Rishi\u{201D}.")
    }

    @Test("They say who they are", arguments: ["Hi, this is Sana from the design team", "I am Sana", "my name is Sana", "main Sana bol rahi hoon", "میں Sana بات کر رہی ہوں", "मैं Sana बोल रही हूँ"])
    func introduced(line: String) {
        let found = Self.find([("speaker-1", line), ("speaker-2", "Hello")])
        #expect(found["speaker-1"]?.name == "Sana" && found["speaker-2"] == nil)
        #expect(found["speaker-1"]?.reason == "They said who they are.")
    }

    @Test("Talking about somebody is not talking to them")
    func about() {
        #expect(Self.find([("speaker-1", "I think Rishi will send it tomorrow"), ("speaker-2", "Okay")]).isEmpty)
        #expect(Self.find([("speaker-1", "this is Rishi's page"), ("speaker-2", "Okay")]).isEmpty)
        #expect(Self.find([("speaker-1", "I am not Rishi"), ("speaker-2", "Okay")]).isEmpty)
    }

    @Test("When two would fit, nobody is suggested")
    func twoCandidates() {
        #expect(Self.find([("you", "Rishi, can you hear me?"), ("speaker-1", "Yes"), ("you", "Rishi, are you there?"), ("speaker-2", "Yes I am")]).isEmpty)
        #expect(Self.find([("you", "Rishi, can you hear me?"), ("speaker-1", "Yes"), ("you", "Sana, are you there?"), ("speaker-1", "Yes I am")]).isEmpty)
    }

    @Test("More often is more likely")
    func majority() {
        let found = Self.find([("you", "Rishi, can you hear me?"), ("speaker-1", "Yes"), ("you", "Rishi, next page please"), ("speaker-1", "Here"), ("you", "Thank you Rishi"), ("speaker-1", "Welcome"), ("you", "Rishi, one second"), ("speaker-2", "What")])
        #expect(found["speaker-1"]?.name == "Rishi" && found["speaker-2"] == nil)
    }

    @Test("The only one who was invited is the only other voice")
    func calendar() {
        let found = Self.find([("you", "hello there"), ("speaker-1", "hello")], people: Array(Self.people[..<2]), invited: ["Rishi Mehta"])
        #expect(found["speaker-1"]?.name == "Rishi Mehta" && found["speaker-1"]?.reason == "They are the only other person your calendar has for this meeting.")
        #expect(Self.find([("you", "hello there"), ("speaker-1", "hello"), ("speaker-2", "hi")], invited: ["Rishi Mehta"]).isEmpty)
    }

    @Test("Somebody who has a name keeps it, and nobody else gets it")
    func named() {
        let people = [Self.people[0], SessionPerson(id: "speaker-1", name: "Rishi"), Self.people[2]]
        #expect(Self.find([("speaker-1", "hello"), ("you", "Rishi, can you look?"), ("speaker-2", "Yes")], people: people).isEmpty)
    }

    @Test("A word that is no name is not one, and an answer that comes late is not an answer")
    func strict() {
        #expect(Self.find([("you", "Okay, can you look at it?"), ("speaker-1", "Yes")], invited: []).isEmpty)
        #expect(Self.find([("you", "Farhan, can you look at it?"), ("speaker-1", "Yes")], invited: [])["speaker-1"]?.name == "Farhan")
        #expect(Self.find([("you", "Rishi, can you look at it?"), ("speaker-1", "Yes")], gap: 20).isEmpty)
    }
}
