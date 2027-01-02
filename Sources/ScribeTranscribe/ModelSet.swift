import Foundation
import Observation

/// One file of a model, named exactly.
public struct ModelFile: Sendable, Hashable, DownloadableWeights {
    public let fileName: String
    public let displayName: String
    public let byteCount: Int64
    public let sha256: String
    public let url: URL

    public init(fileName: String, displayName: String, byteCount: Int64, sha256: String, url: URL) {
        self.fileName = fileName
        self.displayName = displayName
        self.byteCount = byteCount
        self.sha256 = sha256
        self.url = url
    }

    init(_ weights: any DownloadableWeights) {
        self.init(fileName: weights.fileName, displayName: weights.displayName, byteCount: weights.byteCount, sha256: weights.sha256, url: weights.url)
    }
}

/// The models one part of Scribe needs, which are of no use without each other.
///
/// Every file is pinned to a commit and a checksum, so that what somebody downloads
/// today is what the accuracy of Scribe was measured with, and nothing that was put in
/// its place later.
public struct ModelSet: Sendable, Equatable {
    public let files: [ModelFile]
    public init(files: [ModelFile]) { self.files = files }

    public var byteCount: Int64 { files.reduce(0) { $0 + $1.byteCount } }
    public var formattedSize: String { ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file).replacingOccurrences(of: " ", with: "\u{00A0}") }

    public func missing(in folder: URL) -> [ModelFile] {
        files.filter { file in
            let size = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file.fileName).path)[.size] as? Int64
            return size != file.byteCount
        }
    }

    public func isInstalled(in folder: URL) -> Bool { missing(in: folder).isEmpty }

    /// Writes down what is said.
    public static let writing = ModelSet(files: [ModelFile(WhisperModel.recommended)])

    /// The ear for sentences in two languages: Tara, converted by `Scripts/convert-tara.py`.
    ///
    /// `nil` on a Mac with too little memory for it beside everything else. There Whisper
    /// goes on doing it alone.
    public static let hearing = hearing(memory: ProcessInfo.processInfo.physicalMemory)
    static func hearing(memory: UInt64) -> ModelSet? {
        let gigabytes = memory / 1_073_741_824, from = "https://github.com/BaselAbdul/Scribe/releases/download/models-1/"
        if gigabytes < 12 { return nil }
        let (name, size, sum): (String, Int64, String) = gigabytes > 16
            ? ("ggml-tara-q8_0.bin", 1_656_538_283, "6a52b543859b309f8d044d0fc4e83a8fc524497445bf44c646f7ac36b0724a3b")
            : ("ggml-tara-q5_0.bin", 1_081_140_203, "09f2e2b5c29993a9d584aff087ef8d3df803382e3b224ccb2159b7df87af12f4")
        return ModelSet(files: [ModelFile(fileName: name, displayName: "the ear for two languages", byteCount: size, sha256: sum, url: URL(string: from + name)!)])
    }

    /// Puts words and sounds that mean the same near each other, for Ask. EmbeddingGemma 2.
    public static let meaning = ModelSet(files: from("ggml-org/embeddinggemma-2-GGUF", "6ea3e3a309d12a4779cfda98b8c19800d2d5da71", to: "meaning", "search by meaning", [
        ("embeddinggemma-2-Q8_0.gguf", 309_855_456, "2188ac1deca4b77dffefd603c2776a9d76d9d74ec01841392982ebb840b09135"),
        ("mmproj-embeddinggemma-2-Q8_0.gguf", 554_821_056, "0531309472a6bc6f4b146c3736eee7795ec9db1903c25490d3c937490cef6dd8"),
    ]))

    /// Where it is fetched from, to be said before anybody presses Download.
    public var host: String { Set(files.compactMap { $0.url.host() }).sorted().joined(separator: " and ") }

    /// Listens a second time, tells people apart and takes the call out of the microphone.
    /// The licences are in THIRD_PARTY_NOTICES.md.
    public static let improving = ModelSet(files: [ModelFile(LanguageIDModel.tiny)]
        + from("harikanth/indic-conformer-600m-multilingual-coreml", "942f7960b481cbfac3de3cee07598bfb7e17fc68", to: "deep/indic", "the second recogniser", [
            ("assets.json", 988, "ba890ad093bdaa06d28963edc282962fc22b201beca73109cd79246c7e19a4be"),
            ("language_columns.json", 32_996, "4216c65ed7ab5acd3fe95b01f899637085e419997b0e75816a6caa58c113d856"),
            ("manifest.json", 1_437, "592054a1264d39d003ae426cbc80988a81c4dd0e7cf65b37cbd5a1963cd6c1e0"),
            ("preprocessor.bin", 83_840, "9938f92795d238809ed0bd65f6d8023930d217700cb15104e7672d80a69f9460"),
            ("preprocessor.json", 234, "a187c4aca94e0316f1d3ab24be30e2e5dcf2826e344cffc74afd9269375faf08"),
            ("vocab.json", 58_892, "01c3c2ffd924bdf4037424a4d235773ee243a96de5d430b5b4c6f62b375fdf8d"),
            ("IndicConformerCTC-pal8.mlmodelc/coremldata.bin", 831, "58a47441b79c0b93901483a666baaca9adc23b93b026955bad5d8309e01ee8f2"),
            ("IndicConformerCTC-pal8.mlmodelc/model.mil", 962_800, "49347e47a4ce8ced26a57f0c2453a802f2873b7b64c6887a92befd8f78fb608c"),
            ("IndicConformerCTC-pal8.mlmodelc/weights/weight.bin", 598_691_266, "a56a8d1c6a652c6ed9e512597a40d750c5ab7ca020c8f5b590e193b812e21403"),
            ("IndicConformerCTC-pal8.mlmodelc/analytics/coremldata.bin", 243, "e75c958bd11fec30f4379a2152fb3dd098d408faff7c7bde7bf0c96248d19a23"),
        ])
        + from("FluidInference/speaker-diarization-coreml", "7eab74f3463c736418d0eb10296261ae581146c9", to: "deep/speaker-diarization", "the model that tells voices apart", [
            ("plda-parameters.json", 89_416, "38ee28d4269c076cef254ee760bbd811f0738a92e0f01f9699ad372828c5de8f"),
            ("Segmentation.mlmodelc/coremldata.bin", 812, "ea51481b8bd3e496ad3cf16f066ddaa37f20e8772eaac76b3393c28de20e06bc"),
            ("Segmentation.mlmodelc/metadata.json", 3_410, "88dbf0b07208fe142e1729c2b4c974ad3599fcb2ae5d5f18fce782b225384124"),
            ("Segmentation.mlmodelc/model.mil", 43_063, "d37e4ce30b406a6b34f765f769b9baed3178cc0c2b2e299c641daa43a052dd3f"),
            ("Segmentation.mlmodelc/weights/weight.bin", 5_959_360, "c3189a64946c75bc24fcb98afe89ad78c52bdbadfdf65e857fb1b81e2cc9fbb2"),
            ("Segmentation.mlmodelc/analytics/coremldata.bin", 243, "64265f8e7ad41a5f68d630c15288c2499cca5892ad49e20096819cdeac004cdb"),
            ("Embedding.mlmodelc/coremldata.bin", 704, "4a705bac27d151d9642f37609296042a15602a42253039e0921dc9e75da7e004"),
            ("Embedding.mlmodelc/metadata.json", 2_818, "1854371eb6b438fb8aeac96afb45c999af7902581c06afdfcd7ff3cb1ce66be5"),
            ("Embedding.mlmodelc/model.mil", 78_432, "22fa958aef72a561c21f874a07cbdcd30fdf40ee961c0bc2fb67c119273b46d3"),
            ("Embedding.mlmodelc/weights/weight.bin", 13_412_288, "99356b2985b8d43880a657024d941d450b38820451ccff903f76ed4e52d1868b"),
            ("Embedding.mlmodelc/analytics/coremldata.bin", 243, "8d6706436639b53830b4dbe8aaf9c9a843f7f582d63e16f3cb8bb7c6ccd58682"),
            ("PldaRho.mlmodelc/coremldata.bin", 763, "4d9741477f721c79b09fcdfe455110c4b7d4272e2de3496bf1729d966d3ee418"),
            ("PldaRho.mlmodelc/metadata.json", 2_749, "b314cf25a93e46b4076883a6f5a2f8848b73c3851bd9d36074d067f35a1c7945"),
            ("PldaRho.mlmodelc/model.mil", 7_613, "83aee2e5310d19b5f202aea97d07a0e12102556d1b32ef3ed08b36f7f9725041"),
            ("PldaRho.mlmodelc/weights/weight.bin", 200_192, "80f7d229202636d372428c90596f11a91545f07da77259f07153aaf225914a36"),
            ("PldaRho.mlmodelc/analytics/coremldata.bin", 243, "8940ea6044dbcbefa22da8cc41e0b485e1fb5ed89aecaf37c6e0c483a97ddcd7"),
            ("FBank.mlmodelc/coremldata.bin", 853, "57ac436bb0671cbb5527a339134d695f752eb77f7a18966b93c6835335595759"),
            ("FBank.mlmodelc/metadata.json", 3_409, "2623785f5d186893b82d01e84aa33a7704ef763c3309e02055f22dc9d871ce9a"),
            ("FBank.mlmodelc/model.mil", 15_667, "27aaeb21569e81bdbe2eef87789f50a37cfea800039bd134448a9417de2f30ed"),
            ("FBank.mlmodelc/weights/weight.bin", 1_776_896, "9e83fdd3ea78064b078069e4d9141603c61c47a27fd19e7e3142ff7476f8db36"),
            ("FBank.mlmodelc/analytics/coremldata.bin", 243, "0e8bd3a8b82ac123580989f490e4d9245127c535857630b543311268accc3f0a"),
        ])
        + from("FluidInference/localvqe-coreml", "4205430781c240397073d6f7bf676fb4c732fc12", to: "deep/localvqe", "the echo remover", [
            ("LICENSE", 10_784, "84afcb26750e77daeecc0150a6bd031d0d561abd75ef7f2a42508dcdade70d54"),
            ("config.json", 64, "bb9f716bbabcca2956caecef50d0990621f1f1cb3680e8fc52336d04af295dc0"),
            ("localvqe-v1.3-4.8M-256ms.mlmodelc/coremldata.bin", 3_531, "9ac719cbfbc018ce1f1168062ee1629b77bd86f4881567bca8668591817f402f"),
            ("localvqe-v1.3-4.8M-256ms.mlmodelc/model.mil", 349_829, "11da4803a13bcc357550904fcbfeb4a169b0c4b38e529787aeed8a9b233c528c"),
            ("localvqe-v1.3-4.8M-256ms.mlmodelc/weights/weight.bin", 19_281_728, "fc5f290cbfb497718d9d9568ee965c352bfe4663bab49b30a10e91f8fcfff826"),
            ("localvqe-v1.3-4.8M-256ms.mlmodelc/analytics/coremldata.bin", 243, "a0e97d957f54c9a144993bfbb9d3d8320def9de35a77844e20fbf0703fa461c6"),
        ]))

    private static func from(_ repository: String, _ commit: String, to folder: String, _ name: String, _ files: [(String, Int64, String)]) -> [ModelFile] {
        files.map { path, size, sum in
            ModelFile(fileName: "\(folder)/\(path)", displayName: name, byteCount: size, sha256: sum,
                      url: URL(string: "https://huggingface.co/\(repository)/resolve/\(commit)/\(path)")!)
        }
    }
}

