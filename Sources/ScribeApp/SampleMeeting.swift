import AVFoundation
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// A minute and a half of an invented meeting, read and ready, to try things on before
/// anything is recorded or downloaded.
///
/// Spoken by this Mac's own voices when it is asked for, so there is nothing to ship and no
/// real person in it.
@MainActor
enum SampleMeeting {
    private struct Line { var who: String, voice: [String], text: String }
    private static let you = ["Daniel", "Samantha"], rishi = ["Rishi", "Daniel"], sara = ["Samantha", "Karen"], lekha = ["Lekha"]
    private static let script = [
        Line(who: "speaker-1", voice: rishi, text: "Good morning. Let us talk about the launch, because the date is not clear to everybody."),
        Line(who: "speaker-2", voice: sara, text: "Testing is nearly finished, but two of the payment tests are still failing."),
        Line(who: "you", voice: you, text: "I will look at the payment tests today and write to both of you tonight."),
        Line(who: "speaker-1", voice: rishi, text: "Can we still launch on Friday?"),
        Line(who: "speaker-2", voice: sara, text: "I would rather wait. The customer has not seen the final design yet."),
        Line(who: "you", voice: you, text: "Then we launch on Tuesday and not on Friday. I will tell the customer myself."),
        Line(who: "speaker-3", voice: lekha, text: "ठीक है, मैं design team से बात कर लूँगी।"),
        Line(who: "speaker-1", voice: rishi, text: "The budget for hosting is four hundred a month, and we have used half of it."),
        Line(who: "speaker-2", voice: sara, text: "Who is going to train the new support people?"),
        Line(who: "speaker-1", voice: rishi, text: "Nobody knows yet. Let us keep that open until next week."),
        Line(who: "you", voice: you, text: "Good. It is a lovely day outside, by the way."),
        Line(who: "speaker-2", voice: sara, text: "It is. Talk to you soon."),
    ]

    enum Problem: Error { case voices }

    /// - Returns: the meeting, saved like any other.
    static func make(in engine: RecordingEngine) async throws -> UUID {
        let store = engine.store, id = UUID(), folder = store.directory(for: id)
        try store.createDirectory(for: id)
        do {
            let file = folder.appendingPathComponent("mixed.m4a"), script = script
            let times = try await Task.detached(priority: .userInitiated) { try speak(script.map { ($0.voice, $0.text) }, to: file) }.value
            let lines = zip(script, times).map { line, time in
                TranscriptSegment(text: line.who == "speaker-3" ? "ٹھیک ہے، میں design team سے بات کر لوں گی۔" : line.text, startMediaTime: time.start, endMediaTime: time.end, localeIdentifier: line.who == "speaker-3" ? "ur_PK" : "en_US", source: .mixed,
                                  speakerID: line.who, certainty: .sure)
            }
            let length = (times.last?.end ?? 0) + 1
            var session = Session(id: id, title: "A sample meeting", duration: length, tracks: [.init(source: .mixed, fileName: "mixed.m4a", duration: length, sampleRate: 48_000, channelCount: 1, byteCount: 0, segmentCount: 1)], transcript: lines, titleSource: .user)
            session.people = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1", name: "Rishi"), SessionPerson(id: "speaker-2", name: "Sara"), SessionPerson(id: "speaker-3")]
            session.isSample = true
            try store.save(session)
            var notes = NoteBook(), found = findings(session)
            notes.add("budget?", at: times[7].end + 1)
            let said = session.transcript[7]
            found.notes = [FilledNote(noteID: notes.notes[0].id, text: "Hosting may cost 400 a month, and half of that is used.", evidence: Evidence(lineIDs: [said.id], quote: said.text, start: said.startMediaTime, end: said.endMediaTime, origin: .speech))]
            try InsightStore(store: store).save(found)
            try notes.save(to: folder)
            return id
        } catch {
            try? store.delete(id: id)
            throw error
        }
    }

