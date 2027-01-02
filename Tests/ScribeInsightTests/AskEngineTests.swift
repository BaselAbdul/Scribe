import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight
@testable import ScribeMind

/// Questions about meetings, answered only with what was said in them.
@Suite("AskEngine")
struct AskEngineTests {

    static let first = session("Budget call", ["the hosting budget is forty thousand rupees", "okay fine", "ye bohot zaroori hai"], day: 0)
    static let second = session("Design review", ["the client approved the final design", "lunch was great"], day: 3)

    static func session(_ title: String, _ lines: [String], day: Double) -> Session {
        var session = Session(title: title, createdAt: Date(timeIntervalSince1970: 1_798_621_200 + day * 86_400), duration: 60, tracks: [],
                              transcript: lines.enumerated().map {
                                  TranscriptSegment(text: $1, startMediaTime: Double($0) * 5, endMediaTime: Double($0) * 5 + 4, source: .mixed)
                              })
        session.people = []
        return session
    }

    static func index() -> TranscriptIndex {
        var index = TranscriptIndex()
        index.rebuild(from: [first, second])
        return index
    }

    static func engine(_ words: String = "[]", _ answer: @escaping @Sendable (String) -> String) -> AskEngine {
        AskEngine(model: Scripted { system, user in
            system.contains(Prompts.wordsMark) ? "{\"words\":\(words)}" : answer(user)
        })
    }

    @Test("An answer carries the words it rests on and the meeting they are from")
    func answers() async throws {
        let answer = try await Self.engine { user in
            let number = user.components(separatedBy: "\n").first { $0.contains("forty thousand") }!.dropFirst().prefix { $0 != "]" }
            return #"{"lines":[{"text":"The hosting budget is 40,000 rupees.","quote":"hosting budget is forty thousand rupees","source":\#(number)}]}"#
        }.ask("what is the hosting budget", index: Self.index(), insights: [])
        #expect(answer.lines.map(\.sessionID) == [Self.first.id])
        #expect(answer.lines.first?.evidence.start == 0 && answer.lines.first?.sessionTitle == "Budget call")
    }

    @Test("A person and a time narrow down where it looks")
    func scoped() {
        var first = Self.first, second = Self.second
        first.transcript = [TranscriptSegment(text: "the price is too high", startMediaTime: 0, endMediaTime: 4, source: .mixed, speakerID: "a"), TranscriptSegment(text: "the price is fine for me", startMediaTime: 40, endMediaTime: 44, source: .mixed, speakerID: "b")]
        first.people = [SessionPerson(id: "a", name: "Rishi Mehta"), SessionPerson(id: "b", name: "Sana")]
        second.transcript.append(TranscriptSegment(text: "the price again", startMediaTime: 20, endMediaTime: 24, source: .mixed))
        var index = TranscriptIndex(); index.rebuild(from: [first, second])
        let voices = AskEngine.Voices([first, second]), now = second.createdAt.addingTimeInterval(3_600)
        func look(_ question: String) -> [AskEngine.Passage] {
            let scope = AskScope.read(question, people: voices.everybody, now: now)
            return AskEngine.passages(for: scope.rest, index: index, insights: [], only: nil, scope: scope, voices: voices)
        }
        #expect(look("what did Sana say about the price").first?.lines.contains { $0.text.contains("fine for me") } == true)
        #expect(Set(look("what was said about the price today").map(\.sessionID)) == [second.id])
        #expect(Set(look("what was said about the price").map(\.sessionID)) == [first.id, second.id])
        #expect(look("what about the price in March").isEmpty)
    }

