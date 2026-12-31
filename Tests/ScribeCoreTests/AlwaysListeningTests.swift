import Foundation
import Testing
@testable import ScribeCore

/// Where one conversation ends and the next begins.
///
/// This is the decision that governs what reaches the disk, so it is tested
/// directly rather than by talking at a microphone and hoping. Every case below
/// drives the splitter with a stream of RMS frames, which is exactly what the
/// live gate feeds it.
@Suite("Always Listening splitting")
struct SpeechSplitterTests {

    /// Levels and durations are derived from the tuning rather than written as
    /// numbers, because the tuning is expected to be adjusted and these tests
    /// are about the decisions, not the constants. A test that hard-coded
    /// "0.05 is speech" would start failing for a retune that was perfectly
    /// correct, and the failure would say nothing useful.
    private let tuning = AlwaysListeningTuning()

    /// Digital silence, which seeds the floor at zero exactly as a quiet room
    /// very nearly does.
    private var quiet: Double { 0 }

    /// A voice, an order of magnitude above the level anything has to beat to
    /// count as speech at all.
    private var speech: Double { tuning.absoluteSpeechFloor * 10 }

    /// Room tone loud enough that the language router's flat gate would call it
    /// speech, which is the case the adaptive floor exists for.
    private var roomTone: Double { tuning.absoluteSpeechFloor * 2.5 }

    /// Feeds `seconds` of one level, returning whatever it decided.
    @discardableResult
    private func feed(_ splitter: inout SpeechSplitter,
                      energy: Double,
                      seconds: TimeInterval,
                      frame: TimeInterval = 0.1) -> [SpeechSplitter.Event] {
        var events: [SpeechSplitter.Event] = []
        var fed: TimeInterval = 0
        while fed < seconds - 1e-9 {
            if let event = splitter.append(energy: energy, duration: frame) {
                events.append(event)
            }
            fed += frame
        }
        return events
    }

    /// A second of room tone before anybody speaks.
    ///
    /// Not scene-setting: the noise floor is seeded from the first frame the
    /// splitter ever sees, so what it sees first decides what it thinks silence
    /// is. In the running app the gate opens when the mode is armed and then
    /// measures the room, so room tone genuinely is what arrives first, and a
    /// test that opened with speech would be testing a situation that only
    /// arises when the mode is armed mid-sentence — which is its own case,
    /// below.
    private func settle(_ splitter: inout SpeechSplitter) {
        feed(&splitter, energy: quiet, seconds: 1.0)
    }

    @Test("A single loud frame does not open a conversation")
    func anImpulseIsNotAConversation() {
        var splitter = SpeechSplitter()
        settle(&splitter)
        // A door, a cough, a keyboard: loud, and over in one frame. A recording
        // for each of these is what would make the mode intolerable.
        #expect(feed(&splitter, energy: speech, seconds: tuning.frameSeconds).isEmpty)
        #expect(splitter.phase == .quiet)
    }

    @Test("Sustained speech opens a conversation, dated to before it was detected")
    func speechOpensAConversationInThePast() throws {
        var splitter = SpeechSplitter()
        settle(&splitter)
        let events = feed(&splitter, energy: speech, seconds: tuning.onsetSeconds)

        #expect(events.count == 1)
        guard case .conversationBegan(let at) = try #require(events.first) else {
            Issue.record("expected a conversationBegan")
            return
        }

