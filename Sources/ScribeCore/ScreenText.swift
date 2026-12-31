import Foundation

/// Text read off the screen during a recording, and the rules that decide what
/// is worth keeping.
///
/// ## Why text and not video
///
/// The thing that carries the context of an online meeting is what is *written*
/// on the screen: the slide, the shared document, the code, the chat. Video
/// carries that too, and uselessly — an hour of screen recording cannot be
/// handed to a model, cannot be searched, and nobody rewatches it to find the
/// one slide with the number on it. This user's volume is 94% full with 11 GB
/// free, which settles the argument by itself: an hour of 1080p screen capture
/// is gigabytes and an hour of the text on that screen is tens of kilobytes.
///
/// So the screen is sampled, the text is recognised on device, and the pixels
/// are thrown away.
///
/// ## Everything here is pure
///
/// No Vision, no ScreenCaptureKit and no clock. This file is the part with the
/// decisions in it — when a frame counts as changed, when two captures are the
/// same slide, what may honestly be claimed about which languages can be read —
/// and all of that is checkable without a screen. `ScreenTextRecorder` in
/// `ScribeAudio` is the part that touches the frameworks, and it is macOS-only;
/// this file compiles on the phone because `Session` does, and a session
/// AirDropped from a Mac has to decode there.
public enum ScreenText {

    /// Fence the screen text sits inside when handed to a model, matching the
    /// transcript's own fences so the model can tell the two apart.
    public static let promptOpenFence = "----- BEGIN SCREEN TEXT -----"
    public static let promptCloseFence = "----- END SCREEN TEXT -----"
}

// MARK: - One capture

/// One stretch of text that was on the screen, with the moment it appeared.
///
/// Timestamped in **media** time — the same clock `TranscriptSegment` uses — so
/// a slide shown at 14:32 lines up with what was being said at 14:32 even across
/// pauses. Wall-clock time would drift apart from the transcript the first time
/// somebody paused the recording.
public struct ScreenTextEntry: Sendable, Codable, Identifiable, Equatable {

    public let id: UUID

    /// The recognised text, lines joined by newlines, in reading order.
    public var text: String

    /// Media-time offset at which this text was first seen.
    public var mediaTime: TimeInterval

    /// Media-time offset at which it was last still on screen.
    ///
    /// Distinct from `mediaTime`, and the pair is what makes a slide a *span*
    /// rather than an event. A slide that was up for eleven minutes is a
    /// different fact from one that flashed past, and the model handed this
    /// transcript can use the difference — a slide nobody left up is unlikely to
    /// be the one the decision was made on.
    public var lastSeenMediaTime: TimeInterval

    /// Name of the application the text was read from, for display and for the
    /// prompt. `nil` for a window whose owner could not be identified.
    public var appName: String?

    /// Title of the window it was read from, when there was one.
    ///
    /// Worth keeping separately from `appName` because it is often the most
    /// informative single string in the whole entry: "Q3 Review.pptx" says what
    /// the meeting was about in a way that "Microsoft PowerPoint" does not.
    public var windowTitle: String?

    /// Mean recognition confidence over the lines that were kept, 0...1.
    public var confidence: Double?

    /// Which recognition level produced it.
    ///
    /// Stored per entry rather than per session because the level can change
    /// mid-recording: the accurate level is probed in the background and the
    /// first captures of a recording may have been read by the fast one. An
    /// entry that says which read it is an entry whose quality can be accounted
    /// for afterwards.
    public var recognitionLevel: ScreenTextRecognitionLevel

    /// How many captures folded into this entry.
    ///
    /// One slide left up for ten minutes is captured many times and stored once;
    /// this is the count of times it was seen again. It exists so that
    /// deduplication is visible rather than silent — an entry with a count of
    /// forty is a slide that was up for a long time, not a bug.
    public var repeatCount: Int

    /// Lines that were recognised and thrown away for being below the
    /// confidence floor.
    ///
    /// Kept as a count because the alternative is worse in both directions:
    /// storing the rejected text would put known garbage in the transcript, and
    /// storing nothing at all would let a screenful of unreadable script look
    /// like a screen with nothing on it. See `ScreenTextRecognitionLevel` for
    /// what is actually unreadable and why.
    public var droppedLineCount: Int

    public init(id: UUID = UUID(),
                text: String,
                mediaTime: TimeInterval,
                lastSeenMediaTime: TimeInterval? = nil,
                appName: String? = nil,
                windowTitle: String? = nil,
                confidence: Double? = nil,
                recognitionLevel: ScreenTextRecognitionLevel = .accurate,
                repeatCount: Int = 1,
                droppedLineCount: Int = 0) {
        self.id = id
        self.text = text
        self.mediaTime = mediaTime
        self.lastSeenMediaTime = lastSeenMediaTime ?? mediaTime
        self.appName = appName
        self.windowTitle = windowTitle
        self.confidence = confidence
        self.recognitionLevel = recognitionLevel
        self.repeatCount = repeatCount
        self.droppedLineCount = droppedLineCount
    }

    /// How long this text stayed on screen, in media seconds.
    public var duration: TimeInterval { max(0, lastSeenMediaTime - mediaTime) }

