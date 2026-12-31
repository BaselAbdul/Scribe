import Foundation

/// Which side of a conversation a line of transcript came from.
///
/// Deliberately two sides and not `n`. Scribe has no diarisation and is not
/// getting any: what it has is two capture paths, and on a call those paths
/// happen to divide the participants into "the person holding this Mac" and
/// "everyone else". That is a real and useful split — it is the difference
/// between a commitment the user made and one they merely heard — but it is
/// not speaker identification, and nothing in this file should be read as
/// claiming otherwise. Three people on the far end are one `others`.
public enum Speaker: String, Sendable, Codable, CaseIterable, Hashable {
    /// Came off the microphone on a machine that was capturing the far side
    /// separately, so the microphone is the near side by elimination.
    case you
    /// Came off the system-audio tap, which is every remote participant summed
    /// into one stream by the conferencing app before Scribe ever sees it.
    case others
    /// The recording cannot support the distinction. Either the transcript was
    /// taken off the mix, or the only track was a microphone that heard the
    /// whole room.
    case unattributed

    /// Label for a badge in the transcript.
    public var displayName: String {
        switch self {
        case .you: "You"
        case .others: "Others"
        case .unattributed: "Unattributed"
        }
    }

    /// Label used inside the transcript handed to a model.
    ///
    /// Longer than `displayName` on purpose. A badge sits next to a colour and
    /// an icon and in a window whose header has already explained the split; a
    /// line in a prompt has none of that context and has to carry its own
    /// meaning, and "Others" alone invites the model to guess at individual
    /// names it was never given.
    public var promptLabel: String {
        switch self {
        case .you: "You"
        case .others: "Other participants"
        case .unattributed: "Unattributed"
        }
    }

    public var symbolName: String {
        switch self {
        case .you: "person.fill"
        case .others: "person.2.fill"
        case .unattributed: "person.crop.circle.badge.questionmark"
        }
    }
}

/// What a given recording can and cannot say about who was speaking.
///
/// This type exists because the honest answer is usually "less than you would
/// hope", and the interface has to be able to say so. Three separate things
/// have to line up before a transcript can be split into two speakers, and any
/// one of them failing is common:
///
/// 1. The recording has to have captured system audio at all. A phone never
///    does — no iOS app may record another app's output — and a Mac only does
///    when the user granted audio capture and left the setting on.
/// 2. The *transcript* has to have been produced from the separate tracks
///    rather than from the mix. `Settings.transcriptionSource` defaults to
///    `.mixed`, for good reasons set out where it is declared, and a mixed
///    transcript is unattributable by construction: the two sides were summed
///    into one waveform before the recogniser ran.
/// 3. Both sides have to have actually said something.
///
/// So the common case on an existing library is *not* a clean split, and
/// pretending otherwise would be worse than saying nothing: a transcript that
/// labels every line "You" when only the far side was transcribed is an
/// actively misleading artefact to hand to a summariser.
public struct SpeakerAttribution: Sendable, Equatable {

    /// Why attribution is or is not available, in enough detail for the
    /// interface to say something specific rather than "unavailable".
    public enum Availability: Sendable, Equatable {
        /// Both sides are present as separately-tagged segments. The only
        /// state in which `speaker(for:)` returns anything but `.unattributed`
        /// for more than one value.
        case split
        /// Exactly one side was transcribed. Carries which one, because "only
        /// what you said" and "only what they said" are different problems and
        /// the second one is how this user's existing library actually looks.
        case oneSideOnly(Speaker)
        /// The transcript came off the mixed track. Both sides are in the
        /// words and neither is in the metadata.
        case mixedOnly
        /// The recording only ever had a microphone. On a phone that is the
        /// platform's rule rather than a setting; either way the microphone
        /// heard the room, so it is not "you".
        case microphoneOnlyCapture
        /// Nothing has been transcribed yet.
        case noTranscript
    }

