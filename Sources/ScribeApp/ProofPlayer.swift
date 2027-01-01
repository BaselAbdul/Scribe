import AVFoundation
import Observation
import ScribeCore
import ScribeInsight

/// Plays the few seconds of a recording that prove something.
@MainActor
@Observable
final class ProofPlayer {

    private(set) var playing: (session: UUID, range: ClosedRange<TimeInterval>)?
    #if DEBUG
    /// Shows the player without a sound, to see whether it fits.
    func pretend(_ session: UUID?) { playing = session.map { ($0, 0...60) } }
    #endif
    /// Where it has got to, in the recording.
    private(set) var position: TimeInterval = 0
    private(set) var isPaused = false
    /// Why the last one could not be played. The words stay on screen either way.
    private(set) var problem: String?

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var observer: Any?

    func isPlaying(_ evidence: Evidence, in session: UUID) -> Bool {
        playing.map { $0.session == session && $0.range.contains(evidence.start) && $0.range.contains(min(evidence.end, $0.range.upperBound)) } == true
    }

    func toggle(_ evidence: Evidence, of session: Session, in store: SessionStore, isRecording: Bool) {
        if isPlaying(evidence, in: session.id) { stop() } else {
            play(ProofRange.around(evidence, duration: session.duration), of: session, in: store, isRecording: isRecording)
        }
    }

    func play(_ range: ClosedRange<TimeInterval>, of session: Session, in store: SessionStore, isRecording: Bool) {
        stop()
        problem = nil
        // Through the speakers it would end up in the meeting being recorded.
        guard !isRecording else { problem = "Stop recording to listen, or the sound would be recorded too."; return }
        guard let url = store.playbackURL(for: session) else { problem = "The audio for this meeting is not on this Mac any more."; return }
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if values?.isUbiquitousItem == true, values?.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            problem = "This audio is in iCloud. It is being downloaded now, so try again in a moment."
            return
        }
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        playing = (session.id, range)
        isPaused = false
        position = range.lowerBound
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let playing = self.playing else { return }
                self.position = time.seconds
                if time.seconds >= playing.range.upperBound { self.stop() }
            }
        }
        player.seek(to: CMTime(seconds: range.lowerBound, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    /// Plays the whole recording from a moment in it.
    func play(from time: TimeInterval, of session: Session, in store: SessionStore, isRecording: Bool) {
        play(max(0, min(time, session.duration - 0.5))...max(session.duration, 0.5), of: session, in: store, isRecording: isRecording)
    }

    func togglePause() {
        guard playing != nil else { return }
        isPaused.toggle()
        if isPaused { player.pause() } else { player.play() }
    }

    func seek(to time: TimeInterval) {
        guard let playing else { return }
        self.playing?.range = min(playing.range.lowerBound, time)...max(playing.range.upperBound, time + 0.1)
        position = time
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        playing = nil
    }

    func dismissProblem() { problem = nil }
}