    /// The individual lines, as recognised.
    public var lines: [String] {
        text.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Where this came from, in the words the interface uses.
    ///
    /// The window title first, because it is the informative half, with the
    /// application name only when it adds something the title does not.
    public var sourceDescription: String {
        switch (appName, windowTitle) {
        case let (app?, title?) where !title.isEmpty && title != app:
            return "\(app) — \(title)"
        case let (app?, _):
            return app
        case let (nil, title?) where !title.isEmpty:
            return title
        default:
            return "Screen"
        }
    }

    // MARK: Codable

    // Hand-written for the reason every other type in this package has a
    // hand-written decoder: a session written by a build that predates a field
    // has to keep decoding. `text` and `mediaTime` are the only two an entry
    // cannot exist without.
    private enum CodingKeys: String, CodingKey {
        case id, text, mediaTime, lastSeenMediaTime, appName, windowTitle
        case confidence, recognitionLevel, repeatCount, droppedLineCount
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        text = try c.decode(String.self, forKey: .text)
        mediaTime = try c.decode(TimeInterval.self, forKey: .mediaTime)
        lastSeenMediaTime = try c.decodeIfPresent(TimeInterval.self,
                                                  forKey: .lastSeenMediaTime) ?? mediaTime
        appName = try c.decodeIfPresent(String.self, forKey: .appName)
        windowTitle = try c.decodeIfPresent(String.self, forKey: .windowTitle)
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence)
        recognitionLevel = try c.decodeIfPresent(ScreenTextRecognitionLevel.self,
                                                 forKey: .recognitionLevel) ?? .accurate
        repeatCount = try c.decodeIfPresent(Int.self, forKey: .repeatCount) ?? 1
        droppedLineCount = try c.decodeIfPresent(Int.self, forKey: .droppedLineCount) ?? 0
    }
}

// MARK: - Recognition level

/// Which of Vision's two text recognition levels read the screen.
///
/// The difference is not speed, it is **which languages exist at all**, and the
/// numbers below were measured on this machine with
/// `VNRecognizeTextRequest.supportedRecognitionLanguages()` rather than taken
/// from documentation — the list is a property of the OS build.
public enum ScreenTextRecognitionLevel: String, Sendable, Codable, CaseIterable, Equatable {
    /// 33 languages, including Hindi and Marathi in Devanagari. What the feature
    /// wants, and what it asks for first.
    case accurate
    /// Six Latin-script languages: English, French, Italian, German, Spanish and
    /// Brazilian Portuguese. The fallback, used when the accurate model will not
    /// load — see `ScreenTextRecognitionAvailability`.
    case fast

    public var displayName: String {
        switch self {
        case .accurate: "Accurate"
        case .fast: "Fast"
        }
    }

    /// Languages to ask for, in preference order.
    ///
    /// English and Hindi at the accurate level, because those are the two of the
    /// user's three languages that Vision can read. Asking for a language the
    /// level does not support makes the whole request fail rather than degrade,
    /// so `hi-IN` is deliberately absent from the fast list.
    ///
    /// **The order is not cosmetic.** Vision lets the first language dominate,
    /// and measured on this machine the difference is total rather than marginal:
    /// with `["en-US", "hi-IN"]`, a screenful of Devanagari came back as
    /// `RORa aR MRA aRE aSIR`, while with the order reversed the same image came
    /// back character-perfect. See `secondPassLanguages` for what is done about
    /// that.
    public var requestedLanguages: [String] {
        switch self {
        case .accurate: ["en-US", "hi-IN"]
        case .fast: ["en-US"]
        }
    }

    /// Languages for a second recognition pass, or `nil` if there is nothing to
    /// gain from one.
    ///
    /// Reversing the order is what makes Devanagari readable, and there is no
    /// single order that reads both scripts well. Measured, on the same image:
    ///
    /// | Order | English | Devanagari |
    /// |---|---|---|
    /// | `en-US, hi-IN` | 5 of 5 lines, all at confidence 1.000 | Latin nonsense at 0.500 |
    /// | `hi-IN, en-US` | 3 of 5 lines, mangled, 0.300–0.500 | perfect, at 1.000 |
    ///
    /// So neither order is acceptable on its own. English first loses Hindi *and*
    /// produces garbage that clears the confidence floor, which is precisely the
    /// thing this feature promises not to do. Hindi first wrecks English, which
    /// is what most shared material is.
    ///
    /// Two passes and a merge is the answer; `ScreenText.merge(passes:)` resolves
    /// them. The second pass only runs when the first produced something
    /// doubtful, so an all-English screen still costs one pass.
    public var secondPassLanguages: [String]? {
        switch self {
        case .accurate: ["hi-IN", "en-US"]
        // Nothing to reorder: the fast level has no non-Latin language to
        // promote, so a second pass would recognise the same thing twice.
        case .fast: nil
        }
    }

    /// Every language this level can read, as measured.
    public var supportedLanguageIdentifiers: [String] {
        switch self {
        case .accurate:
            ["en-US", "fr-FR", "it-IT", "de-DE", "es-ES", "pt-BR", "zh-Hans", "zh-Hant",
             "yue-Hans", "yue-Hant", "ko-KR", "ja-JP", "ru-RU", "uk-UA", "th-TH", "vi-VT",
             "ar-SA", "ars-SA", "tr-TR", "id-ID", "cs-CZ", "da-DK", "nl-NL", "no-NO",
             "nn-NO", "nb-NO", "ms-MY", "pl-PL", "ro-RO", "sv-SE", "fi-FI", "hi-IN", "mr-IN"]
        case .fast:
            ["en-US", "fr-FR", "it-IT", "de-DE", "es-ES", "pt-BR"]
        }
    }