    /// How far the two sides of a split can be trusted to be different people.
    ///
    /// Measured, not assumed, and it had to be: the first real two-sided
    /// transcript this feature produced — a 7:21 stand-up recorded on this
    /// machine — came back with both sides saying nearly the same words. The
    /// microphone was hearing the far end through the Mac's speakers, so the
    /// same utterance was transcribed twice and labelled once as each speaker.
    ///
    /// That is worse than no attribution at all. A summariser handed a
    /// transcript where every commitment appears under both labels does not
    /// produce a slightly noisier answer; it produces a confidently wrong one
    /// about who owns what, which is the exact failure speaker labels were
    /// added to prevent.
    public enum Crosstalk: Sendable, Equatable {
        /// No split to contaminate.
        case notApplicable
        /// The two sides say different things, as two people would.
        case clean(score: Double)
        /// The two sides substantially echo each other. Almost always speakers
        /// rather than headphones.
        case suspected(score: Double)

        public var score: Double? {
            switch self {
            case .notApplicable: nil
            case .clean(let s), .suspected(let s): s
            }
        }

        public var isSuspected: Bool {
            if case .suspected = self { return true }
            return false
        }
    }

    public var availability: Availability
    public var crosstalk: Crosstalk
    public var youCount: Int
    public var othersCount: Int
    public var unattributedCount: Int
    /// True when the session has both a microphone and a system-audio file on
    /// disk, so re-transcribing the two separately *could* produce a split even
    /// though the current transcript has none. Drives the offer to do so; see
    /// `SessionStore` for what that costs.
    public var canBeRecoveredByRetranscribing: Bool

    public init(availability: Availability,
                crosstalk: Crosstalk = .notApplicable,
                youCount: Int = 0,
                othersCount: Int = 0,
                unattributedCount: Int = 0,
                canBeRecoveredByRetranscribing: Bool = false) {
        self.availability = availability
        self.crosstalk = crosstalk
        self.youCount = youCount
        self.othersCount = othersCount
        self.unattributedCount = unattributedCount
        self.canBeRecoveredByRetranscribing = canBeRecoveredByRetranscribing
    }

    /// Works out what this session's transcript supports.
    ///
    /// Reads the segments rather than the settings, because the settings
    /// describe what will happen next and the segments describe what actually
    /// happened — a session recorded under one `transcriptionSource` and
    /// re-transcribed under another would otherwise be described wrongly.
    public init(session: Session, segments: [TranscriptSegment]) {
        self.init(captureProfile: session.captureProfile,
                  trackSources: session.tracks.map(\.source),
                  segments: segments)
    }

    /// The same derivation for a recording that is still running, and so has
    /// a capture profile but no finished files yet.
    ///
    /// Kept as the primary initialiser rather than as a convenience on top of
    /// the `Session` one so that the live transcript and a saved one cannot
    /// drift: the header above a meeting in progress has to make exactly the
    /// same claim the export made afterwards, or the app contradicts itself
    /// between the two places the user reads it.
    public init(captureProfile: Session.CaptureProfile?,
                trackSources: [AudioSource],
                segments: [TranscriptSegment]) {
        let speakable = segments.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let profile = captureProfile
        let hasBothTracks = trackSources.contains(.microphone)
            && trackSources.contains(.systemAudio)

        var sources = Set<AudioSource>()
        for segment in speakable { sources.insert(segment.source) }

        // A capture that could only ever have been a microphone puts the whole
        // room on one track, so the microphone is not the near side and must
        // not be labelled as though it were. This is checked before the source
        // counting below precisely so that an iOS recording — every segment
        // tagged `.microphone`, which would otherwise read as a clean
        // "everything is You" — comes out as unattributable instead.
        let microphoneIsTheWholeRoom =
            profile == .microphoneOnly || profile == .microphoneOnlyByChoice

        let availability: Availability
        if speakable.isEmpty {
            availability = .noTranscript
        } else if microphoneIsTheWholeRoom && !sources.contains(.systemAudio) {
            availability = .microphoneOnlyCapture
        } else if sources.contains(.microphone) && sources.contains(.systemAudio) {
            availability = .split
        } else if sources == [.microphone] {
            availability = .oneSideOnly(.you)
        } else if sources == [.systemAudio] {
            availability = .oneSideOnly(.others)
        } else {
            availability = .mixedOnly
        }

        var you = 0, others = 0, unattributed = 0
        for segment in speakable {
            switch Self.speaker(for: segment, availability: availability) {
            case .you: you += 1
            case .others: others += 1
            case .unattributed: unattributed += 1
            }
        }

        self.init(availability: availability,
                  crosstalk: availability == .split
                      ? Self.measureCrosstalk(speakable)
                      : .notApplicable,
                  youCount: you,
                  othersCount: others,
                  unattributedCount: unattributed,
                  // Only worth offering where it would change the answer.
                  canBeRecoveredByRetranscribing: hasBothTracks && availability != .split)
    }

