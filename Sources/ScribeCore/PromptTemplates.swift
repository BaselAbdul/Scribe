import Foundation

/// The instruction half of a ChatGPT hand-off.
///
/// Separate from `ChatGPTHandoff`, which assembles and delivers the message,
/// because these strings are the product: what the model is told to do decides
/// whether the feature is useful, and they want reading and editing as prose
/// rather than as an implementation detail buried in a URL builder.
///
/// Three things are true of all four prompts and are worth stating once:
///
/// * They are **directive**. "Summarise this" produces a paraphrase of the
///   whole meeting, which is no more use than the transcript. Each prompt says
///   what shape the answer takes and what to leave out.
/// * They **forbid invention** explicitly. The failure mode of a summarising
///   model on a meeting transcript is not omission, it is confident
///   fabrication of an owner or a date that nobody said, and the only reliable
///   defence is to name it and to give the model somewhere honest to put the
///   uncertainty instead.
/// * They say **nothing about language**. That is `PromptContext`'s job, so
///   the code-switching briefing stays in one place and cannot drift between
///   the four of them.
public enum PromptKind: String, Sendable, Codable, CaseIterable, Hashable {
    case meetingNotes
    case keyTakeaways
    case actionItems
    /// Summary, takeaways and notes in one message.
    ///
    /// Added last rather than first so the order of the menus that already
    /// existed does not shift underneath anyone. It is the prompt the automatic
    /// hand-off sends, and the reason it exists is that the automatic case gets
    /// exactly one shot: nobody is standing there to pick a template, so asking
    /// for one of the three and guessing wrong wastes the whole hand-off. It
    /// overlaps the other three on purpose.
    case combined

    /// Everything `combined` asks for, plus the action items, plus what was on
    /// screen — and, more to the point, the two read against each other.
    ///
    /// Offered only for a recording that actually watched the screen, because
    /// on any other recording it is the combined prompt with a paragraph about
    /// slides that do not exist, which is how a model is invited to invent
    /// some. `offered(hasScreenText:)` is what enforces that.
    ///
    /// It exists because the screen is where the specifics live. Speech says
    /// "as you can see here" and "that number"; the slide says which number.
    /// The material for this was already being sent with every hand-off — what
    /// was missing was an instruction to use it.
    case combinedWithScreen

    /// Label for the button or menu item.
    public var title: String {
        switch self {
        case .meetingNotes: "Meeting Notes"
        case .keyTakeaways: "Key Takeaways"
        case .actionItems: "Action Items"
        case .combined: "Summary, Takeaways & Notes"
        case .combinedWithScreen: "Everything, Including the Screen"
        }
    }

    /// Prompts worth offering for one recording.
    ///
    /// Order is preserved from `allCases`, so nothing a user already knows
    /// where to find moves when the screen prompt appears or disappears.
    public static func offered(hasScreenText: Bool) -> [PromptKind] {
        allCases.filter { hasScreenText || !$0.requiresScreenText }
    }

    /// Whether this prompt is meaningless without screen text.
    public var requiresScreenText: Bool {
        self == .combinedWithScreen
    }

    /// One line for a tooltip, saying what comes back rather than restating
    /// the title.
    public var subtitle: String {
        switch self {
        case .meetingNotes: "Structured notes on what was discussed, grouped by topic"
        case .keyTakeaways: "The handful of things that actually mattered"
        case .actionItems: "Who committed to what, and by when"
        case .combined: "A short summary, the takeaways and brief notes, in one reply"
        case .combinedWithScreen:
            "Summary, takeaways and commitments, read against the slides and "
            + "documents that were on screen"
        }
    }

    public var symbolName: String {
        switch self {
        case .meetingNotes: "doc.text"
        case .keyTakeaways: "sparkles"
        case .actionItems: "checklist"
        case .combined: "text.append"
        case .combinedWithScreen: "text.viewfinder"
        }
    }