        // Detection lands a whole onset later than the speech did, because the
        // onset guard deliberately waits for enough of it to rule out an
        // impulse. The conversation itself began when the room did, at 1.0 s.
        #expect(abs(at - 1.0) < 1e-6)
        #expect(abs(splitter.elapsed - at - tuning.onsetSeconds) < 1e-6)
        // That gap is the entire reason a pre-roll exists, so the pre-roll has
        // to be longer than it. If this ever inverts, every recording this mode
        // makes starts mid-word.
        #expect(tuning.preRollSeconds > tuning.onsetSeconds)
    }

    @Test("A pause inside a conversation does not end it")
    func anOrdinaryPauseDoesNotSplit() {
        var splitter = SpeechSplitter()
        settle(&splitter)
        feed(&splitter, energy: speech, seconds: 1.0)

        // Somebody thinking, or reading something out. Well short of the gap.
        #expect(feed(&splitter, energy: quiet,
                     seconds: tuning.splitAfterSilenceSeconds - 1).isEmpty)
        #expect(splitter.phase == .speaking)
    }

    @Test("Silence past the configured gap ends the conversation")
    func silenceEndsTheConversation() throws {
        var splitter = SpeechSplitter()
        settle(&splitter)
        feed(&splitter, energy: speech, seconds: 3.0)
        let events = feed(&splitter, energy: quiet,
                          seconds: tuning.splitAfterSilenceSeconds)

        #expect(events.count == 1)
        guard case .conversationEnded(let at, let lastVoiceAt, let voiced) =
                try #require(events.first) else {
            Issue.record("expected a conversationEnded")
            return
        }
        #expect(splitter.phase == .quiet)
        // The last word was at 4 s on this clock: one second of room tone plus
        // three of speech.
        #expect(abs(lastVoiceAt - 4.0) < 1e-6)
        // And the recording ran on past it for the whole gap, which is the
        // trailing silence every session carries and the price of not clipping
        // the final sentence.
        #expect(abs(at - (4.0 + tuning.splitAfterSilenceSeconds)) < 1e-6)
        // Voiced time counts the speech and not the silence that followed it.
        // This is the number the discard rule judges a conversation on, and it
        // has to be carried out in the event: reading it off the splitter
        // afterwards gives zero, because ending a conversation clears it.
        #expect(abs(voiced - 3.0) < 1e-6)
    }

    @Test("Speech after a split opens a second, separate conversation")
    func twoConversationsFromOneStream() {
        var splitter = SpeechSplitter()
        settle(&splitter)
        var events: [SpeechSplitter.Event] = []

        let gap = tuning.splitAfterSilenceSeconds
        events += feed(&splitter, energy: speech, seconds: 2.0)
        events += feed(&splitter, energy: quiet, seconds: gap)
        // Longer still, because two conversations are usually further apart
        // than the gap that separates them.
        events += feed(&splitter, energy: quiet, seconds: 10.0)
        events += feed(&splitter, energy: speech, seconds: 2.0)
        events += feed(&splitter, energy: quiet, seconds: gap)

        // Began, ended, began, ended: two conversations, not one long recording
        // with a hole in the middle and not four fragments.
        #expect(events.count == 4)
        guard events.count == 4 else { return }
        if case .conversationBegan = events[0] {} else { Issue.record("1st should begin") }
        if case .conversationEnded = events[1] {} else { Issue.record("2nd should end") }
        if case .conversationBegan = events[2] {} else { Issue.record("3rd should begin") }
        if case .conversationEnded = events[3] {} else { Issue.record("4th should end") }

        // The second conversation starts after the first one finished, so the
        // two sessions cannot overlap on the timeline.
        guard case .conversationEnded(let firstEnd, _, _) = events[1],
              case .conversationBegan(let secondStart) = events[2] else { return }
        #expect(secondStart > firstEnd)
    }

    /// The case the language router's fixed threshold gets wrong.
    ///
    /// `AcousticLanguageIdentifier`'s silence gate is a flat 0.004, and its own
    /// documentation says it was calibrated on synthesised audio whose silence
    /// is exactly zero, warning that a real room can sit above it. A room like
    /// that would read as continuously voiced: the mode would never split, and
    /// would record room tone all day. The adaptive floor is what prevents
    /// that, so it is pinned here.
    @Test("A room noisier than the fixed threshold is still heard as silence")
    func theNoiseFloorAdaptsToARealRoom() {
        var splitter = SpeechSplitter()

        #expect(feed(&splitter, energy: roomTone, seconds: 30).isEmpty,
                "room tone must not open a conversation")
        #expect(splitter.phase == .quiet)
        // The router's flat gate would have called every one of those frames
        // speech, and recorded the room all day.
        #expect(roomTone > tuning.absoluteSpeechFloor)
        // The adaptive threshold sits above the room instead.
        #expect(splitter.speechThreshold > roomTone)
    }

    @Test("Speech is still heard over a noisy room")
    func speechStillTriggersOverRoomTone() throws {
        var splitter = SpeechSplitter()
        feed(&splitter, energy: roomTone, seconds: 30)
        // Talking over that same room tone, comfortably clear of the raised bar.
        let overTheRoom = roomTone * tuning.speechFloorMultiple * 3
        let events = feed(&splitter, energy: overTheRoom, seconds: tuning.onsetSeconds * 2)
        #expect(events.count == 1)
        if case .conversationBegan = try #require(events.first) {} else {
            Issue.record("expected a conversationBegan")
        }
    }

    /// Arming the mode while somebody is already talking, so the floor is
    /// seeded on speech rather than on the room.
    ///
    /// The invariant that matters is the recovery: however the floor is seeded,
    /// a gate that has misjudged the room must come back as soon as the room
    /// dips, which in real speech is never more than a syllable away. Without
    /// that, arming mid-conversation would leave the mode deaf until it was
    /// toggled off and on again.
    @Test("A floor seeded on speech recovers as soon as the room dips")
    func aFloorSeededOnSpeechRecovers() throws {
        var splitter = SpeechSplitter()
        feed(&splitter, energy: speech, seconds: 2.0)

        // A gap between words, quieter than anything counts as speech.
        _ = splitter.append(energy: tuning.absoluteSpeechFloor / 10,
                            duration: tuning.frameSeconds)
        #expect(splitter.speechThreshold <= speech,
                "the bar should have come back down to where speech clears it")

        splitter.reset()
        let events = feed(&splitter, energy: speech, seconds: tuning.onsetSeconds * 2)
        #expect(events.count == 1)
        if case .conversationBegan = try #require(events.first) {} else {
            Issue.record("expected a conversationBegan")
        }
    }

    /// The splitter is driven by a timer while a conversation runs, and a timer
    /// on a loaded machine slips. Elapsed time has to come from the measured
    /// duration rather than from counting calls, or a busy machine would end
    /// conversations early — precisely when that would be least welcome.
    @Test("Elapsed time follows the measured duration, not the number of frames")
    func aSlippingTimerDoesNotSplitEarly() {
        var splitter = SpeechSplitter()
        settle(&splitter)
        feed(&splitter, energy: speech, seconds: 1.0)

        // The whole gap bar a sliver, delivered as a handful of slow ticks.
        // Counting calls would read this as a couple of seconds and never
        // split; counting duration reads it as very nearly the gap.
        let slowTick = 2.0
        let ticksJustShort = Int((tuning.splitAfterSilenceSeconds / slowTick).rounded(.down))
        var events: [SpeechSplitter.Event] = []
        for _ in 0..<ticksJustShort {
            if let e = splitter.append(energy: quiet, duration: slowTick) { events.append(e) }
        }
        #expect(events.isEmpty)
        #expect(Double(ticksJustShort) * slowTick < tuning.splitAfterSilenceSeconds)

        // One more slow tick takes it past the gap.
        #expect(splitter.append(energy: quiet, duration: slowTick) != nil)
    }

    @Test("A shorter configured gap splits sooner")
    func theSplitGapIsHonoured() {
        var tuning = AlwaysListeningTuning()
        tuning.splitAfterSilenceSeconds = 5
        var splitter = SpeechSplitter(tuning: tuning)

        settle(&splitter)
        feed(&splitter, energy: speech, seconds: 1.0)
        #expect(feed(&splitter, energy: quiet, seconds: 4.0).isEmpty)
        #expect(feed(&splitter, energy: quiet, seconds: 1.0).count == 1)
    }

    // MARK: Two sources

    /// Feeds `seconds` with the microphone quiet and the other source
    /// carrying speech — the shape of a call where the user is listening.
    @discardableResult
    private func feedSystemSpeech(_ splitter: inout SpeechSplitter,
                                  seconds: TimeInterval,
                                  micEnergy: Double? = nil,
                                  frame: TimeInterval = 0.1) -> [SpeechSplitter.Event] {
        var events: [SpeechSplitter.Event] = []
        var fed: TimeInterval = 0
        while fed < seconds - 1e-9 {
            if let event = splitter.append(energy: micEnergy ?? quiet,
                                           duration: frame,
                                           systemSpeech: true) {
                events.append(event)
            }
            fed += frame
        }
        return events
    }

    /// The failure this exists to fix.
    ///
    /// On a call where the user listens more than they talk, the microphone is
    /// quiet for minutes at a stretch while the other participants are
    /// speaking. Judged on the microphone alone the conversation closes after
    /// the split gap and reopens when the user next says something, which
    /// chops one meeting into fragments and loses every part where they were
    /// listening — which for a meeting recorder is most of the point.
    @Test("A conversation stays open while only the other source carries speech")
    func systemAudioSpeechHoldsAConversationOpen() {
        var splitter = SpeechSplitter()
        settle(&splitter)
        feed(&splitter, energy: speech, seconds: 1.0)
        #expect(splitter.phase == .speaking)

        // Four times the gap, with the user saying nothing at all.
        let events = feedSystemSpeech(&splitter,
                                      seconds: tuning.splitAfterSilenceSeconds * 4)
        #expect(events.isEmpty, "the conversation closed while the other end was still talking")
        #expect(splitter.phase == .speaking)
    }

    /// The other half of it: holding open is not the same as never closing.
    @Test("Both sources going quiet still ends the conversation")
    func bothSourcesQuietEndsIt() throws {
        var splitter = SpeechSplitter()
        settle(&splitter)
        feed(&splitter, energy: speech, seconds: 1.0)
        feedSystemSpeech(&splitter, seconds: 30)

        let events = feed(&splitter, energy: quiet,
                          seconds: tuning.splitAfterSilenceSeconds)
        #expect(events.count == 1)
        guard case .conversationEnded(_, _, let voiced) = try #require(events.first) else {
            Issue.record("expected a conversationEnded")
            return
        }
        #expect(splitter.phase == .quiet)
        // A second of the user talking plus thirty of the other end. Counting
        // only the microphone would report 1 s, which is below
        // `minimumSpeechSeconds` — so the whole meeting would be deleted as an
        // empty conversation.
        #expect(abs(voiced - 31.0) < 1e-6)
        #expect(voiced > tuning.minimumSpeechSeconds)
    }

    /// The gap is measured from the last speech in *either* source, not from
    /// the last thing the microphone heard.
    @Test("The closing gap is timed from the last speech in either source")
    func theGapRunsFromWhicheverSpokeLast() {
        var splitter = SpeechSplitter()
        settle(&splitter)
        feed(&splitter, energy: speech, seconds: 1.0)
        feedSystemSpeech(&splitter, seconds: 10)

        // A whole gap bar a sliver after the other end stopped: still open.
        #expect(feed(&splitter, energy: quiet,
                     seconds: tuning.splitAfterSilenceSeconds - 0.5).isEmpty)
        #expect(splitter.phase == .speaking)
        // And the remaining sliver closes it.
        #expect(feed(&splitter, energy: quiet, seconds: 0.5).count == 1)
    }

    /// The refusal that keeps this from becoming a recorder of playlists.
    ///
    /// `systemSpeech` is deliberately not an energy measurement, so audio that
    /// is loud but not speech reaches the splitter as `false` and holds nothing
    /// open. This pins the contract at the splitter; that the detector actually
    /// says `false` for music is the caller's side of it.
    @Test("Audible system audio that is not speech does not hold a conversation open")
    func musicDoesNotHoldAConversationOpen() throws {
        var splitter = SpeechSplitter()
        settle(&splitter)
        feed(&splitter, energy: speech, seconds: 2.0)

        // Loud — far above anything the microphone would need to clear — but
        // not speech, so the flag is false however much energy is present.
        var events: [SpeechSplitter.Event] = []
        var fed: TimeInterval = 0
        while fed < tuning.splitAfterSilenceSeconds - 1e-9 {
            if let event = splitter.append(energy: quiet,
                                           duration: tuning.frameSeconds,
                                           systemSpeech: false) {
                events.append(event)
            }
            fed += tuning.frameSeconds
        }
        #expect(events.count == 1, "music should not have kept the conversation alive")
        if case .conversationEnded = try #require(events.first) {} else {
            Issue.record("expected a conversationEnded")
        }
    }

    /// Nothing but the microphone may start a recording.
    ///
    /// Without this the mode would arm, hear a podcast playing, and record it —
    /// which is both a privacy surprise and the disk-filling failure the
    /// energy gate was written to avoid.
    @Test("The other source alone never opens a conversation")
    func systemAudioAloneNeverOpensAConversation() {
        var splitter = SpeechSplitter()
        settle(&splitter)

        // Ten minutes of somebody talking on the far side, with the user
        // silent throughout.
        #expect(feedSystemSpeech(&splitter, seconds: 600).isEmpty)
        #expect(splitter.phase == .quiet)
        #expect(splitter.voicedSeconds == 0)
    }

    /// A conversation still opens on the microphone's own onset rule while the
    /// other source is talking — the flag must not short-circuit the onset
    /// wait in either direction.
    @Test("The onset still needs sustained microphone speech, even over the other source")
    func onsetIsUnaffectedByTheOtherSource() throws {
        var splitter = SpeechSplitter()
        settle(&splitter)
        feedSystemSpeech(&splitter, seconds: 5)

        // One loud microphone frame: an impulse, not an onset.
        #expect(splitter.append(energy: speech,
                                duration: tuning.frameSeconds,
                                systemSpeech: true) == nil)
        #expect(splitter.phase == .quiet)

        // Sustained microphone speech does open one.
        let events = feedSystemSpeech(&splitter,
                                      seconds: tuning.onsetSeconds,
                                      micEnergy: speech)
        #expect(events.count == 1)
        if case .conversationBegan = try #require(events.first) {} else {
            Issue.record("expected a conversationBegan")
        }
    }

    /// The noise floor has to keep tracking the room while the far end talks.
    ///
    /// This is the longest quiet the microphone ever sees on a call, so it is
    /// the best chance the gate gets to measure the room. Letting the flag
    /// suppress the floor update would leave the bar wherever it was when the
    /// user stopped talking.
    @Test("The room is still measured while the other source is speaking")
    func theFloorStillLearnsWhileTheOtherSourceTalks() {
        var splitter = SpeechSplitter()
        feed(&splitter, energy: roomTone, seconds: 5)
        feed(&splitter, energy: speech, seconds: 1.0)
        let raised = splitter.noiseFloor

        // The user goes quiet; the far end carries on. The room is quieter than
        // the floor currently believes, and that has to be noticed.
        feedSystemSpeech(&splitter, seconds: 5, micEnergy: roomTone / 10)
        #expect(splitter.noiseFloor < raised)
        #expect(splitter.noiseFloor <= roomTone / 10 + 1e-12)
    }

    @Test("Resetting forgets the conversation without reporting it")
    func resetIsSilent() {
        var splitter = SpeechSplitter()
        settle(&splitter)
        feed(&splitter, energy: speech, seconds: 2.0)
        #expect(splitter.phase == .speaking)

        // The caller that stopped the recording itself — a pause, or the disk
        // filling. Re-reporting the conversation here would double-count it.
        splitter.reset()
        #expect(splitter.phase == .quiet)
        #expect(splitter.voicedSeconds == 0)
        #expect(feed(&splitter, energy: quiet,
                     seconds: tuning.splitAfterSilenceSeconds * 2).isEmpty)
    }
}

