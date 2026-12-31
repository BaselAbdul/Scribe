import Foundation
import os
import ScribeCore
#if os(iOS)
import UIKit
#endif

/// The parts of a weights file that downloading and verifying it need.
///
/// Exists so `WhisperModelStore` can fetch a language-ID model without those
/// models joining `WhisperModel.all`, which is separately the answer to "can
/// this app produce native script at all".
public protocol DownloadableWeights: Sendable {
    var fileName: String { get }
    var displayName: String { get }
    /// Exact expected size. Checked after download, because a truncated GGML
    /// file fails to load with a message that names neither the file nor the
    /// reason.
    var byteCount: Int64 { get }
    /// Empty means "size check only".
    var sha256: String { get }
    var url: URL { get }
}

/// A downloadable GGML weights file.
public struct WhisperModel: Sendable, Identifiable, Hashable, Codable, DownloadableWeights {
    public let id: String
    public let fileName: String
    public let displayName: String
    /// Exact byte count, checked after download. A truncated GGML file makes
    /// `whisper_init_from_file` fail with an unhelpful message, so it is worth
    /// catching here where the cause is obvious.
    public let byteCount: Int64
    public let sha256: String
    public let url: URL
    /// Honest summary of what this model is like on Urdu and Hindi, shown next
    /// to the download button.
    public let quality: String

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    /// What Scribe suggests and starts with.
    ///
    /// On a Mac it is the one every accuracy figure in the README was measured with. A
    /// phone has less room and less memory, and gets the smaller one.
    #if os(macOS)
    public static let recommended = largeV3TurboQ8
    public static let all: [WhisperModel] = [largeV3TurboQ8, largeV3TurboQ5, smallQ5]
    #else
    public static let recommended = largeV3TurboQ5
    public static let all: [WhisperModel] = [largeV3TurboQ5, largeV3TurboQ8, smallQ5]
    #endif
    private static func advice(_ id: String, otherwise: String) -> String {
        id == SettingsDefaults.whisperModelID ? "Recommended. Accurate in English, Urdu and Hindi." : otherwise
    }

    /// Roughly 1.0–1.8 s per utterance with Metal, and the smallest model that gets Urdu
    /// right. `medium` and below degrade badly enough on Urdu to be a false economy.
    public static let largeV3TurboQ5 = WhisperModel(
        id: "large-v3-turbo-q5_0",
        fileName: "ggml-large-v3-turbo-q5_0.bin",
        displayName: "Large v3 Turbo (quantised)",
        byteCount: 574_041_195,
        sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!,
        quality: advice("large-v3-turbo-q5_0", otherwise: "Smaller, and nearly as good. For when space is short."))

    public static let largeV3TurboQ8 = WhisperModel(
        id: "large-v3-turbo-q8_0",
        fileName: "ggml-large-v3-turbo-q8_0.bin",
        displayName: "Large v3 Turbo (light quantisation)",
        byteCount: 874_188_075,
        sha256: "317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1",
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin")!,
        quality: advice("large-v3-turbo-q8_0", otherwise: "A little better, for 300 MB more."))

    public static let smallQ5 = WhisperModel(
        id: "small-q5_1",
        fileName: "ggml-small-q5_1.bin",
        displayName: "Small (quantised)",
        byteCount: 190_085_487,
        sha256: "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb",
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin")!,
        quality: "A third of the size, but noticeably worse on Urdu. A fallback for tight disks, not a recommendation.")

    public static func model(id: String) -> WhisperModel? {
        all.first { $0.id == id }
    }
}

