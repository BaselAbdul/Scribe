import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight
@testable import ScribeMind

/// The summary is in English, all of it, whatever was spoken. The transcript is not
/// touched.
@Suite("EnglishSummary")
struct EnglishSummaryTests {

    @Test("English is left alone", arguments: [
        "Send the revised plan by Thursday.", "The main risk is the hosting budget.", "Okay.", "We ship on Monday, and I will inform the client myself.", "Budget: 40,000 rupees",
        "Rishi will talk to the finance team.", "The sun sets at six so we leave at five.", "",
    ])
    func english(_ text: String) { #expect(EnglishText.isEnglish(text)) }

    @Test("Anything else is not English, in any letters", arguments: [
        "میں کل کر دوں گا", "मुझे कम से कम दो दिन चाहिए", "vendor والا معاملہ", "ye bohot zaroori hai", "main kal bhej dunga", "kal tak", "agle hafte", "The plan is تیار",
    ])
    func other(_ text: String) { #expect(!EnglishText.isEnglish(text)) }

    static let urdu = "میں کل تک رپورٹ بھیج دوں گا"

    static func meeting() -> MeetingInsights {
        let first = Insight(kind: .commitment, text: "Send the report", ownerID: "you", duePhrase: "کل تک",
                            evidence: [Evidence(lineIDs: [UUID()], quote: urdu, start: 5, end: 9, origin: .speech)],
                            history: [InsightChange(from: "پیر", to: "کل تک", at: 5)])
        let second = Insight(kind: .decision, text: "Ship on Monday", evidence: [Evidence(lineIDs: [UUID()], quote: "we will ship on Monday", start: 20, end: 24, origin: .speech)])
        return MeetingInsights(sessionID: UUID(), transcriptFingerprint: "f", modelID: "m", brief: [BriefLine(text: "You will send the report.", insightIDs: [first.id])], insights: [first, second],
                               alsoDiscussed: ["دفتر کی چھٹی"], coverage: [])
    }

    static let dictionary = [urdu: "I will send the report by tomorrow", "کل تک": "by tomorrow", "پیر": "Monday", "دفتر کی چھٹی": "The office holiday"]

    @Test("What is missing is every piece that is not English, once")
    func missing() {
        #expect(Set(EnglishSummary.missing(in: Self.meeting())) == Set(Self.dictionary.keys))
    }

    @Test("Every word that is shown is English, and the words as they were spoken are kept")
    func filled() {
        let before = Self.meeting(), after = EnglishSummary.filling(before, with: Self.dictionary)
        #expect(EnglishSummary.missing(in: after).isEmpty)
        #expect(after.insights[0].evidence[0].quote == Self.urdu && after.insights[0].evidence[0].shown == "I will send the report by tomorrow")
        #expect(after.insights[1].evidence[0].shown == "we will ship on Monday" && after.insights[1].evidence[0].english == nil)
        #expect(after.insights[0].duePhrase == "by tomorrow" && after.insights[0].history == [InsightChange(from: "Monday", to: "by tomorrow", at: 5)])
        #expect(after.alsoDiscussed == ["The office holiday"] && after.insights.map(\.id) == before.insights.map(\.id))
    }

    @Test("Until there is English for a quote, the original is not shown instead")
    func waiting() {
        let quote = Self.meeting().insights[0].evidence[0]
        #expect(quote.shown == nil && quote.language == "Urdu")
        #expect(Evidence(lineIDs: [], quote: "मुझे दो दिन चाहिए", start: 0, end: 1, origin: .speech).language == "Hindi")
    }

    @Test("A summary saved before this can still be read")
    func older() throws {
        let old = #"{"lineIDs":[],"quote":"we ship","start":1,"end":2,"origin":"speech"}"#
        #expect(try JSONDecoder().decode(Evidence.self, from: Data(old.utf8)).english == nil)
    }

    @Test("The translator fills a summary, asks again for what came back in Urdu, and never puts Urdu in")
    func translated() async throws {
        let calls = Counter()
        let model = Scripted { _, user in
            let again = calls.add("asked") > 1
            // Answers in the order in which it was asked.
            let lines = user.split(separator: "\n").compactMap { line -> String? in
                guard line.first == "[", let end = line.firstIndex(of: "]"), let number = Int(line[line.index(after: line.startIndex)..<end]) else { return nil }
                let text = line[line.index(after: end)...].trimmingCharacters(in: .whitespaces)
                return #"{"number":\#(number),"english":"\#(!again && text == "پیر" ? "پیر" : Self.dictionary[text] ?? "?")"}"#
            }
            return #"{"lines":[\#(lines.joined(separator: ","))]}"#
        }
        let after = try await Translator(model: model).summary(Self.meeting())
        #expect(EnglishSummary.missing(in: after).isEmpty && calls["asked"] == 2)
    }

    @Test("Without the model the summary is the one there was")
    func unavailable() async {
        let before = Self.meeting(), model = Scripted { _, _ in throw MindError.unavailable(.notRunning) }
        await #expect(throws: MindError.self) { try await Translator(model: model).summary(before) }
    }

    @Test("Reading a meeting ends with a summary in English")
    func analysed() async throws {
        let meeting = Sample.meeting([("you", Self.urdu)])
        let reply = Sample.items([Sample.item("commitment", "Send the report", Self.urdu, owner: "You", due: "کل تک")])
        let analyst = MeetingAnalyst(model: Scripted { all, _ in
            if all.contains("into plain, natural English") { return #"{"lines":[{"number":1,"english":"I will send the report by tomorrow"},{"number":2,"english":"by tomorrow"}]}"# }
            if all.contains(Prompts.briefMark) { return #"{"lines":[]}"# }
            if all.contains(Prompts.restMark) { return #"{"runs":[]}"# }
            return all.contains(Prompts.missingMark) || all.contains(Prompts.netMark) ? Sample.items([]) : reply
        })
        let found = try await analyst.understand(meeting, id: UUID())
        #expect(EnglishSummary.missing(in: found).isEmpty)
        #expect(found.insights.first?.evidence.first?.quote == Self.urdu && found.insights.first?.evidence.first?.shown != nil)
    }
}