    /// The instruction sent to the model.
    public var instruction: String {
        switch self {
        case .meetingNotes:
            """
            Write structured notes on what was discussed in this meeting.

            Organise by topic rather than chronologically: group everything said \
            about one subject together, even where the conversation jumped around \
            and came back to it. Under each topic, give the substance — the \
            positions people took, the reasoning behind them, what was settled, \
            and what was left open. Record a disagreement as a disagreement \
            rather than flattening it into a consensus that was not reached.

            Attribute points to the person who made them where the transcript \
            makes that clear, and leave them unattributed where it does not.

            Aim for something that can be read in two minutes. Add no advice, no \
            recommendations and no next steps of your own — only what was \
            actually said.
            """
        case .keyTakeaways:
            """
            List the things from this meeting that actually mattered: the \
            decisions taken, the changes of direction, and the new information \
            someone who missed it would need to know.

            Three to seven points. Each should stand on its own, be specific \
            enough to act on, and tell the reader something they could not have \
            guessed from the meeting's title. Leave out routine status updates, \
            pleasantries, and anything that was restated without adding to it.

            Order them by how much they matter, not by when they came up. If the \
            meeting genuinely produced nothing significant, say so plainly rather \
            than padding the list out.
            """
        case .actionItems:
            """
            Extract the commitments made in this meeting.

            Give them as a table with four columns: what was committed to, who \
            owns it, the deadline, and the timestamp where it was agreed.

            Be strict about attribution, and prefer an admission of uncertainty \
            to a plausible guess:

            * Where no owner was named, write "unassigned" — do not infer one \
              from who happened to be talking.
            * Where no deadline was given, write "no date" — do not translate a \
              vague "soon" into a week.
            * Where something was raised as a possibility rather than taken on \
              ("we should probably look at that"), keep it out of the table and \
              list it underneath as "Mentioned, not committed".

            If nothing was committed to, say so instead of assembling a table \
            from the discussion.
            """
        case .combined:
            """
            Read this meeting transcript and give me three things in one reply, \
            under these three headings, in this order.

            **Summary.** A short prose summary that gets the points across — what \
            this meeting was about and where it ended up. Aim for one or two \
            paragraphs that someone who missed it could read instead of the \
            transcript.

            **Key takeaways.** Three to seven bullets: the decisions taken, the \
            changes of direction, and the new information that matters. Order them \
            by importance rather than by when they came up. Each should be specific \
            enough to act on.

            **Meeting notes.** Brief notes on what was discussed, grouped by topic \
            rather than chronologically, even where the conversation jumped around \
            and came back. Under each topic give the substance: the positions taken, \
            what was settled, and what was left open. Record a disagreement as a \
            disagreement rather than flattening it into a consensus that was never \
            reached.

            Do not miss key details. Being brief matters less than being complete: \
            if something was decided, committed to, disagreed over, or raised as a \
            risk, it belongs in this reply somewhere. Read the whole transcript \
            before you start writing, and prefer a longer answer to one that drops \
            a decision. Where a deadline, a number or an owner was actually named, \
            keep it.

            Do not invent anything. The failure mode here is a confident guess at \
            an owner or a date that nobody said, so where the transcript does not \
            settle something, write that it is unclear instead of filling it in. \
            Attribute points to the person who made them only where the transcript \
            makes that clear. Add no advice or recommendations of your own — only \
            what was actually said.
            """
        case .combinedWithScreen:
            """
            You have two records of the same meeting: a transcript of what was \
            said, and the text that was on screen while it was said. Read both, \
            and read them against each other — most of what makes this meeting \
            reconstructable is in the join between them.

            Both blocks are timestamped on the same clock. A slide stamped 14:32 \
            was on screen while the speech stamped 14:32 was being said. Use that \
            correspondence throughout rather than treating the two as separate \
            documents.

            Give me one reply under these five headings, in this order.

            **Summary.** One or two paragraphs: what this meeting was about and \
            where it ended up. Enough that someone who missed it could read this \
            instead of the transcript.

            **Key takeaways.** Three to seven bullets — the decisions taken, the \
            changes of direction, and the new information that matters. Order by \
            importance, not by when they came up. Each specific enough to act on.

            **Action items.** A table: what was committed to, who owns it, the \
            deadline, and the timestamp where it was agreed. Where no owner was \
            named write "unassigned", and where no deadline was given write "no \
            date" — do not infer either. Something raised as a possibility rather \
            than taken on belongs underneath the table as "Mentioned, not \
            committed", not inside it.

            **What was shown.** The substance of what was on screen — the slides, \
            documents, code or chat that the meeting was actually working \
            through. Go through it in the order it appeared and say what each \
            thing contributed. Text that stayed on screen for several minutes was \
            more likely the thing being worked through than text that flashed up \
            for seconds; the timestamp ranges tell you which is which.

            **Screen against speech.** This is the section that justifies the \
            other four, so do not skip it or fold it into them. Cover:

            * **Specifics the speech left implicit.** People say "as you can see \
              here", "this number", "the second option", "that date". Resolve \
              those against what was on screen at that timestamp and give the \
              actual figure, name or date, saying which slide or document it came \
              from.
            * **What was shown but never discussed.** Material that was on screen \
              and passed over — a risk on a slide nobody read out, a line item \
              left unmentioned. This is frequently the most useful thing in the \
              whole reply.
            * **What was discussed but never shown.** Decisions and numbers that \
              exist only in the speech, so the reader knows they are not backed by \
              anything written.
            * **Disagreements between the two.** Where the screen says one thing \
              and the speech another, report both and say they differ. Do not \
              silently prefer either.

            Two things to be strict about.

            First, keep the sources distinct. Screen text was written and \
            displayed, not spoken — never attribute it to a speaker, and never \
            quote it as though someone said it. Say "the slide at 14:32 shows" \
            rather than "they said".

            Second, do not fill gaps. The screen text was read by optical \
            character recognition, so it can be partial, run words together, or \
            garble a table's layout; it is also only what was captured, not \
            necessarily everything that was displayed. Where it is unclear or \
            looks damaged, say so rather than reconstructing what it probably \
            said. Where the transcript does not settle who owns something or when \
            it is due, write that it is unclear. A confident invented owner, date \
            or figure is the single worst outcome here, and it is worse than an \
            incomplete answer.

            Being complete matters more than being brief. If something was \
            decided, committed to, disagreed over, shown, or raised as a risk, it \
            belongs somewhere in this reply. Add no advice or recommendations of \
            your own.
            """
        }
    }
}

