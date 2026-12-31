import Foundation
import Testing
@testable import ScribeCore

/// Turning anonymous voices on two tracks into people.
@Suite("PeopleMapper")
struct PeopleMapperTests {

    func turn(_ start: Double, _ end: Double, _ voice: String, _ source: AudioSource) -> VoiceTurn {
        VoiceTurn(start: start, end: end, voiceID: voice, source: source)
    }

    @Test("Your voice is you, and the others are numbered as they first speak")
    func aNormalCall() {
        let mapped = PeopleMapper.map(
            microphone: [turn(5, 15, "m", .microphone)],
            call: [turn(20, 30, "z", .systemAudio), turn(0, 10, "q", .systemAudio),
                   turn(40, 50, "a", .systemAudio)],
            mixed: [])
        #expect(mapped.people.map(\.id) == ["speaker-1", "you", "speaker-2", "speaker-3"])
        #expect(mapped.people.map(\.displayName) == ["Speaker 1", "You", "Speaker 2", "Speaker 3"])
        #expect(mapped.people.filter { $0.isUser }.map(\.id) == ["you"])
        #expect(mapped.turns.map(\.voiceID) == ["speaker-1", "you", "speaker-2", "speaker-3"])
        #expect(mapped.turns.map(\.start) == [0, 5, 20, 40])
    }

    @Test("Never unmuting is not an error, and invents no you")
    func silentMicrophone() {
        let mapped = PeopleMapper.map(microphone: [], call: [turn(0, 10, "a", .systemAudio)], mixed: [])
        #expect(mapped.people.map(\.id) == ["speaker-1"])
        #expect(!mapped.people.contains { $0.isUser })
    }

    @Test("Two people sharing one microphone: neither is assumed to be you")
    func sharedRoom() {
        let mapped = PeopleMapper.map(microphone: [turn(0, 30, "a", .microphone), turn(30, 55, "b", .microphone)],
                                      call: [], mixed: [])
        #expect(mapped.people.map(\.displayName) == ["In the room 1", "In the room 2"])
        #expect(!mapped.people.contains { $0.isUser })
    }

    @Test("A colleague leaning in does not stop you being you", arguments: [(80.0, true), (79.0, false)])
    func mostlyYou(yours: Double, isYou: Bool) {
        let mapped = PeopleMapper.map(
            microphone: [turn(0, yours, "a", .microphone), turn(yours, 100, "b", .microphone)],
            call: [], mixed: [])
        #expect(mapped.people.contains { $0.isUser } == isYou)
        #expect(mapped.people.count == 2)
    }

    @Test("With only the mix there is nothing to say which voice is yours")
    func mixedOnly() {
        let mapped = PeopleMapper.map(microphone: [], call: [],
                                      mixed: [turn(0, 10, "a", .mixed), turn(10, 20, "b", .mixed)])
        #expect(mapped.people.map(\.displayName) == ["Speaker 1", "Speaker 2"])
        #expect(!mapped.people.contains { $0.isUser })
    }

    @Test("The mix is ignored when the real tracks are there")
    func mixIsAFallback() {
        let mapped = PeopleMapper.map(microphone: [turn(0, 10, "m", .microphone)], call: [],
                                      mixed: [turn(0, 10, "x", .mixed)])
        #expect(mapped.people.map(\.id) == ["you"])
    }

    @Test("A voice heard for under five seconds is someone, not a new person")
    func strayVoices() {
        let mapped = PeopleMapper.map(
            microphone: [],
            call: [turn(0, 20, "a", .systemAudio), turn(20, 22, "b", .systemAudio),
                   turn(30, 34, "c", .systemAudio)],
            mixed: [])
        #expect(mapped.people.map(\.displayName) == ["Speaker 1", "Someone"])
        #expect(mapped.turns.map(\.voiceID) == ["speaker-1", "someone", "someone"])
    }

    /// Otherwise a ten-second meeting would contain nobody.
    @Test("A very short recording still has people in it")
    func shortRecording() {
        let mapped = PeopleMapper.map(microphone: [turn(0, 2, "m", .microphone)],
                                      call: [turn(2, 5, "a", .systemAudio)], mixed: [])
        #expect(mapped.people.map(\.id) == ["you", "speaker-1"])
    }

    // MARK: Flicker

    /// On a noisy call half the turns the detector gave were a tenth of a second.
    @Test("A voice that flickers for a moment has not taken the floor")
    func flickerSettles() {
        var turns: [VoiceTurn] = []
        for step in 0..<40 {   // four seconds, mostly a
            let start = Double(step) * 0.1
            turns.append(turn(start, start + 0.1, step % 4 == 3 ? "b" : "a", .systemAudio))
        }
        let settled = PeopleMapper.settled(turns)
        #expect(settled.map(\.voiceID) == ["a"])
        #expect(abs(settled[0].start) < 0.11 && abs(settled[0].end - 4) < 0.11)
    }

    @Test("A real change of speaker stays where it was")
    func realTurnsStay() {
        let settled = PeopleMapper.settled([turn(0, 3, "a", .systemAudio), turn(3.1, 6, "b", .systemAudio)])
        #expect(settled.map(\.voiceID) == ["a", "b"])
        #expect(abs(settled[0].end - 3) < 0.11 && abs(settled[1].start - 3.1) < 0.11)
    }

    @Test("A short yes between two sentences is still somebody's")
    func shortAnswersSurviveSettling() {
        let settled = PeopleMapper.settled([turn(0, 3, "a", .systemAudio), turn(3.2, 3.7, "b", .systemAudio),
                                            turn(3.9, 6, "a", .systemAudio)])
        #expect(settled.map(\.voiceID) == ["a", "b", "a"])
    }

