import Foundation
import Testing
@testable import ScribeCore

/// When a recording is improved without being asked.
@Suite("Deep transcript settings")
@MainActor
struct DeepTranscriptSettingsTests {

    func makeDefaults() -> UserDefaults { UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe.deep.\(UUID().uuidString)")! }

    /// Off until it has been measured against transcripts a person corrected.
    @Test("It is on until somebody turns it off")
    func onByDefault() {
        #expect(Settings(defaults: makeDefaults()).deepTranscript == .automatic)
    }

    /// Every settings file had it, and nobody had chosen it.
    @Test("An \"off\" that an older Scribe wrote is not a choice, and one that is made is kept")
    func oldOffIsNoChoice() {
        let defaults = makeDefaults()
        defaults.set("off", forKey: "deepTranscript")
        let settings = Settings(defaults: defaults)
        #expect(settings.deepTranscript == .automatic)
        // Saving something else does not make a choice of it either.
        settings.selectedPane = "ask"
        #expect(Settings(defaults: defaults).deepTranscript == .automatic && defaults.object(forKey: "improveAfterMeeting") == nil)
        settings.deepTranscript = .off
        #expect(Settings(defaults: defaults).deepTranscript == .off)
    }

    @Test("The choice survives a relaunch", arguments: DeepTranscriptMode.allCases)
    func choiceSurvives(mode: DeepTranscriptMode) {
        let defaults = makeDefaults()
        Settings(defaults: defaults).deepTranscript = mode
        #expect(Settings(defaults: defaults).deepTranscript == mode)
    }

    @Test("A value this build does not know is no choice")
    func unknownIsNoChoice() {
        let defaults = makeDefaults()
        defaults.set("hourly", forKey: "improveAfterMeeting")
        #expect(Settings(defaults: defaults).deepTranscript == .automatic)
    }

    @Test("Automatic covers meetings, not everything overheard all day")
    func whatAutomaticCovers() {
        let track = Session.Track(source: .mixed, fileName: "m.m4a", duration: 60, sampleRate: 48_000,
                                  channelCount: 2, byteCount: 1, segmentCount: 1)
        #expect(DeepTranscriptMode.automatic.covers(Session(tracks: [track], origin: .manual)))
        #expect(DeepTranscriptMode.automatic.covers(Session(tracks: [track], origin: .meeting)))
        #expect(DeepTranscriptMode.automatic.covers(Session(tracks: [track])))
        #expect(!DeepTranscriptMode.automatic.covers(Session(tracks: [track], origin: .alwaysListening)))
        #expect(!DeepTranscriptMode.automatic.covers(Session(origin: .manual)))
        #expect(!DeepTranscriptMode.off.covers(Session(tracks: [track], origin: .manual)))
    }
}