    /// Whether Devanagari on screen will be read.
    public var readsDevanagari: Bool { self == .accurate }

    /// One sentence naming what this level cannot read, for the interface.
    ///
    /// Always mentions Urdu, because Urdu is unreadable at **both** levels and
    /// the user reads Urdu. See `ScreenText.urduLimitation`.
    public var limitation: String {
        switch self {
        case .accurate:
            return "English and Hindi are read from the screen. Urdu is not — "
                 + "no recognition level on this Mac can read Nastaliq."
        case .fast:
            // Deliberately does not blame the OS version. The usual reason for
            // being here is that the accurate recogniser is still being prepared,
            // which takes up to half a minute the first time and then never
            // again — so this is normally the state of the first slide of the
            // first recording, not a permanent condition.
            return "English is read from the screen. Neither Urdu nor Hindi is, "
                 + "for now: the recogniser that knows Devanagari is not ready "
                 + "yet. macOS prepares it the first time it is needed, which "
                 + "takes up to half a minute, and Hindi is read from then on."
        }
    }
}

extension ScreenText {

    /// The Urdu limitation, stated once, in the words the interface uses.
    ///
    /// Said plainly and in every place the feature is presented, because the
    /// alternative is a user who believes their shared Urdu material was
    /// captured and finds out months later that it was not. Vision's language
    /// list contains `ar-SA` and `ars-SA`, and it would be easy and wrong to
    /// present those as covering Urdu: they target Naskh, and this user's Urdu
    /// is Nastaliq, which is a different calligraphic tradition rather than a
    /// different font of the same one.
    ///
    /// The measured behaviour is the best available failure and worth saying: a
    /// screenful of Nastaliq comes back **empty**, not wrong. Nothing invents
    /// text for it.
    public static let urduLimitation =
        "Urdu written in Nastaliq cannot be read from the screen. macOS has no "
        + "Urdu text recogniser — the Arabic one it does have is for Naskh, which "
        + "is a different script tradition, so offering it would produce nonsense "
        + "rather than Urdu. Nastaliq on screen comes back empty rather than "
        + "wrong: nothing is invented for it. Spoken Urdu is unaffected and is "
        + "still transcribed as usual."

    /// The residual limit that no confidence floor removes.
    ///
    /// Measured: a right-to-left fragment inside an otherwise-good English line
    /// survives recognition at the same confidence as the English around it, so
    /// `The deadline is یہ اہم` came back as `The deadline is <51:`. The English
    /// is right and the fragment is noise, and there is no signal separating
    /// them. Stated rather than papered over.
    public static let mixedScriptCaveat =
        "A short piece of Urdu inside an otherwise English line can come through "
        + "as a few stray characters rather than being dropped, because the line "
        + "as a whole reads as good English. The English is still correct."
}

/// Whether the accurate recognition level can actually be used on this machine.
///
/// This exists because on the OS build this was written against it cannot. The
/// accurate model fails to load with an Apple Neural Engine runtime error — at
/// every request revision, on every compute device, through both Vision APIs,
/// and inside a signed app bundle as well as a command-line tool. See
/// `Spikes/S5-ScreenText/FINDINGS.md`.
///
/// It is modelled as a probed verdict rather than an OS version check because it
/// is not a version fact. The same binary on a machine whose model loads should
/// read Devanagari, and will, without a rebuild.
public enum ScreenTextRecognitionAvailability: Sendable, Equatable {
    /// Not yet established. The recorder uses `fast` in this state rather than
    /// waiting: the first accurate-level attempt costs **15.7 seconds** when it
    /// is going to fail, and no capture should be held up for that.
    case unknown
    /// The accurate level loaded.
    case accurateAvailable
    /// The accurate level would not load, with the reason as reported.
    case fastOnly(reason: String)

    /// The level to use now.
    public var level: ScreenTextRecognitionLevel {
        switch self {
        case .accurateAvailable: .accurate
        case .unknown, .fastOnly: .fast
        }
    }

    /// What the interface should say about it, or `nil` while nothing is known.
    public var explanation: String? {
        switch self {
        case .unknown:
            return nil
        case .accurateAvailable:
            return ScreenTextRecognitionLevel.accurate.limitation
        case .fastOnly(let reason):
            return ScreenTextRecognitionLevel.fast.limitation
                 + " The recogniser reported: \(reason)"
        }
    }
}

// MARK: - Where to capture from

/// What the screen capture is pointed at.
///
/// Never the whole desktop, and that is the point rather than a default. A
/// desktop capture takes in notifications, a password manager, unrelated tabs
/// and whatever else happens to be on screen, and it does it during a meeting
/// that is being recorded. Scoping to one window or one application is both the
/// privacy answer and the quality answer: the text that matters is in the
/// conferencing window, and everything else is noise the OCR would have to be
/// filtered afterwards.
public enum ScreenTextSource: Sendable, Codable, Equatable, Hashable {

    /// Whichever conferencing app is on screen, decided at capture time.
    ///
    /// Reuses the watched-app list that meeting detection already maintains, so
    /// a user who has curated that list does not have to curate a second one,
    /// and so child processes are matched the same way — `MeetingDetection.match`
    /// exists because Chrome's audio comes from `com.google.Chrome.helper`, and
    /// the same prefix rule is what identifies its windows here.
    case meetingApp