/// What automatic deletion is allowed to touch.
///
/// The most consequential tests in the suite. This is the only code in the app
/// that deletes a recording without being asked, and the user's library —
/// including recordings that cannot be made again — sits alongside the ones it
/// is meant to remove.
@Suite("Always Listening retention")
struct AlwaysListeningRetentionTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ origin: Session.Origin?, daysOld: Double) -> Session {
        Session(id: UUID(),
                title: "Session \(daysOld) days old",
                createdAt: now.addingTimeInterval(-daysOld * 86_400),
                origin: origin)
    }

    @Test("An always-listening recording past the retention age is expired")
    func oldAutomaticRecordingsExpire() {
        let old = session(.alwaysListening, daysOld: 20)
        #expect(AlwaysListeningRetention.expiredSessionIDs(
            in: [old], now: now, retentionDays: 14) == [old.id])
    }

    @Test("A recent always-listening recording is kept")
    func recentAutomaticRecordingsAreKept() {
        let recent = session(.alwaysListening, daysOld: 3)
        #expect(AlwaysListeningRetention.expiredSessionIDs(
            in: [recent], now: now, retentionDays: 14).isEmpty)
    }

    /// The one that matters most.
    @Test("Retention can never delete a recording the user made")
    func manualRecordingsAreNeverExpired() {
        // Ancient by any measure, and deliberately recorded.
        let manual = session(.manual, daysOld: 3_650)
        for days in [1, 7, 14, 30, 365] {
            #expect(AlwaysListeningRetention.expiredSessionIDs(
                in: [manual], now: now, retentionDays: days).isEmpty,
                "a manual recording was expired at \(days) days")
        }
    }

    /// Every recording made before `origin` existed decodes with it nil, so the
    /// whole pre-existing library rests on nil being excluded. The rule is
    /// written as an exact match on `.alwaysListening` rather than as "not
    /// manual" precisely so that this holds by construction.
    @Test("Retention can never delete a recording that predates the origin tag")
    func untaggedLegacyRecordingsAreNeverExpired() {
        let legacy = session(nil, daysOld: 3_650)
        #expect(AlwaysListeningRetention.expiredSessionIDs(
            in: [legacy], now: now, retentionDays: 14).isEmpty)
    }

    @Test("Only the automatic recordings come back out of a mixed library")
    func onlyAutomaticRecordingsAreSelected() {
        let staleAuto = session(.alwaysListening, daysOld: 40)
        let freshAuto = session(.alwaysListening, daysOld: 1)
        let staleManual = session(.manual, daysOld: 40)
        let staleLegacy = session(nil, daysOld: 40)

        #expect(AlwaysListeningRetention.expiredSessionIDs(
            in: [staleAuto, freshAuto, staleManual, staleLegacy],
            now: now, retentionDays: 14) == [staleAuto.id])
    }

    @Test("A retention of zero days deletes nothing at all")
    func zeroDaysKeepsEverything() {
        let ancient = session(.alwaysListening, daysOld: 10_000)
        #expect(AlwaysListeningRetention.expiredSessionIDs(
            in: [ancient], now: now, retentionDays: 0).isEmpty)
    }

    /// A negative value could only arrive from a corrupted defaults domain or a
    /// bad migration, and the dangerous reading of it — a cutoff in the future —
    /// would expire the entire library at once. It has to mean "keep".
    @Test("A negative retention deletes nothing rather than everything")
    func negativeDaysKeepsEverything() {
        let ancient = session(.alwaysListening, daysOld: 10_000)
        let brandNew = session(.alwaysListening, daysOld: 0)
        #expect(AlwaysListeningRetention.expiredSessionIDs(
            in: [ancient, brandNew], now: now, retentionDays: -14).isEmpty)
    }

    @Test("A recording is not removed on the day it ages out")
    func theBoundaryFavoursKeeping() {
        // Exactly fourteen days old, to the second.
        let onTheLine = session(.alwaysListening, daysOld: 14)
        #expect(AlwaysListeningRetention.expiredSessionIDs(
            in: [onTheLine], now: now, retentionDays: 14).isEmpty)
    }
}

