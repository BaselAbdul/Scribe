import Foundation
import Testing
@testable import ScribeCore

/// When a recording is improved without being asked.
@Suite("Deep transcript settings")
@MainActor
struct DeepTranscriptSettingsTests {

    func makeDefaults() -> UserDefaults { UserDefaults(suiteName: "scribe.deep.\(UUID().uuidString)")! }

    /// Off until it has been measured against transcripts a person corrected.
    @Test("It is off until somebody turns it on")
    func offByDefault() {
        #expect(Settings(defaults: makeDefaults()).deepTranscript == .off)
    }

    @Test("The choice survives a relaunch", arguments: DeepTranscriptMode.allCases)
    func choiceSurvives(mode: DeepTranscriptMode) {
        let defaults = makeDefaults()
        Settings(defaults: defaults).deepTranscript = mode
        #expect(Settings(defaults: defaults).deepTranscript == mode)
    }

    @Test("A value this build does not know is off")
    func unknownIsOff() {
        let defaults = makeDefaults()
        defaults.set("hourly", forKey: "deepTranscript")
        #expect(Settings(defaults: defaults).deepTranscript == .off)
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