/// Manages weights on disk and downloads them.
///
/// Models live in Application Support, never in the repository: they are large,
/// machine-specific and reproducible from a URL, so committing them would be
/// wrong on every axis. Downloads are resumable, because a 574 MB fetch that
/// restarts from zero on a dropped connection is not a feature anyone wants
/// twice.
public actor WhisperModelStore {

    public static let shared = WhisperModelStore()

    private let log = Logger(subsystem: "com.scribe.app", category: "WhisperModels")
    private let directory: URL
    private var activeDownload: Task<URL, any Error>?

    public enum Progress: Sendable {
        case notStarted
        case downloading(fraction: Double, bytesWritten: Int64, totalBytes: Int64, bytesPerSecond: Double)
        case verifying
        case installed(URL)
        case failed(String)
    }

    private var progressContinuations: [UUID: AsyncStream<Progress>.Continuation] = [:]
    private var lastProgress: Progress = .notStarted

    public static let standardDirectory = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Scribe/Models", isDirectory: true)

    private let configuration: URLSessionConfiguration

    /// - Parameter configuration: how to reach the host. Only tests give one.
    public init(directory: URL? = nil, configuration: URLSessionConfiguration? = nil) {
        self.directory = directory ?? Self.standardDirectory
        self.configuration = configuration ?? Self.downloadConfiguration()
    }

    public var modelsDirectory: URL { directory }

    public nonisolated func fileURL(for model: WhisperModel) -> URL {
        Self.standardDirectory.appendingPathComponent(model.fileName)
    }

    private func destination(for model: any DownloadableWeights) -> URL {
        directory.appendingPathComponent(model.fileName)
    }

    private func partialURL(for model: any DownloadableWeights) -> URL {
        directory.appendingPathComponent(model.fileName + ".partial")
    }

    /// Installed means present *and* the right size. A half-written file that
    /// merely exists is worse than no file, because the failure surfaces later
    /// as an inscrutable load error.
    public func isInstalled(_ model: any DownloadableWeights) -> Bool {
        let url = destination(for: model)
        guard let size = try? FileManager.default
            .attributesOfItem(atPath: url.path)[.size] as? Int64 else { return false }
        return size == model.byteCount
    }

    public func installedModels() -> [WhisperModel] {
        WhisperModel.all.filter { isInstalled($0) }
    }

    /// The model to actually use: the caller's preference if it is installed,
    /// otherwise whatever is.
    public func resolvedModel(preferring id: String?) -> WhisperModel? {
        if let id, let model = WhisperModel.model(id: id), isInstalled(model) { return model }
        return installedModels().first
    }

    public func installedURL(for model: any DownloadableWeights) -> URL? {
        isInstalled(model) ? destination(for: model) : nil
    }

    /// The language-ID model to use: the caller's preference if installed,
    /// otherwise any installed one.
    ///
    /// Returns `nil` rather than falling back to a transcription model.
    /// Language ID with the 574 MB model measures roughly nine times slower
    /// than with `tiny` for the same answer, so silently substituting it would
    /// quietly reintroduce the latency this path exists to remove.
    public func resolvedLanguageIDModel(preferring id: String?) -> LanguageIDModel? {
        if let id, let model = LanguageIDModel.model(id: id), isInstalled(model) { return model }
        return LanguageIDModel.all.first { isInstalled($0) }
    }

    /// Bytes already fetched into the partial file, so the UI can show that a
    /// resumed download is not starting over.
    public func partiallyDownloadedBytes(for model: any DownloadableWeights) -> Int64 {
        (try? FileManager.default
            .attributesOfItem(atPath: partialURL(for: model).path)[.size] as? Int64) ?? 0
    }

    public func progressUpdates() -> AsyncStream<Progress> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Progress>.makeStream()
        continuation.yield(lastProgress)
        progressContinuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    private func removeContinuation(_ id: UUID) {
        progressContinuations[id] = nil
    }

    private func publish(_ progress: Progress) {
        lastProgress = progress
        for continuation in progressContinuations.values { continuation.yield(progress) }
    }

    public func cancelDownload() {
        activeDownload?.cancel()
        activeDownload = nil
        publish(.notStarted)
    }

    public var isDownloading: Bool { activeDownload != nil }

    /// Downloads `model` unless it is already installed, resuming a partial
    /// file if one is present.
    @discardableResult
    public func download(_ model: any DownloadableWeights) async throws -> URL {
        if let installed = installedURL(for: model) {
            publish(.installed(installed))
            return installed
        }
        if let existing = activeDownload { return try await existing.value }

        let task = Task<URL, any Error> { try await performDownload(model) }
        activeDownload = task
        defer { activeDownload = nil }
        do {
            return try await task.value
        } catch {
            if error is CancellationError {
                publish(.notStarted)
            } else {
                publish(.failed(error.localizedDescription))
            }
            throw error
        }
    }

    /// Session configuration for a weights download.
    ///
    /// Was `.ephemeral`, which is wrong on a phone in two ways.
    ///
    /// `allowsExpensiveNetworkAccess` defaults to true, so a tap on Download
    /// while tethered or on cellular would pull 574 MB over the user's data
    /// plan without saying so. That is not a preference to offer, it is a bill
    /// to not send: the file is only useful for offline transcription, which is
    /// not urgent, so it waits for Wi-Fi. `bytes(for:)` surfaces the refusal as
    /// a `URLError` with `networkUnavailableReason == .expensive`, which the
    /// caller turns into a sentence rather than a code.
    ///
    /// `waitsForConnectivity` stays off deliberately. With it on the call would
    /// block indefinitely on cellular with no way to explain itself; failing
    /// promptly and saying "connect to Wi-Fi" is the better behaviour when the
    /// user is looking at a progress bar.
    ///
    /// Not `.background(withIdentifier:)`, and this is worth stating because it
    /// is the obvious answer: a background configuration only supports
    /// delegate-driven download and upload tasks. It cannot serve
    /// `bytes(for:)`, and it owns the destination file itself, so adopting it
    /// would mean discarding the `Range` header, the `.partial` file and the
    /// byte-level resume built on them. Those are what make a dropped 574 MB
    /// download cost seconds instead of starting over, and they are worth more
    /// here than transfer-while-suspended.
    private static func downloadConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsExpensiveNetworkAccess = false
        configuration.timeoutIntervalForRequest = 60
        // The whole transfer, not one response. A large model on a slow
        // connection legitimately takes a long time.
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        return configuration
    }

    private func performDownload(_ model: any DownloadableWeights) async throws -> URL {
        let partial = partialURL(for: model)
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        let final = destination(for: model)
        var existingBytes = partiallyDownloadedBytes(for: model)
        if existingBytes > model.byteCount {
            // A partial file larger than the target cannot be a prefix of it.
            try? FileManager.default.removeItem(at: partial)
            existingBytes = 0
        }

        // Refuse to start a download that cannot finish, rather than filling
        // the volume and taking the rest of the app down with it.
        let needed = model.byteCount - existingBytes
        if let free = try? URL(fileURLWithPath: directory.path)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage,
           Int64(free) < needed + 500_000_000 {
            throw TranscriptionError.assetInstallationFailed(
                "only \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file)) free, "
                + "and \(model.displayName) needs \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) "
                + "plus headroom")
        }

        var request = URLRequest(url: model.url)
        request.timeoutInterval = 60
        if existingBytes > 0 {
            request.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
            log.info("resuming \(model.fileName) at \(existingBytes) bytes")
        }

        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        // Held for the whole transfer on iOS. See `BackgroundActivity` for what
        // this does and does not buy.
        let activity = BackgroundActivity(name: "Downloading \(model.displayName)")
        defer { activity.end() }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch let error as URLError where error.networkUnavailableReason == .expensive {
            let size = ByteCountFormatter.string(fromByteCount: model.byteCount, countStyle: .file)
            throw TranscriptionError.assetInstallationFailed(
                "\(model.displayName) is \(size), so it is only downloaded over Wi-Fi. "
                + "Connect to Wi-Fi and try again.")
        }
        guard let http = response as? HTTPURLResponse else {
            throw TranscriptionError.assetInstallationFailed("no HTTP response from \(model.url.host ?? "the server")")
        }

        var writeOffset = existingBytes
        if http.statusCode == 200 && existingBytes > 0 {
            // The server ignored the Range header, so the body is the whole
            // file and appending would corrupt it.
            log.info("server ignored Range for \(model.fileName); restarting from zero")
            try? FileManager.default.removeItem(at: partial)
            writeOffset = 0
        } else if http.statusCode == 416 {
            // Range not satisfiable: the partial is already the whole file.
            writeOffset = existingBytes
        } else if !(200...299).contains(http.statusCode) {
            throw TranscriptionError.assetInstallationFailed("HTTP \(http.statusCode) from \(model.url.host ?? "server")")
        }

        if !FileManager.default.fileExists(atPath: partial.path) {
            FileManager.default.createFile(atPath: partial.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: partial)
        try handle.seek(toOffset: UInt64(writeOffset))
        defer { try? handle.close() }

        var written = writeOffset
        // 4 MiB before each write keeps the syscall count low without letting
        // a cancellation lose much work.
        var buffer = Data(capacity: 4 << 20)
        let startedAt = Date()
        var lastPublish = Date.distantPast

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 4 << 20 {
                try Task.checkCancellation()
                handle.write(buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if Date().timeIntervalSince(lastPublish) > 0.2 {
                    lastPublish = Date()
                    let elapsed = max(0.001, Date().timeIntervalSince(startedAt))
                    publish(.downloading(fraction: Double(written) / Double(model.byteCount),
                                         bytesWritten: written,
                                         totalBytes: model.byteCount,
                                         bytesPerSecond: Double(written - writeOffset) / elapsed))
                }
            }
        }
        if !buffer.isEmpty {
            handle.write(buffer)
            written += Int64(buffer.count)
        }
        try handle.close()

        publish(.verifying)
        let actual = partiallyDownloadedBytes(for: model)
        guard actual == model.byteCount else {
            throw TranscriptionError.assetInstallationFailed(
                "downloaded \(actual) bytes but expected \(model.byteCount); the partial file is kept so the download can resume")
        }
        if !model.sha256.isEmpty {
            let digest = try Self.sha256(of: partial)
            guard digest == model.sha256 else {
                try? FileManager.default.removeItem(at: partial)
                throw TranscriptionError.assetInstallationFailed(
                    "checksum mismatch for \(model.fileName): got \(digest)")
            }
        }

        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: partial, to: final)
        // Weights are reproducible from a URL, so excluding them from backups
        // saves the user's Time Machine 574 MB per model for no loss.
        var resourceURL = final
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? resourceURL.setResourceValues(values)

        log.info("installed \(model.fileName) at \(final.path)")
        publish(.installed(final))
        return final
    }

    public func delete(_ model: any DownloadableWeights) throws {
        try? FileManager.default.removeItem(at: partialURL(for: model))
        let url = destination(for: model)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        publish(.notStarted)
    }

    /// Streaming SHA-256 so a 574 MB file is not read into memory to check it.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256Hasher()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(chunk)
        }
        return hasher.finalizeHex()
    }
}

