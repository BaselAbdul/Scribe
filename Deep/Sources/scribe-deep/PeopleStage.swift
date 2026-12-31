import FluidAudio
import Foundation
import ScribeCore

/// Tells voices apart on one track.
struct PeopleStage {
    private let models: OfflineDiarizerModels

    init(models folder: URL) async throws {
        // Not `prepareModels`: when anything goes wrong it deletes the folder and
        // downloads the models again, and this program never uses the network.
        models = try await OfflineDiarizerModels.load(from: folder.appendingPathComponent("deep"))
    }

    func voices(in samples: [Float], source: ScribeCore.AudioSource) async throws -> [VoiceTurn] {
        var config = OfflineDiarizerConfig.default
        config.segmentation.stepRatio = 0.1
        config.embedding.minSegmentDurationSeconds = 0
        let separator = OfflineDiarizerManager(config: config)
        separator.initialize(models: models)
        do {
            return try await separator.process(audio: samples).segments.map {
                VoiceTurn(start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds),
                          voiceID: "\(source.rawValue)-\($0.speakerId)", source: source, print: $0.embedding)
            }
        } catch OfflineDiarizationError.noSpeechDetected {
            return []
        }
    }
}
