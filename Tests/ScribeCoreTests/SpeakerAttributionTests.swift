import Foundation
import Testing
@testable import ScribeCore

/// What a recording is and is not allowed to claim about who was speaking.
///
/// The assertions that matter here are the negative ones. Getting a clean
/// two-way split right is easy; the failure this feature has to avoid is
/// labelling a transcript that cannot support labels, because a confidently
/// wrong "You" handed to a summariser produces action items assigned to the
/// wrong person and there is nothing in the output to reveal it.
@Suite("SpeakerAttribution")
struct SpeakerAttributionTests {

    static let createdAt = Date(timeIntervalSince1970: 1_700_000_000)

    func makeSession(profile: Session.CaptureProfile? = nil,
                     tracks: [AudioSource] = [.mixed],
                     transcript: [TranscriptSegment] = []) -> Session {
        Session(id: UUID(uuidString: "6B29FC40-CA47-1067-B31D-00DD010662DA")!,
                title: "Weekly Sync",
                createdAt: Self.createdAt,
                duration: 125,
                tracks: tracks.map {
                    Session.Track(source: $0,
                                  fileName: "\($0.rawValue).m4a",
                                  duration: 125,
                                  sampleRate: 48_000,
                                  channelCount: 1,
                                  byteCount: 1_024,
                                  segmentCount: 1)
                },
                transcript: transcript,
                captureProfile: profile)
    }

    func segment(_ text: String,
                 _ source: AudioSource,
                 at start: TimeInterval = 0) -> TranscriptSegment {
        TranscriptSegment(text: text,
                          startMediaTime: start,
                          endMediaTime: start + 2,
                          localeIdentifier: "en_US",
                          source: source)
    }

    // MARK: Availability

    @Test("Microphone and system audio in one transcript is a two-way split")
    func bothSourcesSplit() {
        let segments = [segment("I will send it", .microphone),
                        segment("By Friday please", .systemAudio, at: 3)]
        let session = makeSession(profile: .microphoneAndSystemAudio,
                                  tracks: [.microphone, .systemAudio, .mixed],
                                  transcript: segments)
        let attribution = SpeakerAttribution(session: session, segments: segments)

        #expect(attribution.availability == .split)
        #expect(attribution.isSplit)
        #expect(attribution.youCount == 1)
        #expect(attribution.othersCount == 1)
        #expect(attribution.speaker(for: segments[0]) == .you)
        #expect(attribution.speaker(for: segments[1]) == .others)
    }

    /// The default `transcriptionSource` is `.mixed`, so this is the common
    /// case and the one the interface must not paper over.
    @Test("A mixed transcript cannot be attributed and says so")
    func mixedIsUnattributable() {
        let segments = [segment("I will send it", .mixed),
                        segment("By Friday please", .mixed, at: 3)]
        let session = makeSession(profile: .microphoneAndSystemAudio,
                                  tracks: [.microphone, .systemAudio, .mixed],
                                  transcript: segments)
        let attribution = SpeakerAttribution(session: session, segments: segments)

        #expect(attribution.availability == .mixedOnly)
        #expect(!attribution.isSplit)
        #expect(attribution.unattributedCount == 2)
        for segment in segments {
            #expect(attribution.speaker(for: segment) == .unattributed)
        }
        // Both tracks are on disk, so the split is recoverable by transcribing
        // them separately — which is the offer the interface makes.
        #expect(attribution.canBeRecoveredByRetranscribing)
        #expect(attribution.promptBriefing?.contains("cannot") == true)
    }