    // MARK: Crosstalk

    /// Overlap above which the two sides are treated as the same speech twice.
    ///
    /// Two people in a conversation do reuse each other's words — they agree,
    /// they repeat a date back, they say the name of the thing being discussed
    /// — so some overlap is normal and a threshold near zero would condemn
    /// every real meeting. The number here is set from the two cases actually
    /// in hand: a clean two-sided exchange scores well under 0.2, and the
    /// speaker-bleed stand-up scores around 0.5. 0.35 sits between them with
    /// room either side.
    ///
    /// Deliberately a single tunable constant rather than a cleverer model.
    /// The claim being made is only "these two tracks look like the same
    /// audio", and the consequence of getting it wrong is a warning the user
    /// can read and dismiss, not a change to their transcript.
    public static let crosstalkThreshold = 0.35

    /// Seconds per comparison bucket.
    ///
    /// Segment boundaries do not line up between the two passes — the same
    /// sentence comes back cut differently on each track — so comparing
    /// segment against segment misses the duplication that is obvious to a
    /// reader. Ten seconds is long enough to contain the same utterance on
    /// both sides however each pass chose to split it, and short enough that
    /// two people genuinely talking about one subject are not pooled into
    /// looking identical.
    static let crosstalkWindow: TimeInterval = 10

    /// How much the two sides of a split echo each other, 0...1.
    ///
    /// `nil` when there is not enough material on both sides to compare, which
    /// is honest rather than defensive: a call where the user said three words
    /// gives no evidence either way, and reporting a confident 0 for it would
    /// be inventing reassurance.
    public static func crosstalkOverlap(_ segments: [TranscriptSegment]) -> Double? {
        var byWindow: [Int: (you: Set<String>, others: Set<String>)] = [:]
        for segment in segments {
            let words = contentWords(segment.text)
            guard !words.isEmpty else { continue }
            let bucket = Int(max(0, segment.startMediaTime) / crosstalkWindow)
            var entry = byWindow[bucket] ?? (you: [], others: [])
            switch segment.source {
            case .microphone: entry.you.formUnion(words)
            case .systemAudio: entry.others.formUnion(words)
            case .mixed: continue
            }
            byWindow[bucket] = entry
        }

        // Only windows where both sides spoke can say anything. A window where
        // one side was silent is a normal turn, not evidence of separation.
        let comparable = byWindow.values.filter { !$0.you.isEmpty && !$0.others.isEmpty }
        guard comparable.count >= 3 else { return nil }

        let scores = comparable.map { window -> Double in
            let shared = window.you.intersection(window.others).count
            // Overlap coefficient rather than Jaccard: one side being much more
            // talkative than the other is ordinary, and Jaccard would read that
            // asymmetry as separation regardless of how much was duplicated.
            let smaller = min(window.you.count, window.others.count)
            return smaller == 0 ? 0 : Double(shared) / Double(smaller)
        }
        return scores.reduce(0, +) / Double(scores.count)
    }

    static func measureCrosstalk(_ segments: [TranscriptSegment]) -> Crosstalk {
        guard let score = crosstalkOverlap(segments) else { return .notApplicable }
        return score >= crosstalkThreshold ? .suspected(score: score) : .clean(score: score)
    }

