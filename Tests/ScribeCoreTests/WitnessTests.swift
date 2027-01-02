import Foundation
import Testing
@testable import ScribeCore

/// Choosing between what several recognisers heard, and saying how sure we are.
@Suite("Witness")
struct WitnessTests {

    static let urdu = SoundSkeletonSamples.urdu
    static let hindi = SoundSkeletonSamples.hindi
    static let roman = SoundSkeletonSamples.roman

    func w(_ engine: String, _ text: String, _ confidence: Double?,
           _ language: TranscriptLanguage = .urdu) -> Witness {
        Witness(engine: engine, language: language, text: text, confidence: confidence)
    }

    @Test("Two recognisers agreeing is sure, and preference picks the text")
    func agreementIsSure() throws {
        let chosen = try #require(WitnessChooser.choose(
            [w("indic", Self.hindi, 0.6, .hindi), w("whisper", Self.urdu, 0.7)],
            preference: ["whisper", "indic"]))
        #expect(chosen.certainty == .sure)
        #expect(chosen.witness.engine == "whisper")
        #expect(chosen.alternatives.map(\.engine) == ["indic"])
    }

    @Test("One recogniser agreeing with itself proves nothing")
    func sameEngineIsNotIndependent() throws {
        let chosen = try #require(WitnessChooser.choose(
            [w("whisper", Self.urdu, 0.7), w("whisper", Self.hindi, 0.7, .hindi)],
            preference: ["whisper"]))
        #expect(chosen.certainty != .sure)
    }

    @Test("Agreement outranks preference")
    func agreementBeatsPreference() throws {
        let chosen = try #require(WitnessChooser.choose(
            [w("whisper", "ye pustak bahut rochak hai", 0.5),
             w("indic", Self.hindi, 0.6, .hindi),
             w("apple", Self.roman, 0.4, .english)],
            preference: ["whisper", "indic", "apple"]))
        #expect(chosen.witness.engine == "indic")
        #expect(chosen.alternatives.contains { $0.engine == "whisper" })
    }

    @Test("A lone reading is only as good as its confidence", arguments: [
        (0.85, Certainty.likely), (0.80, .likely), (0.79, .unclear), (0.40, .unclear),
    ])
    func loneReading(confidence: Double, expected: Certainty) {
        #expect(WitnessChooser.choose([w("whisper", Self.urdu, confidence)],
                                      preference: ["whisper"])?.certainty == expected)
    }

    /// whisper translated the second half of a line into English. The first half
    /// matched what others heard well enough to look like agreement.
    @Test("Agreeing about half of a line is not being sure of it")
    func halfAgreementIsLikely() {
        let half = "Then please update the client that the meeting has moved to Thursday. Okay, I will send the client to the email today."
        let whole = "then please update the client that the meeting has moved to thursday theek hai main client ko aaj hi email bhej dungi"
        #expect(WitnessChooser.choose([w("whisper", half, 0.9, .english), w("indic", whole, 0.8)],
                                      preference: ["whisper", "indic"])?.certainty == .likely)
    }

    @Test("Agreement on a mumble is likely, not sure")
    func weakAgreementIsLikely() {
        #expect(WitnessChooser.choose(
            [w("whisper", Self.urdu, 0.4), w("indic", Self.hindi, nil, .hindi)],
            preference: ["whisper", "indic"])?.certainty == .likely)
    }

    @Test("No confidence is not high confidence")
    func missingConfidenceIsUnclear() {
        #expect(WitnessChooser.choose([w("indic", Self.hindi, nil)],
                                      preference: ["indic"])?.certainty == .unclear)
    }

    @Test("Blank readings are not readings")
    func blanksAreDropped() {
        #expect(WitnessChooser.choose([w("whisper", "  ", 0.9)], preference: ["whisper"]) == nil)
        #expect(WitnessChooser.choose([], preference: ["whisper"]) == nil)
    }

    /// The new ear is as sure of what it makes up in silence as of what was said. So it
    /// gives no opinion of itself, and only somebody else can make a line sure.
    @Test("A listener that cannot judge itself is judged by the others")
    func withoutOpinion() throws {
        let alone = try #require(WitnessChooser.choose([w("tara", Self.hindi, nil, .hindi)], preference: ["tara", "whisper", "indic"]))
        #expect(alone.certainty == .unclear && !alone.isBacked)
        let backed = try #require(WitnessChooser.choose([w("tara", Self.hindi, nil, .hindi), w("indic", Self.urdu, 0.9)], preference: ["tara", "whisper", "indic"]))
        #expect(backed.witness.engine == "tara" && backed.certainty == .sure && backed.isBacked)
        let disputed = try #require(WitnessChooser.choose([w("tara", "we dropped the green plane", nil, .english), w("whisper", Self.urdu, 0.9), w("indic", Self.hindi, 0.9, .hindi)], preference: ["tara", "whisper", "indic"]))
        #expect(disputed.witness.engine == "whisper", "Two against one")
    }

    @Test("An engine nobody ranked is used last, not lost")
    func unrankedEngineIsKept() {
        let chosen = WitnessChooser.choose([w("new", Self.urdu, 0.9), w("whisper", "ship it", 0.9, .english)],
                                           preference: ["whisper"])
        #expect(chosen?.witness.engine == "whisper")
        #expect(chosen?.alternatives.map(\.engine) == ["new"])
    }

    // MARK: Old recordings

    @Test("A recording saved before any of this still opens, and is not rewritten with blanks")
    func oldRecordingsAreUntouched() throws {
        let json = """
        {"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","title":"Stand-Up","createdAt":"2026-09-09T03:25:00Z",
         "duration":12,"timeline":\(Self.emptyTimeline()),"tracks":[],"pauseCount":0,
         "transcript":[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FE","text":"ship it",
                        "startMediaTime":1,"endMediaTime":2}]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let session = try decoder.decode(Session.self, from: Data(json.utf8))
        let line = try #require(session.transcript.first)
        #expect(session.people == nil)
        #expect(line.speakerID == nil && line.certainty == nil && line.alternatives == nil)

        let written = String(decoding: try JSONEncoder().encode(session), as: UTF8.self)
        for key in ["people", "speakerID", "certainty", "alternatives"] {
            #expect(!written.contains("\"\(key)\""))
        }
    }

    @Test("People, certainty and other readings survive being saved")
    func newFieldsRoundTrip() throws {
        var line = TranscriptSegment(text: Self.urdu, startMediaTime: 0, endMediaTime: 2)
        line.speakerID = "S1"
        line.certainty = .unclear
        line.alternatives = [w("indic", Self.hindi, 0.5, .hindi)]
        var session = Session(transcript: [line])
        session.people = [SessionPerson(id: "S1", name: nil, isUser: false)]
        let back = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session))
        #expect(back.transcript == [line])
        #expect(back.people == session.people)
    }

    static func emptyTimeline() -> String {
        String(decoding: (try? JSONEncoder().encode(RecordingTimeline())) ?? Data("{}".utf8), as: UTF8.self)
    }
}

enum SoundSkeletonSamples {
    static let urdu = "مجھے ایک ضروری بات کرنی ہے"
    static let hindi = "मुझे एक ज़रूरी बात करनी है"
    static let roman = "mujhe ek zaroori baat karni hai"
}
