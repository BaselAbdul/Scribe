import Foundation

/// What the deep transcript helper hands back.
///
/// Written to a file beside the recording rather than into `session.json`, which
/// the helper never touches.
public struct DeepResult: Sendable, Codable, Equatable {
    public static let formatVersion = 1

    public var formatVersion: Int
    public var sessionID: UUID
    public var segments: [TranscriptSegment]
    public var people: [SessionPerson]
    /// The whole recording, start to end, with what happened to each stretch.
    public var spans: [SpeechSpan]
    /// Seconds spent in each stage, for reporting what the pass cost.
    public var stageSeconds: [String: Double]

    /// How each person sounds, only when that was asked for. Never kept beside a
    /// recording.
    public var voices: [String: [Float]]?

    public init(sessionID: UUID,
                segments: [TranscriptSegment],
                people: [SessionPerson],
                spans: [SpeechSpan],
                stageSeconds: [String: Double] = [:],
                voices: [String: [Float]]? = nil) {
        self.voices = voices
        self.formatVersion = Self.formatVersion
        self.sessionID = sessionID
        self.segments = segments
        self.people = people
        self.spans = spans
        self.stageSeconds = stageSeconds
    }

    public enum ReadError: Error, Equatable {
        case unsupportedVersion(Int)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// The version is read on its own first. A newer helper may have changed a
    /// field's meaning, and a decode that happens to succeed would hide that.
    public static func read(from data: Data) throws -> DeepResult {
        struct Header: Decodable { var formatVersion: Int }
        let version = try JSONDecoder().decode(Header.self, from: data).formatVersion
        guard version == formatVersion else { throw ReadError.unsupportedVersion(version) }
        return try JSONDecoder().decode(DeepResult.self, from: data)
    }
}

/// One line of the helper's standard output.
public enum DeepEvent: Sendable, Codable, Equatable {
    case progress(stage: String, fraction: Double)
    case done
    case failed(message: String)

    public func line() throws -> String {
        // JSON escapes newlines inside strings, so one event is always one line.
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    /// `nil` for anything that is not an event. The speech libraries print to
    /// standard output too, and their chatter is not a failure.
    public init?(line: String) {
        guard let event = try? JSONDecoder().decode(DeepEvent.self, from: Data(line.utf8)) else {
            return nil
        }
        self = event
    }
}

/// Whether a deep transcript is good enough to take the live one's place.
///
/// This cannot tell a better transcript from a worse one; the gold set does that.
/// It catches the pass that went wrong: one that stopped early, lost a track, or
/// belongs to another meeting.
public enum DeepAcceptance {

    /// Share of the live transcript's words the new one must have. Below one
    /// because removing echoes legitimately removes words.
    static let wordShare = 0.7
    private static let slack: TimeInterval = 0.5

    public enum Refusal: Error, Sendable, Equatable {
        case empty
        case wrongMeeting
        case incomplete
        case tooFewWords(live: Int, deep: Int)

        /// Written for the person whose transcript did not change.
        public var explanation: String {
            switch self {
            case .empty:
                "No speech was found, so the original transcript was kept."
            case .wrongMeeting:
                "The result belonged to another recording, so the original transcript was kept."
            case .incomplete:
                "Part of the recording was not covered, so the original transcript was kept. "
                    + "You can try again."
            case .tooFewWords(let live, let deep):
                "The new transcript had \(deep) words against \(live) in the original, so the "
                    + "original was kept."
            }
        }
    }

    public static func judge(live: [TranscriptSegment],
                             deep: DeepResult,
                             sessionID: UUID,
                             duration: TimeInterval) -> Result<Void, Refusal> {
        guard deep.sessionID == sessionID else { return .failure(.wrongMeeting) }
        let deepWords = words(in: deep.segments)
        guard deepWords > 0 else { return .failure(.empty) }

        var reached: TimeInterval = 0
        for span in deep.spans {
            guard span.start <= reached + slack else { return .failure(.incomplete) }
            reached = max(reached, span.end)
        }
        guard reached >= duration - slack else { return .failure(.incomplete) }

        let liveWords = words(in: live)
        guard Double(deepWords) >= Double(liveWords) * wordShare else {
            return .failure(.tooFewWords(live: liveWords, deep: deepWords))
        }
        return .success(())
    }

    private static func words(in segments: [TranscriptSegment]) -> Int {
        segments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }
}
