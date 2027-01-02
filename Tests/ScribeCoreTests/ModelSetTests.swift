import CryptoKit
import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore
@testable import ScribeTranscribe

/// Somebody who has just installed Scribe has none of its models. What they are told is
/// needed has to be all that is needed, and has to be the very files that were tested.
@Suite("ModelSet")
@MainActor
struct ModelSetTests {

    /// Answers for the model host from memory. No test goes near the network.
    final class Host: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var files: [URL: Data] = [:]
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let data = request.url.flatMap { Self.files[$0] }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: data == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            if let data { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        }
        static var configuration: URLSessionConfiguration {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [Host.self]
            return configuration
        }
    }

    private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("models-\(UUID().uuidString)") }

    private func file(_ name: String, _ text: String, served: String? = nil) -> ModelFile {
        let data = Data(text.utf8), url = URL(string: "https://models.test/\(UUID().uuidString)/\(name)")!
        Host.files[url] = Data((served ?? text).utf8)
        return ModelFile(fileName: name, displayName: name, byteCount: Int64(data.count),
                         sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), url: url)
    }

    @Test("The ear for two languages comes in the size the Mac can carry", arguments: [(8, nil), (16, "q5"), (24, "q8"), (64, "q8")] as [(UInt64, String?)])
    func hearing(gigabytes: UInt64, size: String?) {
        let set = ModelSet.hearing(memory: gigabytes * 1_073_741_824)
        #expect((set == nil) == (size == nil))
        if let size { #expect(set?.files.first?.fileName.contains(size) == true && set?.host == "github.com") }
    }

    @Test("every file of the improving set is named exactly, so nobody can be given another one", arguments: ModelSet.improving.files)
    func exact(file: ModelFile) {
        #expect(file.sha256.count == 64 && file.byteCount > 0)
        #expect(file.url.scheme == "https" && file.url.host == "huggingface.co")
        #expect(!file.fileName.contains(".."))
        // A name like "main" can point at something else tomorrow. The detector is checked by its sum.
        #expect(file.fileName == "ggml-tiny.bin" || file.url.path.range(of: "/resolve/[0-9a-f]{40}/", options: .regularExpression) != nil)
    }

    @Test("the improving set has everything the helper opens")
    func complete() {
        let names = Set(ModelSet.improving.files.map(\.fileName))
        for needed in ["ggml-tiny.bin", "deep/indic/vocab.json", "deep/indic/preprocessor.bin", "deep/indic/IndicConformerCTC-pal8.mlmodelc/weights/weight.bin",
                       "deep/localvqe/config.json", "deep/localvqe/localvqe-v1.3-4.8M-256ms.mlmodelc/model.mil", "deep/speaker-diarization/plda-parameters.json",
                       "deep/speaker-diarization/Segmentation.mlmodelc/model.mil", "deep/speaker-diarization/Embedding.mlmodelc/model.mil",
                       "deep/speaker-diarization/PldaRho.mlmodelc/model.mil", "deep/speaker-diarization/FBank.mlmodelc/model.mil"] {
            #expect(names.contains(needed), "\(needed)")
        }
        #expect(names.count == ModelSet.improving.files.count)
    }

    @Test("Whisper on a Mac is the one that was measured, whether it is suggested, chosen or fetched")
    func whisper() {
        #expect(ModelSet.writing.files.map(\.fileName) == [WhisperModel.recommended.fileName])
        #expect(SettingsDefaults.whisperModelID == WhisperModel.recommended.id)
        #expect(WhisperModel.all.first == .recommended && WhisperModel.recommended.sha256.count == 64)
        #expect(WhisperModel.recommended.quality.hasPrefix("Recommended") && WhisperModel.all.filter { $0.quality.hasPrefix("Recommended") }.count == 1)
    }

    @Test("a set arrives in folders of its own, and is not ready before the last file is")
    func arrives() async throws {
        let place = folder(); defer { try? FileManager.default.removeItem(at: place) }
        let set = ModelSet(files: [file("small.bin", "one"), file("deep/a.mlmodelc/weights/weight.bin", "two and three")])
        let store = WhisperModelStore(directory: place, configuration: Host.configuration)
        #expect(!set.isInstalled(in: place))
        try await store.download(set.files[0])
        #expect(!set.isInstalled(in: place))
        let fetcher = ModelFetcher(set, in: place, configuration: Host.configuration)
        #expect(!fetcher.isInstalled)
        await fetcher.fetch()
        #expect(fetcher.isInstalled && set.isInstalled(in: place) && fetcher.problem == nil && fetcher.fraction == nil)
        #expect(try String(contentsOf: place.appendingPathComponent("deep/a.mlmodelc/weights/weight.bin"), encoding: .utf8) == "two and three")
    }

    @Test("a file that is not the right one is refused, and it says so")
    func wrongFile() async {
        let place = folder(); defer { try? FileManager.default.removeItem(at: place) }
        let fetcher = ModelFetcher(ModelSet(files: [file("a.bin", "good", served: "evil")]), in: place, configuration: Host.configuration)
        await fetcher.fetch()
        #expect(!fetcher.isInstalled && fetcher.problem != nil && fetcher.fraction == nil)
        #expect(!FileManager.default.fileExists(atPath: place.appendingPathComponent("a.bin").path))
    }

    #if os(macOS)
    @Test("improving is not offered before its models are here, and is as soon as they are")
    func offered() async throws {
        let place = folder(); defer { try? FileManager.default.removeItem(at: place) }
        let set = ModelSet(files: [file("a.bin", "good")])
        let runner = DeepTranscriptRunner(store: SessionStore(root: place), helper: URL(fileURLWithPath: "/usr/bin/true"), models: place, needs: set) { _ in }
        #expect(!runner.isAvailable && runner.canBeMadeAvailable)
        runner.enqueue(UUID())
        #expect(runner.pending.isEmpty)
        await ModelFetcher(set, in: place, configuration: Host.configuration).fetch()
        runner.lookForModels()
        #expect(runner.isAvailable && !runner.canBeMadeAvailable)
        let bare = DeepTranscriptRunner(store: SessionStore(root: place), helper: nil, models: place, needs: set) { _ in }
        #expect(!bare.isAvailable && !bare.canBeMadeAvailable)
    }
    #endif
}