    /// A phone records the microphone and nothing else, and a microphone in a
    /// room hears the room. Tagging every line `.microphone` there would
    /// otherwise read as a clean "everything is You".
    @Test("A microphone-only capture is the whole room, not the user")
    func microphoneOnlyCaptureIsNotYou() {
        let segments = [segment("I will send it", .microphone),
                        segment("By Friday please", .microphone, at: 3)]
        let session = makeSession(profile: .microphoneOnly,
                                  tracks: [.microphone],
                                  transcript: segments)
        let attribution = SpeakerAttribution(session: session, segments: segments)

        #expect(attribution.availability == .microphoneOnlyCapture)
        #expect(attribution.youCount == 0)
        #expect(attribution.unattributedCount == 2)
        #expect(attribution.speaker(for: segments[0]) == .unattributed)
        // Nothing to recover: there is no second track.
        #expect(!attribution.canBeRecoveredByRetranscribing)
    }

    @Test("Turning system audio off by choice has the same consequence")
    func microphoneOnlyByChoiceIsAlsoUnattributable() {
        let segments = [segment("I will send it", .microphone)]
        let session = makeSession(profile: .microphoneOnlyByChoice,
                                  tracks: [.microphone],
                                  transcript: segments)
        #expect(SpeakerAttribution(session: session, segments: segments).availability
                == .microphoneOnlyCapture)
    }

    /// How this user's existing library actually looks: a verification script
    /// left `transcriptionSource` on `systemAudio`, so 541 of 548 transcribed
    /// segments across the real recordings are the far side and not one word
    /// the user said was transcribed. Saying "Others" on every line is correct;
    /// saying nothing about the missing half would not be.
    @Test("A system-audio-only transcript is labelled, and named as one-sided")
    func systemAudioOnlyIsOneSided() {
        let segments = [segment("By Friday please", .systemAudio)]
        let session = makeSession(profile: .microphoneAndSystemAudio,
                                  tracks: [.microphone, .systemAudio, .mixed],
                                  transcript: segments)
        let attribution = SpeakerAttribution(session: session, segments: segments)

        #expect(attribution.availability == .oneSideOnly(.others))
        #expect(attribution.othersCount == 1)
        #expect(attribution.speaker(for: segments[0]) == .others)
        #expect(attribution.explanation.contains("nothing you"))
        #expect(attribution.promptBriefing?.contains("missing entirely") == true)
        #expect(attribution.canBeRecoveredByRetranscribing)
    }

    @Test("An empty transcript claims nothing")
    func emptyTranscript() {
        let session = makeSession()
        let attribution = SpeakerAttribution(session: session, segments: [])
        #expect(attribution.availability == .noTranscript)
        #expect(attribution.promptBriefing == nil)
    }

    @Test("Blank segments are not counted as anybody speaking")
    func blankSegmentsIgnored() {
        let segments = [segment("   ", .microphone), segment("real words", .systemAudio, at: 3)]
        let session = makeSession(tracks: [.microphone, .systemAudio], transcript: segments)
        let attribution = SpeakerAttribution(session: session, segments: segments)
        #expect(attribution.availability == .oneSideOnly(.others))
        #expect(attribution.othersCount == 1)
        #expect(attribution.youCount == 0)
    }

    /// Legacy sessions decode with `captureProfile == nil`, and there are 44 of
    /// them in the real library. The sources on the segments are the evidence.
    @Test("A session recorded before capture profiles existed is read from its segments")
    func legacySessionInfersFromSegments() {
        let segments = [segment("I will send it", .microphone),
                        segment("By Friday please", .systemAudio, at: 3)]
        let session = makeSession(profile: nil, tracks: [], transcript: segments)
        #expect(SpeakerAttribution(session: session, segments: segments).availability == .split)
    }

    // MARK: Crosstalk

    /// Invented, and built like the first transcript that went wrong this way: two passes
    /// over a meeting where the microphone heard the far end through the Mac's speakers, so
    /// that the same utterance came back on both tracks, cut and heard a little differently,
    /// and was labelled once as each speaker.
    ///
    /// This is the case that has to be caught. A transcript where every
    /// commitment appears under both labels does not make a summariser
    /// slightly noisier; it makes it confidently wrong about who owns what,
    /// which is the failure speaker labels exist to prevent.
    static let bledStandUp: [(String, AudioSource, TimeInterval)] = [
        ("Or that is", .systemAudio, 40), ("fine.", .systemAudio, 41),
        ("The slides are in", .systemAudio, 42),
        ("the second folder.", .systemAudio, 43),
        ("Um, 6 weeks,", .systemAudio, 45),
        ("Uh, 6 weeks,", .microphone, 45),
        ("uh, timelines,", .microphone, 47),
        ("after timelines, budget,", .systemAudio, 47),
        ("budget, with review,", .microphone, 48),
        ("we review, uh,", .systemAudio, 48),
        ("uh, other teams.", .microphone, 49),
        ("Yes,", .microphone, 51), ("Yes, at", .systemAudio, 52),
        ("at least the draft,", .microphone, 53),
        ("least the draft, Sana.", .systemAudio, 54),
        ("obviously, next", .microphone, 59),
        ("by text, is", .systemAudio, 65),
        ("weak why I want that to", .microphone, 67),
        ("week why I want that", .systemAudio, 66),
        ("to happen.", .systemAudio, 67),
        ("happen.", .microphone, 68),
        ("So we are,", .systemAudio, 68),
        ("So, we are,", .microphone, 69),
    ]

    @Test("Speaker bleed is detected, not labelled confidently")
    func crosstalkIsCaught() {
        let segments = Self.bledStandUp.map { segment($0.0, $0.1, at: $0.2) }
        let session = makeSession(profile: .microphoneAndSystemAudio,
                                  tracks: [.microphone, .systemAudio, .mixed],
                                  transcript: segments)
        let attribution = SpeakerAttribution(session: session, segments: segments)

        // The split is real — both tracks have words on them — but untrustworthy.
        #expect(attribution.availability == .split)
        #expect(attribution.crosstalk.isSuspected)
        let score = try? #require(attribution.crosstalk.score)
        #expect((score ?? 0) >= SpeakerAttribution.crosstalkThreshold)

        #expect(attribution.headline == "Speakers bled into the mic")
        #expect(attribution.explanation.contains("headphones"))
        #expect(attribution.promptBriefing?.contains("do not rely on them") == true)
        #expect(attribution.promptBriefing?.contains("appear twice") == true)
    }

    /// The opposite case, and the one that must not be condemned: two people
    /// having a conversation about one subject reuse each other's words, and a
    /// detector that called that duplication would fire on every real meeting.
    @Test("A genuine two-sided conversation is not mistaken for bleed")
    func cleanConversationIsNotFlagged() {
        // Turns land inside the same windows as the other side's, so this
        // genuinely exercises the threshold rather than falling through the
        // "not enough evidence" door.
        let exchange: [(String, AudioSource, TimeInterval)] = [
            ("I pushed the migration branch last night", .microphone, 2),
            ("Did staging pick it up automatically", .systemAudio, 6),
            ("No I had to trigger the deploy by hand", .microphone, 12),
            ("Can you document that somewhere", .systemAudio, 16),
            ("I will add a runbook entry tomorrow", .microphone, 22),
            ("Great and please loop in the platform folks", .systemAudio, 26),
            ("Will do after the customer call", .microphone, 32),
            ("Perfect that unblocks the release", .systemAudio, 36),
            ("Anything else before we wrap", .microphone, 42),
            ("Just the billing question from Priya", .systemAudio, 46),
        ]
        let segments = exchange.map { segment($0.0, $0.1, at: $0.2) }
        let session = makeSession(profile: .microphoneAndSystemAudio,
                                  tracks: [.microphone, .systemAudio],
                                  transcript: segments)
        let attribution = SpeakerAttribution(session: session, segments: segments)

        #expect(attribution.availability == .split)
        #expect(!attribution.crosstalk.isSuspected)
        // Measured 0.000 here against 0.639 on the bled stand-up, so the
        // threshold at 0.35 is not sitting on top of either case.
        #expect((attribution.crosstalk.score ?? 1) < 0.2)
        #expect(attribution.headline.hasPrefix("You "))
        #expect(attribution.promptBriefing?.contains("not from voice analysis") == true)
    }

    /// Too little material on one side is not evidence of separation. Claiming
    /// a clean split from three words would be inventing reassurance.
    @Test("A one-sided call yields no crosstalk verdict at all")
    func tooLittleEvidenceIsNotAVerdict() {
        let segments = [segment("morning everyone", .microphone, at: 1),
                        segment("hello there", .systemAudio, at: 4)]
        #expect(SpeakerAttribution.crosstalkOverlap(segments) == nil)
    }

    @Test("Fillers do not put a floor under the score")
    func fillersAreNotEvidence() {
        // Every segment from this pipeline is full of "uh" and "so". If those
        // counted, every transcript would look duplicated.
        let words = SpeakerAttribution.contentWords("Uh, so we are, um, okay.")
        #expect(words.isEmpty)
        #expect(SpeakerAttribution.contentWords("draft Sana") == ["draft", "sana"])
    }

    // MARK: Prompt

    @Test("The split briefing tells the model the labels are physical, not guessed")
    func promptBriefingExplainsProvenance() throws {
        let segments = [segment("I will send it", .microphone),
                        segment("By Friday please", .systemAudio, at: 3)]
        let session = makeSession(profile: .microphoneAndSystemAudio,
                                  tracks: [.microphone, .systemAudio],
                                  transcript: segments)
        let briefing = try #require(SpeakerAttribution(session: session,
                                                       segments: segments).promptBriefing)

        #expect(briefing.contains("not from voice analysis"))
        // The limit is stated in the same breath as the capability, so the
        // model cannot take the split as licence to name individuals.
        #expect(briefing.contains("cannot be told apart"))
        #expect(briefing.contains("must not guess"))
    }

    @Test("The briefing reaches the prompt context, and only when there is one")
    func promptContextCarriesSpeakers() {
        let split = [segment("I will send it", .microphone),
                     segment("By Friday please", .systemAudio, at: 3)]
        let splitSession = makeSession(profile: .microphoneAndSystemAudio,
                                       tracks: [.microphone, .systemAudio],
                                       transcript: split)
        let splitText = PromptContext(session: splitSession, segments: split).text
        #expect(splitText.contains("Other participants"))
        #expect(splitText.contains("who said it"))

        let mixed = [segment("I will send it", .mixed)]
        let mixedSession = makeSession(transcript: mixed)
        let mixedText = PromptContext(session: mixedSession, segments: mixed).text
        // Still says something — silence here is what lets a model assign
        // owners it cannot possibly know.
        #expect(mixedText.contains("not labelled by speaker"))
        #expect(!mixedText.contains("who said it"))
    }

    // MARK: Export

    @Test("The transcript handed over carries the labels on every line")
    func markdownCarriesSpeakerLabels() throws {
        let segments = [segment("I will send it", .microphone),
                        segment("By Friday please", .systemAudio, at: 3)]
        let session = makeSession(profile: .microphoneAndSystemAudio,
                                  tracks: [.microphone, .systemAudio],
                                  transcript: segments)
        let data = try TranscriptExporter().render(segments, session: session, format: .markdown)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(text.contains("*(EN · You)* I will send it"))
        #expect(text.contains("*(EN · Other participants)* By Friday please"))
        // And the capture-path wording it replaces is gone, so there is one
        // vocabulary in the file rather than two.
        #expect(!text.contains("· Microphone"))
        #expect(!text.contains("· System Audio"))
    }

    @Test("An unattributable transcript falls back to naming the capture path")
    func markdownFallsBackWhenNothingCanBeSaid() throws {
        let segments = [segment("I will send it", .mixed)]
        let session = makeSession(transcript: segments)
        let data = try TranscriptExporter().render(segments, session: session, format: .markdown)
        let text = try #require(String(data: data, encoding: .utf8))

        // "Unattributed" on every line would be a column of noise; the briefing
        // carries the caveat instead.
        #expect(text.contains("*(EN · Both sides)*"))
        #expect(!text.contains("Unattributed"))
    }
}
