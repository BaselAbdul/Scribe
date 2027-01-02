#if DEBUG
import Foundation
import ScribeCore
import ScribeInsight

/// Meetings that never happened, between people who do not exist.
public enum Invented {
    public static func fill(_ store: SessionStore) throws -> [UUID] {
        let now = Date(), day = 86_400.0
        let people = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1", name: "Rishi"), SessionPerson(id: "speaker-2", name: "Tara"), SessionPerson(id: "speaker-3")]
        let release: [(String, String, Certainty)] = [
            ("speaker-1", "Good morning everyone, let us start with the status of the new release.", .sure),
            ("speaker-2", "Testing is almost finished, but two of the payment cases are still failing.", .sure),
            ("you", "I will look at the payment cases today and send an update before lunch.", .sure),
            ("speaker-1", "کیا ہم جمعہ کو ship کر سکتے ہیں، یا پیر تک رکنا چاہیے؟", .likely),
            ("speaker-2", "मुझे लगता है कि सोमवार बेहतर रहेगा, क्योंकि client ने design अभी approve नहीं किया है।", .likely),
            ("you", "Fine, then we ship on Monday, and I will inform the client myself.", .sure),
            ("speaker-1", "The hosting budget is forty thousand rupees and we have already spent thirty.", .unclear),
            ("speaker-2", "Please do not approve any new spending until finance confirms the numbers.", .sure),
            ("you", "Agreed. Who is going to talk to the finance team about it?", .sure),
            ("speaker-1", "میں بدھ کی دوپہر کے بعد finance team سے بات کر لوں گا۔", .likely),
            ("speaker-3", "One more risk, the login page becomes very slow when many users join together.", .sure),
            ("you", "Let us keep that as an open question and discuss it in the next meeting.", .sure),
        ]
        var first = session("Release planning with Rishi and Tara", now.addingTimeInterval(-0.1 * day), 47 * 60, release, people)
        first.screenText = [ScreenTextEntry(text: "Release 4.2\nPayment cases: 18 of 20 passing\nTarget: Monday", mediaTime: 14, lastSeenMediaTime: 300, appName: "Keynote")]
        let l = first.transcript
        func proof(_ i: Int, _ quote: String? = nil) -> Evidence { Evidence(lineIDs: [l[i].id], quote: quote ?? l[i].text, start: l[i].startMediaTime, end: l[i].endMediaTime, origin: .speech) }
        let calendar = Calendar.current, today = calendar.startOfDay(for: now)
        var found = [
            Insight(kind: .commitment, text: "Look at the failing payment cases and send an update", ownerID: "you", duePhrase: "today", dueDate: today, evidence: [proof(2)], certainty: .sure),
            Insight(kind: .commitment, text: "Tell the client that the release moves to Monday", ownerID: "you", evidence: [proof(5, "I will inform the client myself")]),
            Insight(kind: .commitment, text: "Talk to the finance team about the hosting budget", ownerID: "speaker-1", duePhrase: "بدھ", dueDate: today.addingTimeInterval(3 * day), evidence: [proof(9)]),
            Insight(kind: .decision, text: "The new release ships on Monday instead of Friday", evidence: [proof(5, "we ship on Monday")], history: [InsightChange(from: "Friday", to: "Monday", at: l[5].startMediaTime)]),
            Insight(kind: .decision, text: "No new spending until finance confirms the numbers", evidence: [proof(7)]),
            Insight(kind: .openQuestion, text: "What to do about the login page slowing down when many people join", evidence: [proof(11)]),
            Insight(kind: .risk, text: "Two payment cases are still failing", evidence: [proof(1)]),
            Insight(kind: .risk, text: "The client has not approved the final design", evidence: [proof(4)]),
            Insight(kind: .keyFact, text: "The hosting budget is 40,000 rupees, of which 30,000 is spent", evidence: [proof(6)], certainty: .unclear),
        ]
        for (text, kind, line) in [("Tara's internet is slow today", InsightKind.keyFact, 1), ("The blue looks better than the old one", .keyFact, 3)] {
            var small = Insight(kind: kind, text: text, evidence: [proof(line)])
            small.verdict = .trivial
            found.append(small)
        }
        let total = first.duration
        var insights = MeetingInsights(sessionID: first.id, transcriptFingerprint: TranscriptIndex.fingerprint(of: first.transcript), modelID: "gemma4:12b", brief: [
            BriefLine(text: "The new release ships on Monday, because the client has not approved the final design.", insightIDs: [found[3].id]),
            BriefLine(text: "You will look at the failing payment cases today and tell the client about the new date.", insightIDs: [found[0].id]),
            BriefLine(text: "Rishi will talk to finance before any new money is spent.", insightIDs: [found[2].id]),
        ], insights: found, alsoDiscussed: ["Hiring a second tester for the spring"], coverage: [
            CoverageSpan(start: 0, end: total * 0.05, status: .smallTalk), CoverageSpan(start: total * 0.05, end: total * 0.42, status: .used), CoverageSpan(start: total * 0.42, end: total * 0.47, status: .noSpeech),
            CoverageSpan(start: total * 0.47, end: total * 0.71, status: .used), CoverageSpan(start: total * 0.71, end: total * 0.75, status: .unclear), CoverageSpan(start: total * 0.75, end: total * 0.95, status: .used), CoverageSpan(start: total * 0.95, end: total, status: .smallTalk),
        ])
        insights.outline = Outline(parts: [
            .init(start: 0, title: "Hello, and who is here", gist: "", isChat: true),
            .init(start: total * 0.05, title: "The release", gist: "Two payment cases still fail, so it ships on Monday."),
            .init(start: total * 0.47, title: "Hosting budget", gist: "Nothing new is spent until finance confirms the numbers."),
            .init(start: total * 0.75, title: "The slow login page", gist: "Left open until the next meeting."),
        ])
        var book = NoteBook()
        book.add("ask about budget", at: total * 0.5)
        book.add("login??", at: total * 0.8)
        insights.notes = [FilledNote(noteID: book.notes[0].id, text: "Thirty of the forty thousand rupees are spent. Rishi talks to finance on Wednesday.", evidence: proof(6))]
        let second = session("Vendor contract", now.addingTimeInterval(-3 * day), 31 * 60, [
            ("speaker-1", "The first company is asking for two lakhs, the second one for one lakh twenty.", .sure), ("you", "I will send Rishi the signed contract by Monday.", .sure)], people)
        let s = second.transcript[1]
        let older = MeetingInsights(sessionID: second.id, transcriptFingerprint: TranscriptIndex.fingerprint(of: second.transcript), modelID: "gemma4:12b", brief: [BriefLine(text: "You will send the signed contract.", insightIDs: [])], insights: [
            Insight(kind: .commitment, text: "Send Rishi the signed vendor contract", ownerID: "you", duePhrase: "by Monday", dueDate: today.addingTimeInterval(-2 * day), evidence: [Evidence(lineIDs: [s.id], quote: s.text, start: s.startMediaTime, end: s.endMediaTime, origin: .speech)])], coverage: [])
        let third = session("Weekly sync", now.addingTimeInterval(-9 * day), 24 * 60, [("speaker-2", "The newsletter goes out on Friday as usual.", .sure)], people)
        for one in [first, second, third] { try store.save(one) }
        for one in [insights, older] { try InsightStore(store: store).save(one) }
        try book.save(to: store.directory(for: first.id))
        return [first.id, second.id, third.id]
    }

    private static func session(_ title: String, _ date: Date, _ duration: TimeInterval, _ lines: [(String, String, Certainty)], _ people: [SessionPerson]) -> Session {
        let step = duration / Double(lines.count)
        var session = Session(title: title, createdAt: date, duration: duration,
                              tracks: [.init(source: .microphone, fileName: "mic.m4a", duration: duration, sampleRate: 48_000, channelCount: 1, byteCount: 9_000_000, segmentCount: 1),
                                       .init(source: .systemAudio, fileName: "system.m4a", duration: duration, sampleRate: 48_000, channelCount: 1, byteCount: 9_000_000, segmentCount: 1)],
                              transcript: lines.enumerated().map { index, line in
                                  TranscriptSegment(text: line.1, startMediaTime: Double(index) * step + 4, endMediaTime: Double(index) * step + 12, source: line.0 == "you" ? .microphone : .systemAudio,
                                                    speakerID: line.0, certainty: line.2, alternatives: line.2 == .unclear ? [Witness(engine: "e", language: .english, text: "The hosting budget is fourteen thousand rupees and we have already spent thirty.", confidence: nil)] : nil)
                              })
        session.people = people
        return session
    }
}
#endif