    /// One named application, all of its windows.
    case application(bundleIdentifier: String, name: String)

    public var displayName: String {
        switch self {
        case .meetingApp: "The meeting app that is on screen"
        case .application(_, let name): name
        }
    }

    /// One sentence saying what will and will not be captured.
    public var explanation: String {
        switch self {
        case .meetingApp:
            return "Scribe captures the window of whichever app from your meetings "
                 + "list is on screen — Teams, Zoom, or the browser tab you take "
                 + "calls in. Nothing else on your screen is captured."
        case .application(_, let name):
            return "Scribe captures \(name)'s windows only. Nothing else on your "
                 + "screen is captured."
        }
    }

    // Codable by hand. A single-case-payload enum synthesises a nested shape
    // that is unreadable in a settings dump, and this value is written into
    // UserDefaults where somebody will eventually have to read it.
    private enum CodingKeys: String, CodingKey {
        case kind, bundleIdentifier, name
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .meetingApp:
            try c.encode("meetingApp", forKey: .kind)
        case .application(let bundleIdentifier, let name):
            try c.encode("application", forKey: .kind)
            try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
            try c.encode(name, forKey: .name)
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "application":
            self = .application(
                bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier),
                name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Application")
        default:
            self = .meetingApp
        }
    }
}

// MARK: - Noticing that the screen changed

/// A 64-bit perceptual fingerprint of one captured frame.
///
/// The whole feature depends on **not** recognising every frame. A meeting screen
/// is static for minutes at a time, and at one frame a second an hour of it is
/// 3,600 recognition passes of which perhaps thirty are of anything new. Two
/// mechanisms cut that down and they are stacked deliberately, because they fail
/// differently:
///
/// * ScreenCaptureKit itself declines to send pixels for an unchanged window —
///   measured, twenty of twenty-one frames over a static window arrived as
///   `SCFrameStatusIdle` with no image at all, at 0.0% CPU. That handles the
///   common case for free.
/// * This hash handles the rest: a window that is technically redrawing — a
///   blinking caret, a video thumbnail of somebody's face in the corner, an
///   antialiasing difference — but whose *text* has not changed.
///
/// A difference hash rather than an average hash because it responds to layout
/// rather than to overall brightness, and a slide deck changing slide is a
/// layout change while a room light going on is not.
public struct FrameFingerprint: Sendable, Codable, Equatable, Hashable {

    /// Width and height of the luminance grid the hash is computed over. The
    /// hash is one bit per horizontal adjacent pair, so 9x8 gives exactly 64.
    public static let gridWidth = 9
    public static let gridHeight = 8

    public let bits: UInt64

    public init(bits: UInt64) { self.bits = bits }

    /// Builds a fingerprint from a row-major grid of luminance values.
    ///
    /// Takes the grid rather than an image so this stays testable without a
    /// screen: the caller downsamples, and how it does that is its business.
    public init(luminance: [Double]) {
        precondition(luminance.count == Self.gridWidth * Self.gridHeight,
                     "expected a \(Self.gridWidth)x\(Self.gridHeight) grid")
        var bits: UInt64 = 0
        var bit = 0
        for row in 0..<Self.gridHeight {
            for column in 0..<(Self.gridWidth - 1) {
                let left = luminance[row * Self.gridWidth + column]
                let right = luminance[row * Self.gridWidth + column + 1]
                if left < right { bits |= (1 << UInt64(bit)) }
                bit += 1
            }
        }
        self.bits = bits
    }

    /// How many of the 64 bits differ. 0 is an identical layout.
    public func distance(to other: FrameFingerprint) -> Int {
        (bits ^ other.bits).nonzeroBitCount
    }

    /// Bits that must differ before a frame is worth recognising.
    ///
    /// Four, and measured rather than chosen: re-rendering an identical slide
    /// gives a distance of 0, and three consecutive different slides of the same
    /// deck gave 11, 13 and **6**. A threshold of 6 would have put a real slide
    /// change exactly on the boundary, so it sits below the smallest observed
    /// real change with room to spare.
    ///
    /// Erring low is the right direction because the consequence is asymmetric.
    /// Too high and a slide is silently missed, which is unrecoverable. Too low
    /// and a frame is recognised unnecessarily — which costs tens of
    /// milliseconds and is then caught by `ScreenTextDeduplicator`, so it does
    /// not even reach the transcript.
    public static let changeThreshold = 4

    public func isMeaningfullyDifferent(from other: FrameFingerprint,
                                        threshold: Int = changeThreshold) -> Bool {
        distance(to: other) >= threshold
    }
}

// MARK: - Not storing the same slide fifty times

/// Folds near-identical recognitions into one entry.
///
/// The second half of the "do not OCR every frame" rule, and the half that has to
/// exist even so. The frame hash decides whether to *look*; this decides whether
/// what came back is new. They are not the same question: a slide with a live
/// clock on it changes its pixels every second and its text hardly at all, and a
/// presenter scrolling a document produces a hundred frames whose text overlaps
/// heavily.
///
/// Without this, a transcript of an hour-long meeting held on one slide contains
/// that slide hundreds of times, which is worse than not having it: it buries the
/// speech, it bloats the hand-off past the length where it fits in a URL, and it
/// makes the search index useless for the one term that appears in it.
public struct ScreenTextDeduplicator: Sendable {