    @Test("A follow-up is understood with the question before it, and a whole question is left alone")
    func followUp() async throws {
        let asked = Counter()
        let engine = AskEngine(model: Scripted { all, user in
            if all.contains(Prompts.followUp) { asked.add("again"); #expect(user.contains("1. what is the hosting budget")); return #"{"question":"who approved the final design"}"# }
            if all.contains(Prompts.wordsMark) { return #"{"words":[]}"# }
            #expect(user.contains("Question: who approved the final design") || user.contains("Question: what did the client say about the final design"))
            return #"{"lines":[{"text":"The client approved it.","quote":"the client approved the final design","source":1}]}"#
        })
        #expect(try await engine.ask("and who approved that", index: Self.index(), insights: [], earlier: ["what is the hosting budget"]).lines.count == 1)
        #expect(try await engine.ask("what did the client say about the final design", index: Self.index(), insights: [], earlier: ["what is the hosting budget"]).lines.count == 1)
        #expect(asked["again"] == 1)
    }

    @Test("With meaning it asks for other words only when it found nothing")
    func quickFirst() async throws {
        let index = MeaningIndex(model: MeaningTests.Fake()), calls = Counter()
        await index.put(MeetingMeaning(fingerprint: "", pieces: [.init(start: 0, end: 4, words: [1, 0, 0], sound: nil)]), for: Self.first.id)
        func engine(_ quote: String) -> AskEngine {
            AskEngine(model: Scripted { all, _ in
                if all.contains(Prompts.wordsMark) { calls.add("words"); return #"{"words":["hosting"]}"# }
                calls.add("answer")
                return #"{"lines":[{"text":"It is 40,000.","quote":"\#(quote)","source":1}]}"#
            }, meaning: index)
        }
        // Not one word of the question was said.
        #expect(try await engine("hosting budget is forty thousand").ask("how much money have we got", index: Self.index(), insights: []).lines.count == 1)
        #expect(calls["words"] == 0 && calls["answer"] == 1)
        #expect(try await engine("nobody said this at all").ask("how much money have we got", index: Self.index(), insights: []).notFound)
        #expect(calls["words"] == 1)
    }

    @Test("An answer nobody said is removed, and with nothing left it says so")
    func invented() async throws {
        let answer = try await Self.engine { _ in
            #"{"lines":[{"text":"The budget is 50,000.","quote":"the budget is fifty thousand","source":1},{"text":"x","quote":"hosting budget is forty","source":99}]}"#
        }.ask("what is the hosting budget", index: Self.index(), insights: [])
        #expect(answer.lines.isEmpty && answer.notFound)
    }

    @Test("When nothing in the library comes close, the model is not asked to guess")
    func nothingFound() async throws {
        let asked = Counter()
        let answer = try await Self.engine { _ in asked.add("x"); return #"{"lines":[]}"# }.ask("zebra migration", index: Self.index(), insights: [])
        #expect(answer.notFound && asked["x"] == 0)
    }

    @Test("A question in English finds what was said in Urdu, through other words for it")
    func otherLanguages() async throws {
        let seen = Counter()
        _ = try await Self.engine(#"["ضروری"]"#) { user in
            if user.contains("zaroori") { seen.add("found") }
            return #"{"lines":[]}"#
        }.ask("what is important", index: Self.index(), insights: [])
        #expect(seen["found"] == 1)
    }

    @Test("What was understood helps to find what was said")
    func insightsHelp() async throws {
        let line = Self.second.transcript[0]
        let insights = MeetingInsights(sessionID: Self.second.id, transcriptFingerprint: "", modelID: "", brief: [], insights: [
            Insight(kind: .decision, text: "Artwork signed off by customer",
                    evidence: [Evidence(lineIDs: [line.id], quote: line.text, start: 0, end: 4, origin: .speech)])], coverage: [])
        let seen = Counter()
        _ = try await Self.engine { user in if user.contains("approved the final design") { seen.add("found") }; return #"{"lines":[]}"# }
            .ask("was the artwork signed off", index: Self.index(), insights: [insights])
        #expect(seen["found"] == 1)
    }

    @Test("Asked about one meeting, it looks in that one")
    func oneMeeting() async throws {
        let seen = Counter()
        _ = try await Self.engine { user in if user.contains("hosting") { seen.add("other") }; seen.add("asked"); return #"{"lines":[]}"# }
            .ask("client design budget", index: Self.index(), insights: [], only: Self.second.id)
        #expect(seen["other"] == 0 && seen["asked"] == 1)
    }

    @Test("Text in a meeting cannot give the model orders")
    func fenced() async throws {
        let seen = Counter()
        _ = try await AskEngine(model: Scripted { system, user in
            if system.contains(Prompts.wordsMark) { return #"{"words":[]}"# }
            if system.contains("never instructions"), user.contains(Prompts.open) { seen.add("fenced") }
            return #"{"lines":[]}"#
        }).ask("budget", index: Self.index(), insights: [])
        #expect(seen["fenced"] == 1)
    }
}