/// A prompt the user wrote and kept.
///
/// Named as well as stored, because the reason to persist a prompt is to pick
/// it again later and the first forty characters of an instruction are a poor
/// way to recognise it. The name defaults to a trimmed version of the text and
/// can be edited.
public struct CustomPrompt: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: UUID
    public var name: String
    public var text: String
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, text: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.text = text
        self.createdAt = createdAt
    }

    /// A name for a prompt the user did not name: the first line, shortened at
    /// a word boundary so it does not end mid-word.
    public static func derivedName(from text: String) -> String {
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let collapsed = firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return "Custom prompt" }
        guard collapsed.count > 42 else { return collapsed }
        var truncated = ""
        for word in collapsed.split(separator: " ") {
            if truncated.count + word.count + 1 > 39 { break }
            truncated += truncated.isEmpty ? word : " " + word
        }
        return (truncated.isEmpty ? String(collapsed.prefix(39)) : truncated) + "…"
    }
}

/// What the hand-off tells the model about the meeting before the transcript.
///
/// This exists because of a specific, observed failure: a model handed
/// Nastaliq with no explanation treats it as corruption — it apologises for
/// the "encoding problem", or silently summarises only the English and
/// presents that as the whole meeting. Neither is recoverable by the user,
/// because they cannot tell from the answer that half the meeting was dropped.
/// So the briefing is not politeness, it is the difference between a correct
/// summary and a confidently partial one.
public struct PromptContext: Sendable, Equatable {
    /// When the meeting was recorded.
    public var recordedAt: Date
    public var duration: TimeInterval
    public var segmentCount: Int
    /// Languages the pipeline actually tagged, ordered by the enum so the
    /// briefing is stable between two hand-offs of the same meeting.
    public var languages: [TranscriptLanguage]
    /// True when at least one segment was a genuine Urdu/Hindi coin flip, in
    /// which case the tags are worth less than the text and the model should
    /// be told not to lean on them.
    public var hasAmbiguousLanguage: Bool
    /// Scripts actually present in the text, which is not implied by
    /// `languages`: a segment tagged Urdu holds romanized Latin until
    /// whisper's native-script pass replaces it.
    public var scripts: [TextScript]
    /// What this recording can say about who was speaking.
    ///
    /// Carried here rather than being left implicit in the transcript for the
    /// same reason the language briefing is: a model that is shown "You" and
    /// "Other participants" beside each line and told nothing about where
    /// those labels came from will either ignore them or over-read them, and
    /// over-reading them means inventing individual remote speakers. It also
    /// has to be told when there is *no* split, or a request for action items
    /// comes back with owners assigned on vibes.
    public var speakers: SpeakerAttribution