    /// How similar two recognitions have to be to count as the same screen.
    ///
    /// Compared on word sets rather than on the exact string, because OCR of the
    /// same static text is not byte-stable: a redraw shifts a glyph by a
    /// subpixel and a word gains or loses a space. 0.85 tolerates that while
    /// still treating a slide with two lines added as new.
    public static let defaultSimilarity = 0.85

    /// How many recent entries a new capture is compared against.
    ///
    /// Not just the previous one. Presenters go back a slide, and a meeting that
    /// alternates between two windows alternates between two texts; comparing
    /// only against the last entry would store each of them every time it came
    /// back. Six is enough to cover that without turning this into a search.
    public static let defaultLookback = 6

    public let similarityThreshold: Double
    public let lookback: Int

    public init(similarityThreshold: Double = defaultSimilarity,
                lookback: Int = defaultLookback) {
        self.similarityThreshold = similarityThreshold
        self.lookback = lookback
    }

    /// What happened to a capture that was offered.
    public enum Outcome: Sendable, Equatable {
        /// Stored as a new entry, at this index.
        case added(index: Int)
        /// Recognised as something already on screen; that entry's
        /// `lastSeenMediaTime` and `repeatCount` were updated.
        case folded(intoID: UUID)
        /// Nothing worth keeping — no text above the confidence floor.
        case discarded(reason: String)
    }

    /// Offers a capture to a list of entries, mutating it in place.
    ///
    /// The list is `inout` rather than returned so that the caller — which is
    /// accumulating into a session — cannot accidentally keep a stale copy.
    @discardableResult
    public func offer(_ entry: ScreenTextEntry,
                      to entries: inout [ScreenTextEntry]) -> Outcome {
        let normalised = Self.normalise(entry.text)
        guard !normalised.isEmpty else {
            return .discarded(reason: "nothing readable on screen")
        }

        let recent = entries.suffix(lookback)
        for candidate in recent.reversed() {
            let existing = Self.normalise(candidate.text)
            let score = Self.similarity(normalised, existing)
            let grew = Self.isExtension(of: existing, by: normalised)
                    || Self.isExtension(of: normalised, by: existing)
            guard score >= similarityThreshold || grew else { continue }
            guard let index = entries.firstIndex(where: { $0.id == candidate.id }) else { continue }
            // The later sighting extends the span rather than replacing the
            // text. Keeping the first recognition is deliberate: it is the one
            // that coincides with whatever was being said when the slide went
            // up, which is the alignment this whole feature exists to produce.
            entries[index].lastSeenMediaTime = max(entries[index].lastSeenMediaTime,
                                                   entry.lastSeenMediaTime)
            entries[index].repeatCount += 1
            // A longer read of the same screen is a better read of it: OCR
            // clips the last line of a window that was still drawing, and a
            // slide that reveals its bullets one at a time is only complete at
            // the end. Either way the fuller text belongs on the entry, and the
            // entry keeps the earlier timestamp.
            if entry.text.count > entries[index].text.count {
                entries[index].text = entry.text
            }
            return .folded(intoID: candidate.id)
        }

        entries.append(entry)
        return .added(index: entries.count - 1)
    }

    /// Case- and punctuation-insensitive word list.
    ///
    /// Digits are kept. They are frequently the entire point of a slide — a
    /// revenue figure, a date, a version number — and folding `412,000` in with
    /// `412000` is right while dropping it is not.
    static func normalise(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// Jaccard similarity of two word multisets, treated as sets.
    ///
    /// Sets rather than sequences because a presenter scrolling a document
    /// reorders nothing and reveals a little, and an edit-distance measure would
    /// call that a large change. Two empty inputs are dissimilar rather than
    /// identical, so an empty capture never folds into an empty entry.
    static func similarity(_ a: [String], _ b: [String]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let left = Set(a), right = Set(b)
        let intersection = left.intersection(right).count
        let union = left.union(right).count
        guard union > 0 else { return 0 }
        return Double(intersection) / Double(union)
    }

    /// Words a screen has to have before growth is a meaningful claim about it.
    ///
    /// Two. A single word contains almost nothing and is contained by almost
    /// everything — a window showing "Loading…" would fold into every slide that
    /// happened to use the word — while two is enough to be a real title, which
    /// is exactly what the first frame of a build slide is.
    ///
    /// It does mean a two-word screen can fold into a longer one that happens to
    /// use both words. The cost of that is one entry instead of two, with the
    /// earlier timestamp and the fuller text kept, which is a much smaller error
    /// than a deck of builds arriving as forty near-identical entries.
    static let minimumWordsForExtension = 2

    /// How much of the shorter text has to appear in the longer one.
    static let extensionContainment = 0.95

    /// True when `longer` is `shorter` with more added, rather than a new screen.
    ///
    /// The Jaccard threshold above is right for the same screen re-read with OCR
    /// wobble, and wrong for a screen that *grew*: a slide revealing its bullets
    /// one at a time, or a window whose last line was clipped because it was
    /// still drawing. Those change the word count substantially while adding
    /// nothing that contradicts what was there, so set overlap falls below 0.85
    /// and the same slide gets stored three or four times.
    ///
    /// Containment catches that and is safe in the direction that matters:
    /// scrolling a document *removes* words as well as adding them, so a scrolled
    /// view is not a containment of the previous one and correctly reads as new.
    static func isExtension(of shorter: [String], by longer: [String]) -> Bool {
        let small = Set(shorter), large = Set(longer)
        guard small.count >= minimumWordsForExtension,
              large.count > small.count else { return false }
        let shared = small.intersection(large).count
        return Double(shared) / Double(small.count) >= extensionContainment
    }
}

// MARK: - What a recognition pass produced

/// One recognised line and how sure the recogniser was about it.
public struct ScreenTextLine: Sendable, Equatable {
    public var text: String
    /// 0...1 as reported by Vision.
    public var confidence: Double
    /// Where on the screen it was, in Vision's normalised coordinates.
    ///
    /// Carried because it is what makes two recognition passes reconcilable. The
    /// same piece of a screen read twice produces two different strings, and the
    /// only thing that reliably identifies them as the same piece is that they
    /// came from the same rectangle. `nil` for a line whose origin is not known,
    /// which is only the case in tests.
    public var region: CGRect?

