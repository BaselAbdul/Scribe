import Foundation
import ScribeCore

/// Runs the pass over the gold clips, so `Scripts/gold.sh score` can judge it.
///
/// Each clip is read as part of its whole meeting. Telling people apart from 45
/// seconds alone is a harder and different job from the one being measured.
enum GoldRun {
    struct Clip: Decodable { var clip: String; var sessionID: UUID; var start, duration: Double }
    struct Turn: Codable { var start, end: Double; var speaker, text: String }

    static func run(_ gold: URL, library: URL?, models: URL, name: String, only: String?) async throws {
        let wanted = only.map { Set($0.split(separator: ",").map(String.init)) }
        let clips = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: gold.appendingPathComponent("gold.json")))
            .filter { wanted?.contains($0.clip) ?? true }
        // "full" and "fitted" are read from the same preparation, so the only
        // difference between them is the one being compared.
        let names = name.split(separator: ",").map(String.init)
        let engines = try await Engines.load(from: models)
        let store = SessionStore(root: library)
        for clip in clips {
            note("clip \(clip.clip)")
            let session = try store.load(id: clip.sessionID)
            let pass = DeepPass(session: session, folder: store.directory(for: session.id), models: models,
                                engines: engines, focus: clip.start...clip.start + clip.duration, report: { _, _ in })
            let prepared = try await pass.prepare()
            note(prepared.seconds.sorted { $0.value > $1.value }.prefix(2)
                .map { String(format: "%@ %.0fs", $0.key, $0.value) }.joined(separator: ", "))
            for name in names {
            var chosen = engines
            chosen.whisper.fullWindow = name != "fitted"
            let result = try await pass.finish(prepared, with: chosen)
            // Added to rather than replaced, so clips can be done a few at a time.
            let output = gold.appendingPathComponent("heard-\(name).json")
            var heard = (try? JSONDecoder().decode([String: [Turn]].self, from: Data(contentsOf: output))) ?? [:]
            heard[clip.clip] = result.segments.filter {
                (clip.start..<clip.start + clip.duration).contains(($0.startMediaTime + $0.endMediaTime) / 2)
            }.map {
                Turn(start: max(0, $0.startMediaTime - clip.start), end: min(clip.duration, $0.endMediaTime - clip.start),
                     speaker: $0.speakerID ?? "", text: $0.text)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(heard).write(to: output, options: .atomic)
            }
        }
    }
}