    @Test("One person at a time on a track, but tracks do not affect each other")
    func oneAtATime() {
        let settled = PeopleMapper.settled([turn(0, 6, "a", .systemAudio), turn(2, 2.6, "b", .systemAudio),
                                            turn(1, 4, "you", .microphone)])
        let far = settled.filter { $0.source == .systemAudio }
        for (one, next) in zip(far, far.dropFirst()) { #expect(next.start >= one.end) }
        #expect(settled.filter { $0.source == .microphone }.count == 1)
    }

    @Test("Silence stays silence, and nothing gives nothing")
    func silenceStays() {
        let settled = PeopleMapper.settled([turn(0, 1, "a", .mixed), turn(5, 6, "a", .mixed)])
        #expect(settled.count == 2)
        #expect(PeopleMapper.settled([]).isEmpty)
    }

    @Test("A name somebody typed is what is shown")
    func namesWin() {
        #expect(SessionPerson(id: "speaker-2", name: "Sana").displayName == "Sana")
        #expect(SessionPerson(id: "speaker-2", name: "  ").displayName == "Speaker 2")
    }

    // MARK: Echo

    func line(_ text: String, _ start: Double, _ source: AudioSource) -> TranscriptSegment {
        TranscriptSegment(text: text, startMediaTime: start, endMediaTime: start + 3, source: source)
    }

    @Test("What the microphone overheard from the call is said once")
    func echoesAreDropped() {
        let kept = PeopleMapper.droppingEchoes(from: [
            line("we will ship the new build on friday", 10, .systemAudio),
            line("we'll ship a new build on Friday", 10.2, .microphone),
            line("sounds good to me, I will tell the team", 14, .microphone),
        ])
        #expect(kept.map(\.source) == [.systemAudio, .microphone])
        #expect(kept.last?.text.hasPrefix("sounds good") == true)
    }

    @Test("Repeating something later is not an echo")
    func laterRepeatsAreKept() {
        let kept = PeopleMapper.droppingEchoes(from: [
            line("we will ship the new build on friday", 10, .systemAudio),
            line("so we will ship the new build on friday", 20, .microphone),
        ])
        #expect(kept.count == 2)
    }

    /// Two people saying yes together is agreement, and it matters who agreed.
    // MARK: The same words twice

    func call(_ text: String, _ start: Double, _ end: Double) -> TranscriptSegment {
        TranscriptSegment(text: text, startMediaTime: start, endMediaTime: end, source: .systemAudio)
    }

    @Test("Words already in a longer line over the same moment are not written again")
    func repeatsAreDropped() {
        let kept = PeopleMapper.droppingRepeats(from: [
            call("ٹھیک ہے میں کلائنٹ کو آج ہی ای میل بھیج دوں گی", 31.3, 34.5),
            call("hi email bhej dungi", 33, 34.5),
            call("Great, and who will prepare the presentation?", 34.8, 37.4),
        ])
        #expect(kept.map(\.startMediaTime) == [31.3, 34.8])
    }

    @Test("Different words over the same moment are two people talking")
    func realOverlapIsKept() {
        #expect(PeopleMapper.droppingRepeats(from: [
            call("we should move the whole launch to Monday", 10, 14), call("no no, Friday is fine", 12, 14),
        ]).count == 2)
    }

    @Test("The same words at another moment, or on the other track, are kept")
    func repeatsElsewhereAreKept() {
        #expect(PeopleMapper.droppingRepeats(from: [
            call("we ship on Friday then", 10, 12), call("we ship on Friday", 13, 15), line("we ship on Friday", 10, .microphone),
        ]).count == 3)
        #expect(PeopleMapper.droppingRepeats(from: []).isEmpty)
    }

    @Test("Of two identical lines one is kept")
    func identicalLines() {
        #expect(PeopleMapper.droppingRepeats(from: [call("okay then", 1, 2), call("okay then", 1, 2)]).count == 1)
    }

    @Test("Short answers given at the same moment are both kept")
    func shortAnswersAreKept() {
        #expect(PeopleMapper.droppingEchoes(from: [
            line("yes", 10, .systemAudio), line("yes", 10.1, .microphone),
        ]).count == 2)
    }

    /// Improving a meeting a second time numbers everybody afresh.
    @Test("Names that were typed stay with the people who spoke at those times")
    func names() {
        func line(_ who: String, _ start: Double, _ end: Double) -> TranscriptSegment { TranscriptSegment(text: "x", startMediaTime: start, endMediaTime: end, source: .mixed, speakerID: who) }
        let old = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1", name: "Rishi"), SessionPerson(id: "speaker-2", name: "Tara"), SessionPerson(id: "speaker-3")]
        let before = [line("speaker-1", 0, 10), line("speaker-2", 10, 20), line("speaker-3", 20, 30), line("you", 30, 40)]
        let new = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1"), SessionPerson(id: "speaker-2"), SessionPerson(id: "speaker-3"), SessionPerson(id: "speaker-4")]
        let after = [line("speaker-2", 0.2, 9.8), line("speaker-1", 10.5, 19), line("speaker-3", 21, 29), line("speaker-4", 50, 60), line("you", 30, 40)]
        #expect(PeopleMapper.keepingNames(of: old, before, on: new, after).map(\.name) == [nil, "Tara", "Rishi", nil, nil])
        #expect(PeopleMapper.keepingNames(of: [], [], on: new, after) == new)
    }
}
