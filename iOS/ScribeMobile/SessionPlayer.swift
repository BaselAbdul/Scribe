import AVFoundation
import Observation
import ScribeInsight

/// Plays a recording, or the few seconds of one that prove something.
///
/// Leaves the audio session alone. The engine sets it up once so that playing needs no
/// change, and a change would take the microphone away from a recording or from
/// Standby.
@MainActor
@Observable
final class SessionPlayer {
    private(set) var playingID: UUID?
    private(set) var position: TimeInterval = 0
    private(set) var isPaused = false
    private(set) var range: ClosedRange<TimeInterval>?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    var duration: TimeInterval { player?.duration ?? 0 }

    func isPlaying(_ evidence: Evidence, in id: UUID) -> Bool { playingID == id && range.map { $0.upperBound < duration - 0.5 && $0.contains(evidence.start) } == true }

    func toggle(url: URL, id: UUID) { if playingID == id { togglePause() } else { play(url: url, id: id, from: 0) } }

    func play(url: URL, id: UUID, from time: TimeInterval) { play(url: url, id: id, range: max(0, time)...max(time, .greatestFiniteMagnitude)) }

    func play(url: URL, id: UUID, range wanted: ClosedRange<TimeInterval>) {
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        self.player = player
        let start = min(max(0, wanted.lowerBound), max(player.duration - 0.1, 0)), end = min(wanted.upperBound, player.duration)
        range = start...max(start, end)
        player.currentTime = start
        player.play()
        position = start
        playingID = id
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, let player = self.player else { return }
                self.position = player.currentTime
                if player.currentTime >= end || !player.isPlaying && !self.isPaused { self.stop(); return }
            }
        }
    }

    func togglePause() {
        guard let player else { return }
        isPaused.toggle()
        if isPaused { player.pause() } else { player.play() }
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        player.currentTime = min(max(0, time), max(player.duration - 0.1, 0))
        position = player.currentTime
        range = min(range?.lowerBound ?? 0, position)...player.duration
    }

    func stop() {
        ticker?.cancel()
        guard player != nil else { return }
        player?.stop()
        player = nil
        playingID = nil
        range = nil
        isPaused = false
    }
}
