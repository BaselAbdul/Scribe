import Foundation
import Testing
@testable import ScribeCore

/// Putting a track back on the recording's clock.
@Suite("TrackTimeline")
struct TrackTimelineTests {

    func gap(_ start: Double, _ end: Double?) -> Session.MicrophoneGap {
        Session.MicrophoneGap(startMediaTime: start, endMediaTime: end, reason: "Muted")
    }

    // MARK: Speed

    /// Lengths taken from this user's own library.
    @Test("A call saved at a headset's rate is recognised by its length", arguments: [
        (1333.0, 4000.0), (1690, 5069), (395, 1185), (454, 1345), (218, 655),
    ])
    func headsetRate(track: Double, recording: Double) {
        #expect(TrackTimeline.trueRate(trackSeconds: track, recordingSeconds: recording, labelled: 48_000) == 16_000)
    }

    @Test("A track that matches is left alone")
    func matchingTrack() {
        #expect(TrackTimeline.trueRate(trackSeconds: 1227, recordingSeconds: 1227, labelled: 48_000) == 48_000)
        #expect(TrackTimeline.trueRate(trackSeconds: 1340, recordingSeconds: 1345, labelled: 48_000) == 48_000)
    }

    @Test("Other device rates are recognised too", arguments: [8_000.0, 24_000, 44_100])
    func otherRates(rate: Double) {
        #expect(TrackTimeline.trueRate(trackSeconds: 3600 * rate / 48_000, recordingSeconds: 3600,
                                       labelled: 48_000) == rate)
    }

    /// A headset that switched half way through. Guessing would put words at the
    /// wrong moment, which is worse than saying it cannot be done.
    @Test("A length nothing explains is not guessed at", arguments: [
        (444.0, 960.0), (0, 960), (960, 0), (2000, 960),
    ])
    func unexplained(track: Double, recording: Double) {
        #expect(TrackTimeline.trueRate(trackSeconds: track, recordingSeconds: recording, labelled: 48_000) == nil)
    }

    // MARK: Muted stretches

    @Test("With nothing muted, the file is the recording")
    func noGaps() {
        #expect(TrackTimeline.pieces(from: 10, to: 20, gaps: []) == [.init(media: 10, file: 10, length: 10)])
    }

    @Test("Everything after a mute sits earlier in the file than it was said")
    func afterAMute() {
        #expect(TrackTimeline.pieces(from: 100, to: 110, gaps: [gap(20, 50)])
                == [.init(media: 100, file: 70, length: 10)])
    }

    @Test("A stretch with a mute inside it comes from two places")
    func acrossAMute() {
        #expect(TrackTimeline.pieces(from: 10, to: 60, gaps: [gap(20, 50)])
                == [.init(media: 10, file: 10, length: 10), .init(media: 50, file: 20, length: 10)])
    }

    @Test("While muted there is nothing to read")
    func insideAMute() {
        #expect(TrackTimeline.pieces(from: 25, to: 45, gaps: [gap(20, 50)]).isEmpty)
        #expect(TrackTimeline.pieces(from: 25, to: 45, gaps: [gap(20, nil)]).isEmpty)
    }

    @Test("Overlapping and unordered mutes are counted once")
    func untidyGaps() {
        #expect(TrackTimeline.pieces(from: 100, to: 101, gaps: [gap(60, 70), gap(20, 50), gap(40, 55)])
                == [.init(media: 100, file: 55, length: 1)])
        #expect(TrackTimeline.mutedSeconds([gap(60, 70), gap(20, 50), gap(40, 55)], duration: 200) == 45)
        #expect(TrackTimeline.mutedSeconds([gap(150, nil)], duration: 200) == 50)
    }

    @Test("Rebuilding puts sound back where it was, with silence where it was muted")
    func rebuilding() {
        // Ten samples a second: 0-2 s, then muted until 5 s, then 5-6 s.
        let file = [Float](repeating: 1, count: 20) + [Float](repeating: 2, count: 10)
        let whole = TrackTimeline.rebuilt(file, sampleRate: 10, gaps: [gap(2, 5)], duration: 6)
        #expect(whole.count == 60)
        #expect(whole[19] == 1 && whole[20] == 0 && whole[49] == 0 && whole[50] == 2 && whole[59] == 2)
    }

    @Test("A file a little short of its recording ends in silence, not a crash")
    func shortFile() {
        let whole = TrackTimeline.rebuilt([1, 1, 1], sampleRate: 10, gaps: [], duration: 1)
        #expect(whole.count == 10)
        #expect(whole[2] == 1 && whole[3] == 0)
    }
}