    /// Tokens worth comparing: lowercased, stripped of punctuation, minus the
    /// fillers and function words that two unrelated people say constantly.
    ///
    /// The stop list is short and English-only on purpose. This has to work on
    /// Urdu and on code-switched speech, where a curated list would be both
    /// incomplete and a source of bias; what makes the measure work there is
    /// that content words are rare enough that sharing them is meaningful.
    /// Removing the handful of English fillers that appear in *every* segment
    /// of a transcript from this pipeline is worth it because they otherwise
    /// put a floor of about 0.2 under every score.
    static func contentWords(_ text: String) -> Set<String> {
        var words = Set<String>()
        for raw in text.lowercased().split(whereSeparator: {
            $0.isWhitespace || ($0.isPunctuation && $0 != "'")
        }) {
            let word = String(raw)
            guard word.count >= 2, !crosstalkFillers.contains(word) else { continue }
            words.insert(word)
        }
        return words
    }

    private static let crosstalkFillers: Set<String> = [
        "uh", "um", "ah", "er", "hmm", "mm", "yeah", "yes", "no", "ok", "okay",
        "so", "the", "a", "an", "and", "or", "but", "of", "to", "in", "is",
        "it", "that", "this", "we", "i", "you", "he", "she", "they", "was",
        "are", "be", "for", "on", "at", "as", "with", "do", "does", "did",
    ]

    /// Whether the transcript can be divided into two speakers at all.
    public var isSplit: Bool { availability == .split }

    /// The speaker for one segment under this attribution.
    ///
    /// Goes through the availability rather than reading `segment.source`
    /// directly, so that a segment tagged `.microphone` in a recording that
    /// could not tell the sides apart comes back `.unattributed` instead of a
    /// confident and wrong "You".
    public func speaker(for segment: TranscriptSegment) -> Speaker {
        Self.speaker(for: segment, availability: availability)
    }

    static func speaker(for segment: TranscriptSegment,
                        availability: Availability) -> Speaker {
        switch availability {
        case .split:
            switch segment.source {
            case .microphone: return .you
            case .systemAudio: return .others
            case .mixed: return .unattributed
            }
        case .oneSideOnly(let only):
            // One side only is still attributable — it is just incomplete.
            // Labelling it is what lets a summariser know that the absence of
            // the other side is a gap in the recording rather than silence.
            return segment.source == .mixed ? .unattributed : only
        case .mixedOnly, .microphoneOnlyCapture, .noTranscript:
            return .unattributed
        }
    }

    // MARK: Prose

    /// One sentence for the interface, saying what the labels mean here.
    ///
    /// Every branch says something. There is no state in which the interface
    /// shows speaker labels and stays quiet about how far to trust them.
    public var explanation: String {
        switch availability {
        case .split where crosstalk.isSuspected:
            return "These labels are not trustworthy on this recording. Both sides are "
                + "saying nearly the same words, which means the microphone was "
                + "picking up the other participants through your speakers, so the "
                + "same speech has been transcribed twice and labelled once as each "
                + "person. Wearing headphones fixes it for future recordings."
        case .split:
            return "Lines are split by capture path: “You” is your microphone, "
                + "“Others” is the audio your Mac played, which is every remote "
                + "participant mixed together by the meeting app. Scribe cannot tell "
                + "individual remote people apart."
        case .oneSideOnly(.you):
            return "Only your microphone was transcribed, so nothing the other "
                + "participants said is in this transcript. Their audio may still be "
                + "on disk."
        case .oneSideOnly(.others):
            return "Only the audio your Mac played was transcribed, so nothing you "
                + "said into the microphone is in this transcript. Your audio may "
                + "still be on disk."
        case .oneSideOnly(.unattributed):
            return "This transcript came from a single capture path."
        case .mixedOnly:
            return "This transcript was taken from the mixed track, where your "
                + "microphone and the meeting audio are already summed into one "
                + "waveform. Nothing can be attributed to a speaker from it."
        case .microphoneOnlyCapture:
            return "This recording has a microphone track only, and a microphone "
                + "hears the whole room. Scribe cannot tell you apart from anyone "
                + "else on it."
        case .noTranscript:
            return "Nothing has been transcribed yet."
        }
    }