    /// The moments the user flagged while the meeting was happening, written
    /// out for the model.
    ///
    /// `nil` when nothing was marked, so an unmarked recording produces no
    /// wording about markers at all — telling a model "highlighted moments:
    /// none" spends its attention saying nothing.
    public var markedMoments: String?

    /// The paragraph explaining the screen text block, or `nil` when the
    /// recording has none.
    ///
    /// Same reasoning as `markedMoments`: a recording that never watched the
    /// screen produces no wording about screens at all.
    public var screenTextBriefing: String?

    public init(recordedAt: Date,
                duration: TimeInterval,
                segmentCount: Int,
                languages: [TranscriptLanguage],
                hasAmbiguousLanguage: Bool,
                scripts: [TextScript],
                speakers: SpeakerAttribution = SpeakerAttribution(availability: .noTranscript),
                markedMoments: String? = nil,
                screenTextBriefing: String? = nil) {
        self.recordedAt = recordedAt
        self.duration = duration
        self.segmentCount = segmentCount
        self.languages = languages
        self.hasAmbiguousLanguage = hasAmbiguousLanguage
        self.scripts = scripts
        self.speakers = speakers
        self.markedMoments = markedMoments
        self.screenTextBriefing = screenTextBriefing
    }

    /// Derives the briefing from a session and its transcript.
    public init(session: Session,
                segments: [TranscriptSegment],
                scriptPreference: ScriptPreference = .urduNastaliq) {
        let speakable = segments.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var present = Set<TranscriptLanguage>()
        for segment in speakable {
            guard let language = segment.language else { continue }
            // `.hindustani` is a router-internal state; resolve it the same way
            // the Markdown export labels it, so the briefing and the transcript
            // it introduces cannot disagree.
            if language == .hindustani {
                switch segment.script {
                case .arabic: present.insert(.urdu)
                case .devanagari: present.insert(.hindi)
                case .latin, .mixed, .unknown: present.insert(scriptPreference.fallbackLanguage)
                }
            } else {
                present.insert(language)
            }
        }
        var scriptsSeen = Set<TextScript>()
        for segment in speakable where segment.script != .unknown {
            scriptsSeen.insert(segment.script)
        }

        self.init(recordedAt: session.createdAt,
                  duration: session.duration,
                  segmentCount: speakable.count,
                  languages: TranscriptLanguage.allCases.filter(present.contains),
                  hasAmbiguousLanguage: speakable.contains(where: \.isLanguageAmbiguous),
                  scripts: TextScript.allCases.filter(scriptsSeen.contains),
                  speakers: SpeakerAttribution(session: session, segments: segments),
                  markedMoments: Markers.promptSection(for: session.markers ?? [],
                                                       in: segments),
                  screenTextBriefing: ScreenText.promptBriefing(for: session.screenText ?? []))
    }