    private static func findings(_ session: Session) -> MeetingInsights {
        let l = session.transcript
        func proof(_ index: Int, _ quote: String, _ english: String? = nil) -> Evidence { Evidence(lineIDs: [l[index].id], quote: quote, start: l[index].startMediaTime, end: l[index].endMediaTime, origin: .speech, english: english) }
        func day(_ offset: Int) -> Date? { Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: session.createdAt)) }
        var all = [
            Insight(kind: .commitment, text: "Look at the failing payment tests and write to Rishi and Sara", ownerID: "you", duePhrase: "tonight", dueDate: day(0), evidence: [proof(2, "I will look at the payment tests today")]),
            Insight(kind: .commitment, text: "Tell the customer about the new date", ownerID: "you", evidence: [proof(5, "I will tell the customer myself")]),
            Insight(kind: .commitment, text: "Talk to the design team", ownerID: "speaker-3", evidence: [proof(6, "میں design team سے بات کر لوں گی", "I will talk to the design team")]),
            Insight(kind: .decision, text: "The launch moves from Friday to Tuesday", evidence: [proof(5, "we launch on Tuesday and not on Friday")]),
            Insight(kind: .openQuestion, text: "Who will train the new support people", evidence: [proof(8, "Who is going to train the new support people")]),
            Insight(kind: .risk, text: "Two payment tests are still failing", evidence: [proof(1, "two of the payment tests are still failing")]),
            Insight(kind: .keyFact, text: "Hosting may cost 400 a month, and half of that is used", evidence: [proof(7, "budget for hosting is four hundred a month")]),
            Insight(kind: .keyFact, text: "The weather is lovely today", evidence: [proof(10, "It is a lovely day outside")]),
        ]
        all[7].verdict = .trivial
        var found = MeetingInsights(sessionID: session.id, transcriptFingerprint: TranscriptIndex.fingerprint(of: l), modelID: "sample", brief: [
            BriefLine(text: "The launch moves from Friday to Tuesday, because the customer has not seen the final design.", insightIDs: [all[3].id]),
            BriefLine(text: "You will look at the failing payment tests today and tell the customer about the new date.", insightIDs: [all[0].id, all[1].id]),
        ], insights: all, coverage: [CoverageSpan(start: 0, end: l[9].endMediaTime, status: .used), CoverageSpan(start: l[9].endMediaTime, end: session.duration, status: .smallTalk)])
        found.refused = 0
        found.outline = Outline(parts: [.init(start: 0, title: "When to launch", gist: "Two tests fail, so the launch moves to Tuesday."), .init(start: l[7].startMediaTime, title: "Money and people", gist: "Half the hosting budget is used, and nobody trains the support people yet."),
                                        .init(start: l[10].startMediaTime, title: "Goodbye", gist: "", isChat: true)])
        return found
    }

    /// Says every line, one after the other, into one file.
    private nonisolated static func speak(_ lines: [(voices: [String], text: String)], to file: URL) throws -> [(start: Double, end: Double)] {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let out = try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000], commonFormat: .pcmFormatFloat32, interleaved: false)
        func quiet(_ seconds: Double) throws {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 48_000))!
            buffer.frameLength = buffer.frameCapacity
            try out.write(from: buffer)
        }
        try quiet(0.5)
        var times: [(Double, Double)] = []
        for line in lines {
            let spoken = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-sample-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: spoken) }
            // The first of these voices that this Mac has, and otherwise its own.
            guard (line.voices.map { ["-v", $0] } + [[]]).contains(where: { voice in
                let say = Process()
                say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                say.arguments = voice + ["--file-format=WAVE", "--data-format=LEI16@48000", "-o", spoken.path, line.text]
                say.standardError = FileHandle.nullDevice
                guard (try? say.run()) != nil else { return false }
                say.waitUntilExit()
                return say.terminationStatus == 0 && ((try? AVAudioFile(forReading: spoken))?.length ?? 0) > 9_600
            }), let audio = try? AVAudioFile(forReading: spoken), let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)) else { throw Problem.voices }
            try audio.read(into: buffer)
            let start = Double(out.length) / 48_000
            try out.write(from: buffer)
            times.append((start, Double(out.length) / 48_000))
            try quiet(0.45)
        }
        return times.map { (start: $0.0, end: $0.1) }
    }
}

/// The way to it, for somebody who has recorded nothing yet.
@MainActor
struct SampleMeetingButton: View {
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var isMaking = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(isMaking ? "Getting It Ready…" : "Try It on a Sample Meeting", systemImage: "play.rectangle") {
                isMaking = true
                Task {
                    do {
                        let id = try await SampleMeeting.make(in: engine)
                        engine.reloadSessions()
                        for _ in 0..<50 where !engine.sessions.contains(where: { $0.id == id }) { try? await Task.sleep(for: .milliseconds(40)) }
                        assistant.load()
                        engine.revealSession(id)
                    } catch { problem = "The sample could not be made on this Mac. Record a minute of anything instead, and the same will happen with it." }
                    isMaking = false
                }
            }
            .controlSize(.large).disabled(isMaking)
            if let problem { Text(problem).quiet() }
        }
    }
}

/// Over the sample, so that nobody takes it for something that happened.
@MainActor
struct SampleBanner: View {
    var session: Session
    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        if session.isSample == true {
            Banner(symbol: "theatermasks", text: "This is a sample. Nobody in it is real.", detail: "Press a time to hear the proof, tick a promise, or open the transcript. It counts for nothing in Promises.") {
                Button("Remove It") { engine.deleteSession(session.id) }
            }
            .padding(.horizontal, -Space.large)
        }
    }
}
