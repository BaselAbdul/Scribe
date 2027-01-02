import Foundation
import ScribeCore

/// Turns words and sounds into places in one space, where what means the same is near.
public protocol MeaningModel: Sendable {
    func words(_ texts: [String]) async throws -> [[Float]]
    /// - Parameter clips: WAVE files.
    func sounds(_ clips: [Data]) async throws -> [[Float]]
}

/// A few seconds of a meeting.
public struct MeaningPiece: Sendable, Equatable {
    public var start, end: TimeInterval
    public var text: String

    static let longest: TimeInterval = 12, pause: TimeInterval = 2

    /// Lines beside each other, whoever said them: a question and its answer mean something
    /// only together.
    public static func cut(_ lines: [TranscriptSegment]) -> [MeaningPiece] {
        lines.reduce(into: []) { all, line in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            if let last = all.last, line.startMediaTime - last.end < pause, line.endMediaTime - last.start <= longest {
                all[all.count - 1].text += " " + text
                all[all.count - 1].end = max(last.end, line.endMediaTime)
            } else { all.append(MeaningPiece(start: line.startMediaTime, end: line.endMediaTime, text: text)) }
        }
    }
}

/// What one meeting means, piece by piece. Kept beside its recording, and deleted with it.
public struct MeetingMeaning: Sendable, Equatable {
    public struct Piece: Sendable, Equatable {
        public var start, end: TimeInterval
        public var words: [Float]
        /// `nil` when the sound was not there to be listened to.
        public var sound: [Float]?
        public init(start: TimeInterval, end: TimeInterval, words: [Float], sound: [Float]?) { self.start = start; self.end = end; self.words = words; self.sound = sound }
    }

    public static let fileName = "meaning.bin", size = 256
    /// Of the transcript it was made from.
    public var fingerprint: String
    public var pieces: [Piece]
    public init(fingerprint: String, pieces: [Piece]) { self.fingerprint = fingerprint; self.pieces = pieces }

    /// The model puts what matters most first, so the rest can go.
    static func short(_ vector: [Float]) -> [Float] {
        let first = Array(vector.prefix(size)), length = first.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? first.map { $0 / length } : first
    }

    /// For comparing outside this module.
    public static func near(_ vector: [Float]) -> [Float] { short(vector) }

    private static let mark = "SCRIBE-MEANING-1\n"

    public func encoded() -> Data {
        var data = Data((Self.mark + fingerprint + "\n").utf8)
        func add<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        add(Int32(pieces.count).littleEndian)
        for piece in pieces {
            add(Float32(piece.start)); add(Float32(piece.end)); add(Int16(piece.words.count).littleEndian); add(Int16(piece.sound?.count ?? 0).littleEndian)
            // From -1 to 1 in two bytes.
            for value in piece.words + (piece.sound ?? []) { add(Int16((max(-1, min(1, value)) * 32_767).rounded()).littleEndian) }
        }
        return data
    }

    public init?(_ data: Data) {
        let data = Data(data)
        guard data.starts(with: Data(Self.mark.utf8)), let end = data[Self.mark.utf8.count...].firstIndex(of: 10) else { return nil }
        fingerprint = String(decoding: data[Self.mark.utf8.count..<end], as: UTF8.self)
        pieces = []
        var at = end + 1
        func take<T>(_ type: T.Type) -> T? {
            let size = MemoryLayout<T>.size
            guard at + size <= data.count else { return nil }
            defer { at += size }
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: type) }
        }
        guard let count = take(Int32.self), (0...200_000).contains(count) else { return nil }
        for _ in 0..<count {
            guard let start = take(Float32.self), let end = take(Float32.self), let words = take(Int16.self), let sound = take(Int16.self), words >= 0, sound >= 0 else { return nil }
            var values: [Float] = []
            for _ in 0..<(Int(words) + Int(sound)) { guard let value = take(Int16.self) else { return nil }; values.append(Float(value) / 32_767) }
            pieces.append(Piece(start: TimeInterval(start), end: TimeInterval(end), words: Array(values.prefix(Int(words))), sound: sound > 0 ? Array(values.suffix(Int(sound))) : nil))
        }
    }
}

/// Finds moments by what they mean.
public actor MeaningIndex {
    public struct Place: Sendable, Equatable {
        public var sessionID: UUID
        public var start, end: TimeInterval
        public var score: Float
        /// The written words say something else. Somebody has to listen.
        public var isBySound: Bool
    }

    private let model: any MeaningModel
    private var meetings: [UUID: MeetingMeaning] = [:]
    public init(model: any MeaningModel) { self.model = model }

    public var count: Int { meetings.count }
    public func put(_ meaning: MeetingMeaning, for id: UUID) { meetings[id] = meaning }
    public func remove(_ id: UUID) { meetings[id] = nil }
    public func has(_ id: UUID, _ fingerprint: String) -> Bool { meetings[id]?.fingerprint == fingerprint }

    /// - Parameter only: the meetings to look in, or `nil` for all.
    public func search(_ question: String, in only: Set<UUID>? = nil, limit: Int) async throws -> [Place] {
        guard !meetings.isEmpty, let asked = try await model.words(["task: search result | query: " + question]).first else { return [] }
        let wanted = MeetingMeaning.short(asked)
        func near(_ vector: [Float]) -> Float { zip(vector, wanted).reduce(0) { $0 + $1.0 * $1.1 } }
        var places: [Place] = []
        for (id, meeting) in meetings where only?.contains(id) ?? true {
            for piece in meeting.pieces {
                let words = near(piece.words), sound = piece.sound.map(near) ?? -1
                places.append(Place(sessionID: id, start: piece.start, end: piece.end, score: max(words, sound), isBySound: sound > words + 0.05))
            }
        }
        // What can be read comes before what has to be listened to, and the same question always
        // gives the same answer.
        return Array(places.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.isBySound != b.isBySound { return b.isBySound }
            return (a.sessionID.uuidString, a.start) < (b.sessionID.uuidString, b.start)
        }.prefix(limit))
    }

    /// Works out one meeting.
    ///
    /// - Parameter clip: a few seconds of its sound as a WAVE file, or `nil` when it is not here.
    public static func understand(_ session: Session, fingerprint: String, with model: any MeaningModel, clip: @Sendable (ClosedRange<TimeInterval>) async -> Data?) async throws -> MeetingMeaning {
        let pieces = MeaningPiece.cut(session.transcript)
        var out: [MeetingMeaning.Piece] = []
        for start in stride(from: 0, to: pieces.count, by: 16) {
            try Task.checkCancellation()
            let some = Array(pieces[start..<min(pieces.count, start + 16)])
            let words = try await model.words(some.map { "title: none | text: \($0.text)" })
            var clips: [(index: Int, data: Data)] = []
            for (index, piece) in some.enumerated() { if let data = await clip(piece.start...max(piece.end, piece.start + 1)) { clips.append((index, data)) } }
            let sounds = clips.isEmpty ? [] : try await model.sounds(clips.map(\.data))
            guard words.count == some.count, sounds.count == clips.count else { throw MindError.badReply }
            let heard = Dictionary(zip(clips.map(\.index), sounds), uniquingKeysWith: { a, _ in a })
            for (index, piece) in some.enumerated() { out.append(.init(start: piece.start, end: piece.end, words: MeetingMeaning.short(words[index]), sound: heard[index].map(MeetingMeaning.short))) }
        }
        return MeetingMeaning(fingerprint: fingerprint, pieces: out)
    }
}