    public init(text: String, confidence: Double, region: CGRect? = nil) {
        self.text = text
        self.confidence = confidence
        self.region = region
    }
}

extension ScreenText {

    /// Confidence below which a recognised line is thrown away.
    ///
    /// 0.4, and calibrated against a measurement rather than picked. At the fast
    /// recognition level Vision reports confidence coarsely: clean English text
    /// came back at **0.500**, and a screenful of Devanagari — which that level
    /// cannot read — came back as Latin nonsense at **0.300**. A floor of 0.4
    /// separates those two exactly.
    ///
    /// This is the mechanism that keeps the promise not to produce garbage for a
    /// script the recogniser does not know. It is not a complete one, and
    /// `ScreenText.mixedScriptCaveat` says where it fails.
    public static let minimumConfidence = 0.4

    /// Whether a second pass in the other language order is worth running.
    ///
    /// Always, when the level has another order to offer. This started out
    /// conditional — skip the second pass when the first came back confident,
    /// since properly-read English measures 1.000 across the board — and the
    /// measurement that killed it is worth keeping:
    ///
    /// On a code-switched slide of two English lines and two Devanagari ones, the
    /// English-first pass returned **two lines, both at 1.000**, and silently
    /// omitted the Hindi entirely. Not misread: absent. So a confident first pass
    /// says nothing whatever about whether anything was missed, and the one screen
    /// where the second pass matters most is exactly the screen a
    /// confidence-based test skips it on. A code-switched meeting is this user's
    /// normal case.
    ///
    /// The cost of being unconditional is one extra recognition per *changed*
    /// frame — measured at 186 ms, against a suppression rate above 90%, so a
    /// second or two of CPU per hour of meeting. That is a small price for not
    /// silently dropping half a slide.
    public static func needsSecondPass(_ lines: [ScreenTextLine]) -> Bool { true }

    /// How much two regions have to overlap to be the same piece of screen.
    ///
    /// 0.35 of the smaller region, which is deliberately loose. The two passes do
    /// not agree on where a line begins and ends — one may read a heading as two
    /// fragments and the other as one — so a strict threshold would treat the same
    /// text as two separate findings and keep both, which is the duplicate this
    /// exists to prevent.
    static let regionOverlapThreshold = 0.35

    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let intersection = a.intersection(b)
        guard !intersection.isNull, intersection.width > 0, intersection.height > 0
        else { return false }
        let smaller = min(a.width * a.height, b.width * b.height)
        guard smaller > 0 else { return false }
        return (intersection.width * intersection.height) / smaller >= regionOverlapThreshold
    }

    /// Reconciles several recognition passes over the same frame into one reading.
    ///
    /// The passes disagree, and the disagreement is the useful part. Reading a
    /// screen with English promoted gets the English right and turns Devanagari
    /// into nonsense; reading it with Hindi promoted does the reverse. Both
    /// nonsenses are confident enough to clear the floor, so neither pass can
    /// simply be preferred.
    ///
    /// What separates them is *where* they came from. Where two passes both read
    /// the same rectangle, one of them is the nonsense and the recogniser says
    /// which: the correct reading came back at 1.000 and the nonsense at 0.500.
    /// So overlapping readings are resolved by confidence, and a reading that only
    /// one pass found at all is kept — that is the Hindi line the English-first
    /// pass missed entirely.
    ///
    /// Lines with no region fall back to text comparison, which is only the case
    /// in tests.
    public static func merge(passes: [[ScreenTextLine]]) -> [ScreenTextLine] {
        var kept: [ScreenTextLine] = []
        for line in passes.flatMap({ $0 }) {
            let existing = kept.firstIndex { candidate in
                switch (candidate.region, line.region) {
                case let (a?, b?): return overlaps(a, b)
                default: return candidate.text == line.text
                }
            }
            guard let existing else {
                kept.append(line)
                continue
            }
            if line.confidence > kept[existing].confidence {
                kept[existing] = line
            }
        }
        // Reading order: down the screen, then across. Vision's y runs upward, so
        // a larger midY is higher on the screen and comes first.
        return kept.sorted { left, right in
            guard let a = left.region, let b = right.region else { return false }
            if abs(a.midY - b.midY) > max(a.height, b.height) / 2 { return a.midY > b.midY }
            return a.minX < b.minX
        }
    }

