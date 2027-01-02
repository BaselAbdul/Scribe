import Foundation
import ScribeCore
import whisper

/// One word, and how sure the model was of it.
public struct HeardWord: Sendable, Equatable {
    public var text: String
    public var probability: Double
    public init(text: String, probability: Double) { self.text = text; self.probability = probability }
}

public struct Heard: Sendable, Equatable {
    public var words: [HeardWord]
    /// It began to say the same thing over and over, and was stopped there.
    public var wasLooping = false
    public init(words: [HeardWord], wasLooping: Bool = false) { self.words = words; self.wasLooping = wasLooping }

    public var text: String { words.map(\.text).joined(separator: " ") }
    /// What the model thinks of itself. It is as high for words it made up in silence, so
    /// nothing is ever believed because of it.
    public var certainty: Double { words.isEmpty ? 0 : words.reduce(0) { $0 + $1.probability } / Double(words.count) }
}

/// Tara: Whisper, trained further on people who speak Hindi and English in one sentence.
///
/// It is told to expect that by a mark that the ready-made loop of whisper.cpp does not
/// know, so the loop is written here. The mark sits in a place of the word list that
/// Whisper itself leaves unused. See `Scripts/convert-tara.py`.
///
/// It has no sense of silence: given a quiet room it writes fluent sentences. Whoever asks
/// it has to know that somebody was speaking.
public actor MixedListener {

    public static let longest: TimeInterval = 30
    private static let most = 440

    private let queue = DispatchQueue(label: "com.scribe.mixed-listener", qos: .userInitiated)
    private var context: WhisperContextBox?
    private var nudged: (words: ExpectedWords, nudge: Nudge)?

    /// The better of the two sizes that is in a folder.
    public static func installed(in folder: URL) -> URL? {
        ["ggml-tara-q8_0.bin", "ggml-tara-q5_0.bin"].map(folder.appendingPathComponent).first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public init(modelURL: URL) async throws {
        guard FileManager.default.fileExists(atPath: modelURL.path) else { throw TranscriptionError.modelMissing(modelURL.lastPathComponent) }
        WhisperEngine.installLogSuppressionOnce()
        let path = modelURL.path
        context = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<WhisperContextBox, any Error>) in
            queue.async {
                guard InferenceActivity.shared.begin() else { continuation.resume(throwing: InferenceActivity.InferenceSealed()); return }
                defer { InferenceActivity.shared.end() }
                var parameters = whisper_context_default_params()
                parameters.use_gpu = true
                parameters.flash_attn = true
                guard let pointer = whisper_init_from_file_with_params(path, parameters) else { continuation.resume(throwing: TranscriptionError.modelMissing(path)); return }
                continuation.resume(returning: WhisperContextBox(pointer: pointer))
            }
        }
    }

    /// - Parameters:
    ///   - samples: at 16 kHz. What is past thirty seconds is not heard.
    ///   - expected: words that are likely to come up.
    public func hear(_ samples: [Float], expecting expected: ExpectedWords? = nil) async throws -> Heard {
        guard let context else { throw TranscriptionError.modelMissing("Tara") }
        if expected != nudged?.words { nudged = expected.map { ($0, Nudge($0, in: context.pointer)) } }
        let nudge = nudged?.nudge
        guard !samples.isEmpty else { return Heard(words: []) }
        let flag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    guard InferenceActivity.shared.begin() else { continuation.resume(throwing: InferenceActivity.InferenceSealed()); return }
                    defer { InferenceActivity.shared.end() }
                    continuation.resume(with: Result { try Self.decode(context.pointer, samples, nudge, flag) })
                }
            }
        } onCancel: { flag.cancel() }
    }

    /// Gives the memory back.
    public func close() async {
        guard let box = context else { return }
        context = nil
        await withCheckedContinuation { continuation in
            queue.async {
                if InferenceActivity.shared.begin() {
                    whisper_free(box.pointer)
                    InferenceActivity.shared.end()
                }
                continuation.resume()
            }
        }
    }

    // MARK: Expected words

    /// Makes some words a little likelier than the model thinks they are.
    ///
    /// Once a word has been begun it is helped on, because that is where an unknown one goes
    /// wrong. The beginning gets so little that the sound still has to speak for it.
    struct Nudge: Sendable {
        static let first: Float = 1, next: Float = 3
        let paths: [[Int32]]
        init(paths: [[Int32]]) { self.paths = paths }

        init(_ words: ExpectedWords, in context: OpaquePointer) {
            paths = words.terms.compactMap { term in
                var tokens = [Int32](repeating: 0, count: 32)
                let count = whisper_tokenize(context, " " + term, &tokens, 32)
                return count > 0 ? Array(tokens.prefix(Int(count))) : nil
            }
        }

        func add(to odds: UnsafeMutablePointer<Float>, after tokens: [Int32]) {
            var given: [Int32: Float] = [:]
            for path in paths {
                given[path[0]] = max(given[path[0]] ?? 0, Self.first)
                for length in 1..<max(1, path.count) where tokens.count >= length && tokens.suffix(length).elementsEqual(path.prefix(length)) { given[path[length]] = Self.next }
            }
            for (token, value) in given { odds[Int(token)] += value }
        }
    }

    // MARK: The loop

    private static func decode(_ context: OpaquePointer, _ samples: [Float], _ nudge: Nudge?, _ flag: CancellationFlag) throws -> Heard {
        // The model was made to look at half a minute, and hears worse when shown less.
        let whole = Int(longest * 16_000), threads: Int32 = 4
        var sound = Array(samples.prefix(whole))
        sound += [Float](repeating: 0, count: whole - sound.count)
        func check(_ status: Int32) throws { if status != 0 { throw TranscriptionError.inferenceFailed(status) } }
        if flag.isCancelled { throw CancellationError() }
        try check(whisper_pcm_to_mel(context, sound, Int32(sound.count), threads))
        try check(whisper_encode(context, 0, threads))
        if flag.isCancelled { throw CancellationError() }

        let size = Int(whisper_n_vocab(context)), end = whisper_token_eot(context)
        let opening = [whisper_token_sot(context), whisper_token_lang(context, whisper_lang_id("hi")), whisper_token_solm(context), whisper_token_transcribe(context), whisper_token_not(context)]
        try check(whisper_decode(context, opening, Int32(opening.count), 0, threads))
        // There is a row for every word given, and only the last one counts.
        guard var odds = whisper_get_logits(context)?.advanced(by: (opening.count - 1) * size) else { throw TranscriptionError.inferenceFailed(-1) }

        var tokens: [Int32] = [], parts: [([UInt8], Double)] = [], looped = false
        while tokens.count < most {
            if flag.isCancelled { throw CancellationError() }
            nudge?.add(to: odds, after: tokens)
            var best = 0
            for index in 0...Int(end) where odds[index] > odds[best] { best = index }
            guard best != Int(end) else { break }
            var sum = 0.0
            for index in 0..<size { sum += exp(Double(odds[index] - odds[best])) }
            tokens.append(Int32(best))
            parts.append((whisper_token_to_str(context, Int32(best)).map { Array(UnsafeBufferPointer(start: $0, count: strlen($0))).map(UInt8.init(bitPattern:)) } ?? [], 1 / sum))
            if let kept = loopStart(tokens) {
                parts = Array(parts.prefix(kept))
                looped = true
                break
            }
            try check(whisper_decode(context, [Int32(best)], 1, Int32(opening.count + tokens.count - 1), threads))
            guard let next = whisper_get_logits(context) else { break }
            odds = next
        }
        return Heard(words: words(from: parts), wasLooping: looped)
    }

    /// Where to cut, when the end of what was written says one thing over and over.
    static func loopStart(_ tokens: [Int32]) -> Int? {
        for period in 1...24 where tokens.count > period {
            var run = 0
            for index in stride(from: tokens.count - 1, through: period, by: -1) {
                guard tokens[index] == tokens[index - period] else { break }
                run += 1
            }
            if run >= max(3 * period, 18) { return tokens.count - run }
        }
        return nil
    }

    /// The model writes in pieces that can end in the middle of a letter. A word begins
    /// where a piece begins with a space.
    static func words(from parts: [([UInt8], Double)]) -> [HeardWord] {
        var all: [(bytes: [UInt8], odds: [Double])] = []
        for (bytes, odds) in parts {
            if all.isEmpty || bytes.first == 0x20 { all.append((bytes, [odds])) } else {
                all[all.count - 1].bytes += bytes
                all[all.count - 1].odds.append(odds)
            }
        }
        return all.compactMap { bytes, odds in
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\u{FFFD}", with: "").replacingOccurrences(of: "|", with: "")
            return text.isEmpty ? nil : HeardWord(text: text, probability: exp(odds.reduce(0) { $0 + log(max($1, 1e-9)) } / Double(odds.count)))
        }
    }
}