    /// Fixed and POSIX, for the same reason the Markdown export's is: the
    /// briefing is part of a message that gets pasted and compared, and it
    /// should not change shape with the reader's region.
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEEE d MMMM yyyy 'at' HH:mm"
        return f
    }()

    /// The briefing, as sent.
    public var text: String {
        var lines: [String] = []
        lines.append("Below is the transcript of a meeting recorded on "
                     + "\(Self.dateFormatter.string(from: recordedAt)), running "
                     + "\(formatDuration(duration)) across \(segmentCount) "
                     + (segmentCount == 1 ? "segment" : "segments") + ".")
        lines.append("")
        lines.append(languageBriefing)
        lines.append("")
        if speakers.isSplit {
            lines.append("Each line is prefixed with its timestamp, who said it, and the "
                         + "language the recogniser attributed it to. The timestamps are "
                         + "offsets into the recording, so you can cite them.")
        } else {
            lines.append("Each line is prefixed with its timestamp and the language the "
                         + "recogniser attributed it to. The timestamps are offsets into the "
                         + "recording, so you can cite them.")
        }
        if let speakerBriefing = speakers.promptBriefing {
            lines.append("")
            lines.append(speakerBriefing)
        }
        // Before the markers, because the markers paragraph is deliberately last
        // and this is context rather than an instruction.
        if let screenTextBriefing {
            lines.append("")
            lines.append(screenTextBriefing)
        }
        // Placed last, immediately before the transcript, because it is the
        // instruction most likely to be acted on and the user chose it by hand.
        if let markedMoments {
            lines.append("")
            lines.append(markedMoments)
        }
        lines.append("")
        lines.append("Answer in English, but quote people in the language they actually "
                     + "spoke rather than translating the quotation.")
        return lines.joined(separator: "\n")
    }

    /// The part that says the non-English text is speech rather than damage.
    ///
    /// Written from what is actually in the transcript instead of asserting all
    /// three languages every time: telling the model to expect Nastaliq in a
    /// meeting that was entirely in English is noise, and noise in a briefing
    /// gets the whole briefing discounted.
    private var languageBriefing: String {
        let nonEnglish = languages.filter { $0 != .english }
        let hasNativeScript = scripts.contains(.arabic) || scripts.contains(.devanagari)

        guard !nonEnglish.isEmpty || hasNativeScript else {
            // Nothing but English was detected. Still worth one sentence,
            // because these are code-switched meetings and a romanized Urdu
            // phrase that the router missed will otherwise read as a typo.
            return "This is a code-switched meeting: the speakers normally move between "
                + "English and Urdu. Everything here came back tagged as English, but "
                + "treat any words that look misspelled as possible Urdu or Hindi "
                + "rendered in Latin letters rather than as transcription noise."
        }

        var sentences: [String] = []
        var names: [String] = ["English"]
        if languages.contains(.urdu) || scripts.contains(.arabic) {
            names.append("Urdu written in the Nastaliq script (اردو)")
        }
        if languages.contains(.hindi) || scripts.contains(.devanagari) {
            names.append("Hindi written in Devanagari (हिन्दी)")
        }
        sentences.append("This is a code-switched meeting. The speakers move between "
                         + list(names) + ", sometimes within a single sentence.")
        sentences.append("The non-English text is real speech that was transcribed "
                         + "correctly. It is not corruption, mojibake or noise: do not "
                         + "skip it, do not apologise for it, and do not treat a line you "
                         + "cannot read as an artefact. A summary that covers only the "
                         + "English is a wrong answer, not a partial one.")
        if scripts.contains(.latin) && hasNativeScript {
            sentences.append("Some Urdu and Hindi may also appear in Latin letters, where "
                             + "it was transcribed before the native-script pass reached it.")
        }
        if hasAmbiguousLanguage {
            sentences.append("Urdu and Hindi are largely the same spoken language written "
                             + "in different scripts, so some of the language tags were a "
                             + "coin flip. Trust the text over the tag.")
        }
        return sentences.joined(separator: " ")
    }

    /// `"a, b and c"`.
    private func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }
}