/// Minimal SHA-256.
///
/// CryptoKit would be the obvious choice, but pulling it in for one checksum
/// of a file whose integrity is already implied by an exact byte count is more
/// dependency than the job needs, and this keeps the transcription target
/// free of framework links it does not otherwise want.
struct SHA256Hasher {
    private var state: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    private var buffer = [UInt8]()
    private var length: UInt64 = 0

    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
        0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
        0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
        0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
        0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    mutating func update(_ data: Data) {
        length += UInt64(data.count)
        buffer.append(contentsOf: data)
        var offset = 0
        while buffer.count - offset >= 64 {
            compress(Array(buffer[offset..<(offset + 64)]))
            offset += 64
        }
        if offset > 0 { buffer.removeFirst(offset) }
    }

    private mutating func compress(_ block: [UInt8]) {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            w[i] = (UInt32(block[i * 4]) << 24) | (UInt32(block[i * 4 + 1]) << 16)
                 | (UInt32(block[i * 4 + 2]) << 8) | UInt32(block[i * 4 + 3])
        }
        for i in 16..<64 {
            let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]
        for i in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ ch &+ Self.k[i] &+ w[i]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj
            h = g; g = f; f = e; e = d &+ temp1
            d = c; c = b; b = a; a = temp1 &+ temp2
        }
        state[0] = state[0] &+ a; state[1] = state[1] &+ b
        state[2] = state[2] &+ c; state[3] = state[3] &+ d
        state[4] = state[4] &+ e; state[5] = state[5] &+ f
        state[6] = state[6] &+ g; state[7] = state[7] &+ h
    }

    private func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }

    mutating func finalizeHex() -> String {
        let bitLength = length * 8
        buffer.append(0x80)
        while buffer.count % 64 != 56 { buffer.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            buffer.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }
        var offset = 0
        while buffer.count - offset >= 64 {
            compress(Array(buffer[offset..<(offset + 64)]))
            offset += 64
        }
        buffer.removeAll()
        return state.map { String(format: "%08x", $0) }.joined()
    }
}