/// Fetches a set, when somebody has asked for it and never before.
@MainActor
@Observable
public final class ModelFetcher {
    public private(set) var isInstalled: Bool
    /// How much of it is here, while it is being fetched.
    public private(set) var fraction: Double?
    public private(set) var problem: String?
    public let set: ModelSet

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let store: WhisperModelStore
    @ObservationIgnored private var work: Task<Void, Never>?

    /// - Parameter store: who fetches it. One of its own unless somebody else has to hear
    ///   about it, so that its progress is about this set alone.
    public init(_ set: ModelSet, in folder: URL = WhisperModelStore.standardDirectory, store: WhisperModelStore? = nil, configuration: URLSessionConfiguration? = nil) {
        self.set = set
        self.folder = folder
        self.store = store ?? WhisperModelStore(directory: folder, configuration: configuration)
        isInstalled = set.isInstalled(in: folder)
    }

    public func look() { isInstalled = set.isInstalled(in: folder) }

    public func start(then: @escaping @MainActor () -> Void = {}) {
        guard work == nil else { return }
        work = Task { [weak self] in
            await self?.fetch()
            self?.work = nil
            then()
        }
    }

    public func cancel() { Task { work?.cancel(); await store.cancelDownload() } }

    /// What of the set is there, in bytes.
    @ObservationIgnored private var done: Int64 = 0

    func fetch() async {
        problem = nil
        let missing = set.missing(in: folder), total = Double(max(1, set.byteCount))
        done = set.byteCount - missing.reduce(0) { $0 + $1.byteCount }
        fraction = Double(done) / total
        let updates = Task { [weak self, store] in
            for await update in await store.progressUpdates() {
                if case .downloading(_, let written, _, _) = update { if let self { self.fraction = min(1, Double(self.done + written) / total) } }
            }
        }
        defer { updates.cancel(); fraction = nil; look() }
        do {
            for file in missing {
                try Task.checkCancellation()
                try await store.download(file)
                done += file.byteCount
                fraction = Double(done) / total
            }
            if !set.isInstalled(in: folder) { problem = "Another download was already running. Press Download again when it has finished." }
        } catch is CancellationError {
        } catch where (error as? URLError)?.code == .cancelled {
        } catch { problem = "The download stopped: \(error.localizedDescription)" }
    }
}