    /// The short form for a header, where the long explanation goes in a
    /// tooltip.
    public var headline: String {
        switch availability {
        case .split where crosstalk.isSuspected:
            return "Speakers bled into the mic"
        case .split:
            return "You \(youCount) · Others \(othersCount)"
        case .oneSideOnly(let only):
            return "\(only.displayName) only"
        case .mixedOnly:
            return "No speaker split"
        case .microphoneOnlyCapture:
            return "One room, one track"
        case .noTranscript:
            return "No transcript"
        }
    }

    /// What the model is told about the labels it is about to read.
    ///
    /// `nil` where there is nothing worth saying, which keeps a briefing that
    /// is already several paragraphs long from growing a paragraph that says
    /// "there is no information here". The mixed and microphone-only cases are
    /// the exception: those *do* get a sentence, because a model asked for
    /// action items will otherwise attribute commitments to whoever it
    /// imagines was talking, and telling it that the transcript cannot support
    /// that is the whole point.
    public var promptBriefing: String? {
        switch availability {
        case .split where crosstalk.isSuspected:
            // Tells the model to distrust the labels rather than hiding them.
            // Stripping them would lose the timestamps' pairing and leave the
            // duplication unexplained, which is how a summariser ends up
            // reporting the same decision twice as two separate events.
            return "The lines carry speaker labels, but do not rely on them for this "
                + "recording, and do not report who owns a commitment on the strength "
                + "of them. The microphone picked up the other participants through "
                + "the speakers, so most utterances appear twice — once labelled "
                + "“You” and once labelled “Other participants” — at almost the same "
                + "timestamp and in slightly different words. Treat two such lines as "
                + "one thing said once, not as two people agreeing, and where you "
                + "cannot tell from the words themselves who was speaking, say so."
        case .split:
            return "Each line is labelled with who said it. “You” is the person who "
                + "made this recording, captured from their own microphone. “Other "
                + "participants” is everyone else on the call, captured from the "
                + "audio the machine played — they are summed into one channel by "
                + "the meeting software, so they cannot be told apart from each "
                + "other and you must not guess at individual names for them. "
                + "This distinction is reliable: it comes from which microphone or "
                + "output the audio physically arrived on, not from voice analysis. "
                + "Use it. When you record who committed to something, a line "
                + "labelled “You” is a commitment the person you are writing for "
                + "made, and a line labelled “Other participants” is one they were "
                + "given or heard."
        case .oneSideOnly(.others):
            return "Every line here came from the audio the machine played, which is "
                + "the other participants. The recording's own microphone was not "
                + "transcribed, so anything the person you are writing for said is "
                + "missing entirely. Treat gaps in the conversation as their side of "
                + "it, and do not attribute any line to them."
        case .oneSideOnly(.you):
            return "Every line here came from the recording's own microphone, so it "
                + "is one side of a conversation: what the person you are writing "
                + "for said. The other participants were not transcribed, so treat "
                + "gaps as their turns and do not invent what they said."
        case .oneSideOnly(.unattributed):
            return nil
        case .mixedOnly:
            return "The lines are not labelled by speaker, and cannot be: this "
                + "transcript was produced from a single mixed recording of everyone "
                + "at once. Where you cannot tell from the words themselves who was "
                + "speaking, say so rather than assigning an owner."
        case .microphoneOnlyCapture:
            return "The lines are not labelled by speaker. This was recorded on a "
                + "single microphone in a room, so every voice it picked up is on "
                + "one track. Where you cannot tell from the words themselves who "
                + "was speaking, say so rather than assigning an owner."
        case .noTranscript:
            return nil
        }
    }
}