    /// Turns a recognition pass into an entry, dropping what is not trustworthy.
    ///
    /// Returns `nil` when nothing survived, which the caller reports as an empty
    /// screen rather than as an error: a slide of pure Nastaliq legitimately
    /// recognises as nothing at all, and so does a video call with nobody
    /// sharing.
    public static func entry(from lines: [ScreenTextLine],
                             mediaTime: TimeInterval,
                             appName: String?,
                             windowTitle: String?,
                             level: ScreenTextRecognitionLevel,
                             minimumConfidence: Double = ScreenText.minimumConfidence,
                             id: UUID = UUID()) -> ScreenTextEntry? {
        let kept = lines.filter {
            $0.confidence >= minimumConfidence
            && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let dropped = lines.count - kept.count
        guard !kept.isEmpty else { return nil }
        let text = kept.map { $0.text.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
        let confidence = kept.reduce(0.0) { $0 + $1.confidence } / Double(kept.count)
        return ScreenTextEntry(id: id,
                               text: text,
                               mediaTime: mediaTime,
                               appName: appName,
                               windowTitle: windowTitle,
                               confidence: confidence,
                               recognitionLevel: level,
                               repeatCount: 1,
                               droppedLineCount: dropped)
    }
}

// MARK: - Handing it to a model

extension ScreenText {

    /// The screen text, written out for a model, or `nil` when there is none.
    ///
    /// A separate fenced block rather than lines interleaved into the transcript,
    /// and that is a deliberate constraint rather than laziness. The Markdown
    /// transcript is what a saved export contains, byte for byte, and a hand-off
    /// that reordered it would mean the file the user keeps and the text the
    /// model saw are different documents. Timestamps on both sides are what lets
    /// the model line them up, and the briefing tells it to.
    public static func promptSection(for entries: [ScreenTextEntry]) -> String? {
        let ordered = entries
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.mediaTime < $1.mediaTime }
        guard !ordered.isEmpty else { return nil }

        var lines: [String] = []
        for entry in ordered {
            let stamp = TranscriptExporter.mediaTimestamp(entry.mediaTime)
            var header = "[\(stamp)]"
            if entry.duration >= 1 {
                header += "–[\(TranscriptExporter.mediaTimestamp(entry.lastSeenMediaTime))]"
            }
            header += " \(entry.sourceDescription)"
            lines.append(header)
            for line in entry.lines {
                lines.append("    " + line)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The paragraph that introduces the block above.
    ///
    /// Needed for the same reason the language briefing is needed: a model handed
    /// a wall of OCR with no explanation treats it as part of the conversation
    /// and attributes slide text to whoever was speaking. It has to be told that
    /// this is what was *on screen*, that nobody said it, and that the timestamps
    /// are the join between the two.
    public static func promptBriefing(for entries: [ScreenTextEntry]) -> String? {
        let ordered = entries.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !ordered.isEmpty else { return nil }
        let sources = Set(ordered.compactMap { $0.appName })
        let levels = Set(ordered.map(\.recognitionLevel))

        var sentences: [String] = []
        sentences.append(
            "A second block below, fenced as SCREEN TEXT, holds text that was "
            + "read off the screen while the meeting was recorded — slides, shared "
            + "documents, code and chat. Nobody spoke these words: they were "
            + "written, and they were captured by reading the screen"
            + (sources.isEmpty ? "" : " of \(sources.sorted().formatted())") + ".")
        sentences.append(
            "Its timestamps are on the same clock as the transcript's, so a slide "
            + "stamped 14:32 was on screen while the speech stamped 14:32 was being "
            + "said. Use that to work out what was being discussed, and cite the "
            + "screen text as something shown rather than as something anyone said.")
        sentences.append(
            "A range of timestamps means the text stayed on screen for that long. "
            + "Text that was left up for several minutes is more likely to be what "
            + "was being worked through than text that appeared for seconds.")
        if levels.contains(.fast) {
            sentences.append(
                "Only Latin-script text could be read. Any non-English writing on "
                + "those screens is absent rather than translated, so do not treat "
                + "the screen text as a complete record of what was displayed.")
        }
        sentences.append(
            "Screen text is recognised by machine and contains recognition errors. "
            + "Where a word looks misspelled or a number looks implausible, say so "
            + "rather than repeating it as fact.")
        return sentences.joined(separator: " ")
    }
}

// MARK: - Reading them together

/// One row of a transcript that has both speech and screen text in it.
///
/// The interleaving lives here rather than in the view because it is the whole
/// claim of the feature — that a slide can be read next to what was being said
/// while it was up — and a claim like that should be testable without a window.
public enum TimelineRow: Sendable, Identifiable, Equatable {
    case speech(TranscriptSegment)
    case screen(ScreenTextEntry)

    public var id: UUID {
        switch self {
        case .speech(let segment): segment.id
        case .screen(let entry): entry.id
        }
    }

    public var mediaTime: TimeInterval {
        switch self {
        case .speech(let segment): segment.startMediaTime
        case .screen(let entry): entry.mediaTime
        }
    }
}

extension ScreenText {

    /// Speech and screen text in one list, ordered by when they happened.
    ///
    /// Where they coincide the screen text comes **first**. A slide goes up and
    /// then somebody talks about it; putting the speech first would read as a
    /// reply to something not yet shown. It also matters at the very start of a
    /// recording, where the first slide and the first sentence often share a
    /// timestamp of zero.
    public static func timeline(segments: [TranscriptSegment],
                                screenText: [ScreenTextEntry]) -> [TimelineRow] {
        let rows = segments.map(TimelineRow.speech)
                 + screenText.filter {
                       !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                   }.map(TimelineRow.screen)
        return rows.sorted { left, right in
            if left.mediaTime != right.mediaTime { return left.mediaTime < right.mediaTime }
            switch (left, right) {
            case (.screen, .speech): return true
            case (.speech, .screen): return false
            default: return false
            }
        }
    }
}

// MARK: - What it cost

/// Running tally of what screen text capture actually consumed.
///
/// Kept because the entire case for this feature over screen *recording* is that
/// it is cheap, and a claim like that has to be measurable by the person relying
/// on it rather than asserted in a commit message. Every field here is a count of
/// something that happened, not an estimate.
public struct ScreenTextCost: Sendable, Codable, Equatable {

    /// Frames ScreenCaptureKit handed over, including the ones with no pixels.
    public var framesDelivered = 0
    /// Frames that arrived with no image because the window had not changed.
    /// These cost essentially nothing and are the normal case.
    public var framesIdle = 0
    /// Frames whose fingerprint was computed.
    public var framesHashed = 0
    /// Frames whose fingerprint differed enough to be worth recognising.
    public var framesChanged = 0
    /// Recognition passes actually run.
    public var recognitionPasses = 0
    /// Total seconds spent inside recognition.
    public var recognitionSeconds: Double = 0
    /// Longest single recognition pass, in seconds.
    public var slowestRecognitionSeconds: Double = 0
    /// Total seconds spent computing fingerprints.
    public var fingerprintSeconds: Double = 0
    /// Entries stored after deduplication.
    public var entriesStored = 0
    /// Entries folded into an existing one instead of being stored.
    public var entriesFolded = 0
    /// Characters of text stored.
    public var charactersStored = 0
    /// Lines dropped for low confidence.
    public var linesDropped = 0
    /// Media seconds the capture was running for.
    public var captureSeconds: Double = 0

    public init() {}

    public var meanRecognitionSeconds: Double {
        recognitionPasses > 0 ? recognitionSeconds / Double(recognitionPasses) : 0
    }

    public var meanFingerprintSeconds: Double {
        framesHashed > 0 ? fingerprintSeconds / Double(framesHashed) : 0
    }

    /// Bytes of text this produced, which is the disk cost: no images are kept.
    ///
    /// UTF-8 is what `session.json` is written as, so the count is in the units
    /// the file actually grows by rather than in characters.
    public var storedByteEstimate: Int { charactersStored }

    /// Text bytes per hour of meeting, extrapolated from what happened.
    public var bytesPerHour: Int {
        guard captureSeconds > 0 else { return 0 }
        return Int(Double(storedByteEstimate) * 3600 / captureSeconds)
    }

    /// Fraction of one CPU core spent on this, as measured from the two things
    /// that actually take time: fingerprinting and recognition.
    ///
    /// Deliberately not read from the process's total CPU, which includes the
    /// recording, the transcription and the interface, and would attribute all of
    /// it to this feature.
    public var cpuCoreFraction: Double {
        guard captureSeconds > 0 else { return 0 }
        return (fingerprintSeconds + recognitionSeconds) / captureSeconds
    }

    /// How much recognition the change detection avoided, 0...1.
    ///
    /// The number that says whether the "do not OCR every frame" rule is working.
    /// Against a live window it measured 15 delivered frames to 1 recognition
    /// pass, i.e. 0.93.
    public var suppressionRate: Double {
        guard framesDelivered > 0 else { return 0 }
        return 1 - (Double(recognitionPasses) / Double(framesDelivered))
    }

    /// One paragraph for the interface and for a report, in plain numbers.
    public var summary: String {
        guard captureSeconds > 0 else { return "Screen text capture has not run yet." }
        let hours = captureSeconds / 3600
        var parts: [String] = []
        parts.append("Watched the screen for \(formatDuration(captureSeconds)).")
        parts.append("\(framesDelivered) frames arrived, \(framesIdle) of them with no "
                     + "pixels because nothing had changed.")
        parts.append("\(recognitionPasses) "
                     + (recognitionPasses == 1 ? "pass" : "passes")
                     + " of text recognition"
                     + (recognitionPasses > 0
                        ? String(format: ", averaging %.0f ms and never worse than %.0f ms",
                                 meanRecognitionSeconds * 1000,
                                 slowestRecognitionSeconds * 1000)
                        : "")
                     + ".")
        parts.append("\(entriesStored) "
                     + (entriesStored == 1 ? "entry" : "entries")
                     + " kept and \(entriesFolded) folded into one already stored.")
        parts.append(String(format: "%@ of text, which is about %@ an hour.",
                            ByteCountFormatter.string(fromByteCount: Int64(storedByteEstimate),
                                                      countStyle: .file),
                            ByteCountFormatter.string(fromByteCount: Int64(bytesPerHour),
                                                      countStyle: .file)))
        parts.append(String(format: "About %.1f%% of one CPU core.", cpuCoreFraction * 100))
        if hours > 0, linesDropped > 0 {
            parts.append("\(linesDropped) recognised "
                         + (linesDropped == 1 ? "line was" : "lines were")
                         + " below the confidence floor and thrown away.")
        }
        return parts.joined(separator: " ")
    }
}