/// The tag the retention rule depends on has to survive a round trip, and its
/// absence has to keep meaning "not automatic".
@Suite("Session origin")
struct SessionOriginTests {

    @Test("The origin survives being saved and reloaded")
    func originRoundTrips() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-origin-\(UUID().uuidString)", isDirectory: true)
        let store = SessionStore(root: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let auto = UUID()
        try store.createDirectory(for: auto)
        try store.save(Session(id: auto, origin: .alwaysListening))
        #expect(try store.load(id: auto).isAlwaysListening)

        let manual = UUID()
        try store.createDirectory(for: manual)
        try store.save(Session(id: manual, origin: .manual))
        #expect(try !store.load(id: manual).isAlwaysListening)
    }

    /// A `session.json` written before the field existed, reproduced by taking
    /// the key back out of a real one rather than by hand-writing the document,
    /// so this keeps testing the actual metadata format as it changes.
    ///
    /// If this ever starts throwing, every recording the user already has
    /// becomes unreadable; if it ever starts defaulting to `.alwaysListening`,
    /// they all become deletable.
    @Test("A session written before the tag existed still decodes, as untagged")
    func legacyMetadataDecodesWithoutAnOrigin() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let current = try encoder.encode(Session(title: "Before the tag existed",
                                                 origin: .alwaysListening))

        var fields = try #require(try JSONSerialization.jsonObject(with: current)
                                    as? [String: Any])
        #expect(fields["origin"] != nil, "the tag should be in a freshly written session")
        fields.removeValue(forKey: "origin")
        let legacy = try JSONSerialization.data(withJSONObject: fields)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let session = try decoder.decode(Session.self, from: legacy)

        #expect(session.origin == nil)
        #expect(!session.isAlwaysListening)
        #expect(AlwaysListeningRetention.expiredSessionIDs(
            in: [session], now: Date(), retentionDays: 1).isEmpty)
    }
}
