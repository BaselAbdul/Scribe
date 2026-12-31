import FluidAudio
import Foundation
import ScribeCore

/// Takes the call back out of the microphone.
enum EchoStage {

    struct Outcome { var microphone: [Float]; var note: String; var removed = false }

    static func run(microphone: [Float], call: [Float], models: URL) async throws -> Outcome {
        let found = TrackAlignment.measure(microphone: microphone, call: call, sampleRate: Tracks.rate)
        guard found.leak >= TrackAlignment.audibleLeak else {
            return Outcome(microphone: microphone, note: String(format: "leak %.2f, left alone", found.leak))
        }
        // The model wants to be told what came out of the speakers at the moment
        // the microphone heard it.
        let shift = Int(found.lag * Tracks.rate)
        var reference = [Float](repeating: 0, count: microphone.count)
        let from = max(0, shift), to = min(microphone.count, call.count + shift)
        if from < to { reference.replaceSubrange(from..<to, with: call[(from - shift)..<(to - shift)]) }

        let remover = try LocalVqeManager(modelDirectory: models.appendingPathComponent("deep/localvqe"))
        let cleaned = try await clean(microphone, reference: reference, with: remover)
        let after = TrackAlignment.measure(microphone: cleaned, call: call, sampleRate: Tracks.rate)

        // The point is to lose the call and keep the user. Where the call was
        // silent, everything in the microphone was the user, so that is where to
        // look for damage.
        let near = Tracks.loudness(microphone), far = Tracks.loudness(reference), kept = Tracks.loudness(cleaned)
        var lost: [Float] = []
        for index in 0..<min(near.count, far.count, kept.count) where far[index] < -55 && near[index] > -45 {
            lost.append(near[index] - kept[index])
        }
        let damage = lost.count > 50 ? lost.sorted()[lost.count / 2] : 0
        let note = String(format: "leak %.2f at %.0f ms, now %.2f, own voice down %.1f dB",
                          found.leak, found.lag * 1000, after.leak, damage)
        guard damage < 6 else { return Outcome(microphone: microphone, note: note + ", not used") }
        return Outcome(microphone: cleaned, note: note, removed: true)
    }

    /// Cleans several stretches at once, one per core up to six.
    ///
    /// The model works through audio in order and learns the room as it goes, so
    /// each stretch starts early and the part where it was still learning is
    /// thrown away.
    private static func clean(_ microphone: [Float], reference: [Float],
                              with remover: LocalVqeManager) async throws -> [Float] {
        let stretch = Int(300 * Tracks.rate), learning = Int(10 * Tracks.rate)
        let starts = Array(stride(from: 0, to: microphone.count, by: stretch))
        var whole = [Float](repeating: 0, count: microphone.count)
        try await withThrowingTaskGroup(of: (Int, [Float]).self) { group in
            var next = 0
            func add() {
                guard next < starts.count else { return }
                let start = starts[next], end = min(microphone.count, start + stretch)
                next += 1
                group.addTask {
                    let early = max(0, start - learning)
                    let cleaned = try await remover.process(mic: Array(microphone[early..<end]),
                                                            reference: Array(reference[early..<end]))
                    return (start, Array(cleaned.dropFirst(start - early)))
                }
            }
            for _ in 0..<min(6, max(1, ProcessInfo.processInfo.activeProcessorCount - 2)) { add() }
            while let (start, cleaned) = try await group.next() {
                let count = min(cleaned.count, whole.count - start)
                whole.replaceSubrange(start..<start + count, with: cleaned.prefix(count))
                add()
            }
        }
        return whole
    }
}
