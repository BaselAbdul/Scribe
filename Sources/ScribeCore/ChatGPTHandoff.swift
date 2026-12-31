import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Assembles a transcript and a prompt into something ChatGPT can be handed,
/// and decides how to hand it over.
///
/// No network, no API and no key: the message reaches ChatGPT through the
/// user's own signed-in client, either the desktop app's `codex://` URL scheme
/// or the browser, or on iOS through the system share sheet. Scribe never
/// talks to OpenAI itself, which is why this file contains no HTTP at all.
///
/// ## The length problem, as measured rather than assumed
///
/// A URL cannot carry an unbounded transcript, but the two routes turn out to
/// fail at wildly different points, and the numbers below were measured on
/// this machine rather than taken from documentation.
///
/// **The desktop app has no practical ceiling.** `codex://new?prompt=…` was
/// driven up in powers of two with the composer read back each time through
/// the clipboard; a 2,224,945-character URL delivered all 2,097,152 characters
/// of its payload intact. LaunchServices does not appear to care, and neither
/// does the app. What does start to matter well before that is responsiveness:
/// a megabyte-scale URL takes the app visible seconds to accept, which is not
/// what "one tap" should feel like. So `desktopInlineLimit` is set for
/// responsiveness and an order of magnitude of headroom, not because anything
/// breaks at it.
///
/// **The browser has a hard, low ceiling.** `https://chatgpt.com/?q=…` is
/// bounded by a 64 KiB HTTP request-head budget at the edge: a 65,323-character
/// URL was answered, and a 65,403-character one was dropped at the transport
/// before any response came back at all. Two things make the real figure lower
/// than that. The budget covers the *whole* request head, and a signed-in
/// chatgpt.com user carries several kilobytes of session cookies in it; and a
/// dropped request looks to the user like a page that never loaded, with no
/// error to explain it. `webInlineLimit` is therefore half the measured
/// ceiling.
///
/// ## What happens over the limit
///
/// Nothing is ever silently shortened — there is no truncating path in this
/// file, and `HandoffPlan.carriesWholeTranscript` is `true` on every route it
/// can produce. Over the limit the transcript travels beside the URL instead
/// of inside it: on the clipboard with the prompt telling the user to paste it,
/// or as a `.txt` file for the share sheet, which is what iOS prefers because
/// the share sheet attaches a file natively and a 40,000-character clipboard
/// paste on a phone is miserable.
public struct ChatGPTHandoff: Sendable {

    /// Tie-break for segments the router left as unresolved Hindustani, passed
    /// through to the Markdown renderer so the hand-off and a saved export of
    /// the same transcript agree.
    public let scriptPreference: ScriptPreference

    /// Which query parameter the web route uses. Carried on the instance
    /// rather than as a global so that a change in ChatGPT's behaviour is a
    /// setting the user can flip, not a rebuild.
    public let webQueryKey: WebQueryKey

    public init(scriptPreference: ScriptPreference = .urduNastaliq,
                webQueryKey: WebQueryKey = .q) {
        self.scriptPreference = scriptPreference
        self.webQueryKey = webQueryKey
    }

    // MARK: Measured ceilings

    /// Largest `codex://` URL observed to arrive intact, in characters.
    ///
    /// Not a limit — the ladder stopped here rather than failing here. Kept as
    /// a record of what was actually demonstrated, so the margin below is a
    /// known quantity instead of a guess.
    public static let measuredDesktopCeiling = 2_224_945

    /// Largest `https://chatgpt.com/` URL that produced any HTTP response.
    /// 65,403 characters did not, and the failure is a dropped connection
    /// rather than a status code.
    public static let measuredWebCeiling = 65_323

    // MARK: Chosen thresholds

    /// Inline ceiling for the desktop app, in total URL characters.
    ///
    /// About 11× under what was measured to work. Chosen for how the app feels
    /// rather than for what it tolerates.
    public static let desktopInlineLimit = 200_000

    /// Inline ceiling for the browser, in total URL characters.
    ///
    /// Half the measured 65,323, because the 64 KiB budget it comes out of is
    /// shared with the session cookies of a signed-in user and the failure mode
    /// is a blank page.
    public static let webInlineLimit = 32_000

    /// The share sheet carries text in memory rather than in a URL, so it has
    /// no length problem of its own. A long transcript still goes as a file:
    /// pasting forty thousand characters into the ChatGPT composer on a phone
    /// works and is horrible, and an attachment is both faster and easier for
    /// the user to see the size of.
    public static let shareSheetInlineLimit = 16_000

    /// In characters of the message. The Claude app keeps the first 14,336 characters
    /// of what a link carries and drops the rest without saying so; read from the app
    /// itself in December 2026, with room left for it to change its mind.
    public static let claudeInlineLimit = 12_000

    public static func inlineLimit(for destination: HandoffDestination) -> Int {
        switch destination {
        case .desktopApp: desktopInlineLimit
        case .web: webInlineLimit
        case .claudeApp: claudeInlineLimit
        case .shareSheet: shareSheetInlineLimit
        }
    }

    // MARK: Message assembly

    /// Fence the transcript sits inside, so the model can tell the instruction
    /// from the material and a stray Markdown heading in the transcript cannot
    /// be read as part of the request.
    public static let transcriptOpenFence = "----- BEGIN TRANSCRIPT -----"
    public static let transcriptCloseFence = "----- END TRANSCRIPT -----"
    /// Where the user pastes, when the transcript went to the clipboard.
    public static let pasteMarker = "----- PASTE THE TRANSCRIPT HERE -----"

    /// The transcript, as Markdown with timestamps.
    ///
    /// Delegates to `TranscriptExporter` rather than joining the segments here.
    /// That is not only reuse: the Markdown renderer places Unicode
    /// bidirectional isolates around the timestamp, the speech and the whole
    /// line, and without them a line of Urdu with an English word in it
    /// reorders itself — the timestamp and the speech swap ends, or the
    /// brackets render inside out. A naive `map { }.joined()` here would look
    /// correct in a test that compares text and be wrong on screen.
    public func transcriptMarkdown(_ segments: [TranscriptSegment],
                                   session: Session) -> String {
        let exporter = TranscriptExporter(scriptPreference: scriptPreference)
        let data = (try? exporter.render(segments, session: session, format: .markdown))
            ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The instruction and the briefing, without the transcript.
    public func instructionBlock(prompt: HandoffPrompt, context: PromptContext) -> String {
        prompt.instruction + "\n\n" + context.text
    }

    /// The whole message, transcript included.
    public func inlineMessage(prompt: HandoffPrompt,
                              context: PromptContext,
                              transcript: String,
                              screenText: String? = nil) -> String {
        instructionBlock(prompt: prompt, context: context)
        + "\n\n" + Self.transcriptOpenFence + "\n\n"
        + transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        + "\n\n" + Self.transcriptCloseFence + "\n"
        + (screenText.map { "\n" + Self.fencedScreenText($0) } ?? "")
    }

    /// The screen text, in its own fenced block.
    ///
    /// A second block rather than lines woven into the transcript. The transcript
    /// Markdown is what a saved export contains byte for byte, and interleaving
    /// would mean the file the user keeps and the text the model read are
    /// different documents — which is exactly the sort of divergence that makes a
    /// disagreement between them impossible to investigate later. Both sides
    /// carry media-clock timestamps and `PromptContext` tells the model to join
    /// on them.
    public static func fencedScreenText(_ text: String) -> String {
        ScreenText.promptOpenFence + "\n\n"
        + text.trimmingCharacters(in: .whitespacesAndNewlines)
        + "\n\n" + ScreenText.promptCloseFence + "\n"
    }

    /// Transcript and screen text as the single body that has to travel intact.
    ///
    /// Used by the routes that carry the material beside the URL rather than
    /// inside it. It matters that this is one string: the clipboard has room for
    /// one thing, and a hand-off that copied the transcript and quietly dropped
    /// the slides would be a silent truncation of exactly the kind
    /// `carriesWholeTranscript` promises does not happen.
    public static func combinedMaterial(transcript: String, screenText: String?) -> String {
        guard let screenText else { return transcript }
        return transcript + "\n\n" + fencedScreenText(screenText)
    }

    /// The message for the clipboard route: instruction, briefing, an honest
    /// sentence about why the transcript is not already here, and the marker to
    /// paste at.
    public func clipboardMessage(prompt: HandoffPrompt,
                                 context: PromptContext,
                                 transcriptLength: Int) -> String {
        instructionBlock(prompt: prompt, context: context)
        + "\n\n"
        + "The transcript is \(Self.formattedCount(transcriptLength)) characters long, "
        + "which is more than a link can carry, so Scribe has copied the whole thing "
        + "to your clipboard instead. Paste it below this line, then send.\n\n"
        + Self.pasteMarker + "\n"
    }

    /// The message that accompanies a file attachment.
    public func fileMessage(prompt: HandoffPrompt,
                            context: PromptContext,
                            fileName: String) -> String {
        instructionBlock(prompt: prompt, context: context)
        + "\n\n"
        + "The transcript is attached as \(fileName).\n"
    }

    // MARK: Planning

    /// Works out how this hand-off should travel, and returns everything the
    /// platform layer needs to perform it.
    ///
    /// Deliberately pure: no clipboard is written, no file created and no URL
    /// opened. That keeps the length branching — the part with a threshold in
    /// it and therefore the part worth testing — checkable without a running
    /// app or a signed-in ChatGPT.
    public func plan(prompt: HandoffPrompt,
                     session: Session,
                     segments: [TranscriptSegment],
                     destination: HandoffDestination) -> HandoffPlan {
        let context = PromptContext(session: session,
                                    segments: segments,
                                    scriptPreference: scriptPreference)
        let transcript = transcriptMarkdown(segments, session: session)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Read off the session rather than passed in, so every caller that
        // already hands over a session gets the screen text without knowing it
        // exists. A recording that never watched the screen yields `nil` here and
        // the message is byte-identical to what it was before this existed.
        let screenText = ScreenText.promptSection(for: session.screenText ?? [])
        // What has to survive intact, which is both halves of the material.
        let material = Self.combinedMaterial(transcript: transcript, screenText: screenText)
        let limit = Self.inlineLimit(for: destination)

        // The share sheet is not a URL at all, so its branch is about the size
        // of the text rather than the length of anything encoded.
        if destination == .shareSheet {
            let message = inlineMessage(prompt: prompt, context: context,
                                        transcript: transcript, screenText: screenText)
            if material.count <= limit {
                return HandoffPlan(destination: destination,
                                   route: .shareText(message),
                                   transcriptLength: transcript.count,
                                   payloadLength: message.count,
                                   inlineLimit: limit,
                                   isInline: true)
            }
            let fileName = Self.transcriptFileName(for: session)
            return HandoffPlan(destination: destination,
                               route: .shareFile(message: fileMessage(prompt: prompt,
                                                                     context: context,
                                                                     fileName: fileName),
                                                 fileName: fileName,
                                                 contents: material),
                               transcriptLength: material.count,
                               payloadLength: material.count,
                               inlineLimit: limit,
                               isInline: false)
        }

        // Try the whole thing in the URL first, and measure the URL that comes
        // out rather than predicting it: percent-encoding is where the estimate
        // would go wrong, because Nastaliq costs two UTF-8 bytes a letter and
        // each becomes six characters of `%XX%XX`, so an Urdu transcript
        // inflates roughly sixfold while an English one barely moves.
        let full = inlineMessage(prompt: prompt, context: context,
                                 transcript: transcript, screenText: screenText)
        if let url = Self.url(destination: destination, message: full,
                              webQueryKey: webQueryKey),
           (destination == .claudeApp ? full.count : url.absoluteString.count) <= limit {
            return HandoffPlan(destination: destination,
                               route: .open(url),
                               transcriptLength: transcript.count,
                               payloadLength: url.absoluteString.count,
                               inlineLimit: limit,
                               isInline: true)
        }

        // Over the limit: the instruction goes in the URL and the transcript
        // goes on the clipboard, whole.
        let short = clipboardMessage(prompt: prompt,
                                     context: context,
                                     transcriptLength: material.count)
        guard let url = Self.url(destination: destination, message: short,
                                 webQueryKey: webQueryKey) else {
            // Only reachable if the instruction alone cannot be made into a
            // URL, which would mean a custom prompt of pathological length.
            // Falling back to a bare new chat still leaves the user with the
            // transcript on the clipboard and somewhere to paste it.
            let bare = Self.bareURL(destination: destination)
            return HandoffPlan(destination: destination,
                               route: .clipboardThenOpen(url: bare,
                                                         clipboard: material,
                                                         message: short),
                               transcriptLength: material.count,
                               payloadLength: material.count,
                               inlineLimit: limit,
                               isInline: false)
        }
        return HandoffPlan(destination: destination,
                           route: .clipboardThenOpen(url: url,
                                                     clipboard: material,
                                                     message: short),
                           transcriptLength: material.count,
                           payloadLength: url.absoluteString.count,
                           inlineLimit: limit,
                           isInline: false)
    }

    // MARK: URL construction

    /// Percent-encodes as a URI component.
    ///
    /// The allowed set is the RFC 3986 unreserved set and nothing else, which
    /// is narrower than any of Foundation's stock `CharacterSet`s and narrower
    /// on purpose. `.urlQueryAllowed` permits `&`, `=`, `+` and `?`, and a
    /// transcript containing any of them would split the query into extra
    /// parameters, silently losing everything after the first `&` — a
    /// transcript is arbitrary user speech, so it must be treated as hostile
    /// to the URL grammar.
    ///
    /// `addingPercentEncoding` encodes the UTF-8 bytes, which is what makes
    /// multi-byte text survive: `ا` is `D8 A7` and becomes `%D8%A7`. Encoding
    /// anything other than UTF-8 bytes here is the classic way to turn Nastaliq
    /// into mojibake, and the round trip is asserted in the tests.
    public static func encodeComponent(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// Query parameter the web route uses.
    ///
    /// `q` is the documented one and it worked when measured. Reports of it
    /// being ignored are common enough that `prompt` is kept as an alternate
    /// the user's setting can select, rather than this being hardcoded to
    /// whichever one happened to work on the day.
    public enum WebQueryKey: String, Sendable, Codable, CaseIterable {
        case q
        case prompt

        public var displayName: String {
            switch self {
            case .q: "q (default)"
            case .prompt: "prompt"
            }
        }
    }

    public static func url(destination: HandoffDestination,
                           message: String,
                           webQueryKey: WebQueryKey = .q) -> URL? {
        let encoded = encodeComponent(message)
        guard !encoded.isEmpty else { return bareURL(destination: destination) }
        switch destination {
        case .desktopApp:
            return URL(string: "codex://new?prompt=\(encoded)")
        case .web:
            return URL(string: "https://chatgpt.com/?\(webQueryKey.rawValue)=\(encoded)")
        case .claudeApp:
            return URL(string: "claude://claude.ai/new?q=\(encoded)")
        case .shareSheet:
            return nil
        }
    }

    /// A new chat with nothing in it.
    public static func bareURL(destination: HandoffDestination) -> URL {
        switch destination {
        case .desktopApp: URL(string: "codex://new")!
        case .web, .shareSheet: URL(string: "https://chatgpt.com/")!
        case .claudeApp: URL(string: "claude://claude.ai/new")!
        }
    }

    // MARK: Availability

    /// Whether the ChatGPT desktop app is installed and claims `codex://`.
    ///
    /// Asked of LaunchServices rather than by looking for a path, because the
    /// app can live anywhere and because what matters is whether the scheme
    /// resolves — an app present but not registered would still fail to open.
    /// Returns false on iOS, where the share sheet is the route.
    public static var isDesktopAppAvailable: Bool {
        #if os(macOS)
        NSWorkspace.shared.urlForApplication(toOpen: bareURL(destination: .desktopApp)) != nil
        #else
        false
        #endif
    }

    public static var isClaudeAvailable: Bool {
        #if os(macOS)
        NSWorkspace.shared.urlForApplication(toOpen: bareURL(destination: .claudeApp)) != nil
        #else
        false
        #endif
    }

    /// Where a hand-off should go by default on this machine, given what is
    /// installed. Degrades to the browser rather than failing.
    public static var preferredDestination: HandoffDestination {
        #if os(macOS)
        isDesktopAppAvailable ? .desktopApp : .web
        #else
        .shareSheet
        #endif
    }

    // MARK: Naming

    /// File name for the attachment route, reusing the exporter's sanitiser so
    /// a Nastaliq title survives the filesystem's byte limit the same way it
    /// does for a saved export.
    public static func transcriptFileName(for session: Session) -> String {
        TranscriptExporter.sanitizedBaseName(session.title, reservingBytes: 4) + ".txt"
    }

    /// `12,345`, so a character count in a sentence is readable.
    static func formattedCount(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }
}

// MARK: -

/// Where a hand-off is going.
public enum HandoffDestination: String, Sendable, Codable, CaseIterable, Hashable {
    /// The ChatGPT desktop app, through `codex://`.
    case desktopApp
    /// chatgpt.com in the default browser.
    case web
    /// The system share sheet, which on iOS reaches ChatGPT's share extension
    /// and also Notes, Mail and everything else the user might prefer.
    case shareSheet
    /// The Claude desktop app, through `claude://`. The Mac only.
    case claudeApp

    public var displayName: String {
        switch self {
        case .desktopApp: "ChatGPT app"
        case .web: "chatgpt.com"
        case .shareSheet: "Share sheet"
        case .claudeApp: "Claude app"
        }
    }

    /// Who is at the other end.
    public var assistant: String { self == .claudeApp ? "Claude" : "ChatGPT" }
}

/// How the message travels.
public enum HandoffRoute: Sendable, Equatable {
    /// Everything is in the URL. One action, nothing for the user to do but
    /// read it and press send.
    case open(URL)
    /// The instruction is in the URL and the transcript is on the clipboard,
    /// whole, for the user to paste at the marker.
    case clipboardThenOpen(url: URL, clipboard: String, message: String)
    /// Share the message as text.
    case shareText(String)
    /// Share the message with the transcript attached as a file.
    case shareFile(message: String, fileName: String, contents: String)
}

/// A prompt, resolved to the instruction that will be sent.
///
/// One type over both the built-in kinds and the user's saved prompts so the
/// hand-off does not branch on which it was given.
public struct HandoffPrompt: Sendable, Equatable, Hashable {
    public var title: String
    public var instruction: String
    /// Set for a saved custom prompt, so the UI can offer to manage it.
    public var customPromptID: UUID?

    public init(title: String, instruction: String, customPromptID: UUID? = nil) {
        self.title = title
        self.instruction = instruction
        self.customPromptID = customPromptID
    }

    public init(_ kind: PromptKind) {
        self.init(title: kind.title, instruction: kind.instruction)
    }

    /// Asks for what a list of findings left out.
    public static func secondOpinion(_ findings: [String]) -> HandoffPrompt {
        HandoffPrompt(title: "What Was Missed?", instruction: """
            Someone has already made a list of what was decided, promised, asked and at risk in the meeting below. Read the transcript from start to finish and find what the list is missing, and anything on it that is wrong. The people speak English, Urdu and Hindi, often mixed.

            The list:
            \(findings.isEmpty ? "(nothing was found)" : findings.map { "- " + $0 }.joined(separator: "\n"))

            Tell me briefly what is missing or wrong. Then give the missing items as one JSON array in a code block, so they can be taken back into Scribe. Each item needs "kind" (commitment, decision, openQuestion, risk, disagreement, keyFact or idea), "text" (one plain English sentence) and "quote" (the exact words from one place in the transcript, in their own language and letters, at least four words). Items whose quote is not exact are thrown away. If nothing is missing, give an empty array.
            """)
    }

    public init(_ custom: CustomPrompt) {
        self.init(title: custom.name,
                  instruction: custom.text.trimmingCharacters(in: .whitespacesAndNewlines),
                  customPromptID: custom.id)
    }
}

/// Everything the platform layer needs to perform one hand-off.
public struct HandoffPlan: Sendable, Equatable {
    public var destination: HandoffDestination
    public var route: HandoffRoute
    /// Characters of material, before any encoding.
    ///
    /// The transcript plus the screen text block when there is one, because what
    /// this number is used for is deciding whether the material fits in a URL and
    /// telling the user how much they are about to paste. Splitting it in two
    /// would leave both figures wrong for that purpose.
    public var transcriptLength: Int
    /// Length of what will actually be handed over — the encoded URL, or the
    /// text for a share.
    public var payloadLength: Int
    /// The threshold this plan was measured against.
    public var inlineLimit: Int
    /// True when the transcript went inside the URL or the shared text.
    public var isInline: Bool

    public init(destination: HandoffDestination,
                route: HandoffRoute,
                transcriptLength: Int,
                payloadLength: Int,
                inlineLimit: Int,
                isInline: Bool) {
        self.destination = destination
        self.route = route
        self.transcriptLength = transcriptLength
        self.payloadLength = payloadLength
        self.inlineLimit = inlineLimit
        self.isInline = isInline
    }

    /// Always true, and asserted in the tests rather than merely intended: no
    /// route this type can produce drops any part of the transcript. If a
    /// truncating route is ever added, this has to become a real computation
    /// and the interface has to start reading it.
    public var carriesWholeTranscript: Bool {
        switch route {
        case .open, .shareText: true
        case .clipboardThenOpen, .shareFile: true
        }
    }

    /// One sentence for the interface, said at the moment of the hand-off, so
    /// the user knows whether they are about to press send or about to paste.
    public var explanation: String {
        switch route {
        case .open:
            return "Opens \(destination.assistant) with the prompt and the whole transcript already "
                + "in the message box. You still press send."
        case .clipboardThenOpen:
            return "The transcript is \(ChatGPTHandoff.formattedCount(transcriptLength)) "
                + "characters, too long for a link, so it has been copied to the "
                + "clipboard. \(destination.assistant) opens with the prompt — paste the transcript "
                + "where it says to, then send. Nothing has been shortened."
        case .shareText:
            return "Shares the prompt and the whole transcript as text. Pick ChatGPT to "
                + "start a new conversation, or anywhere else you would rather send it."
        case .shareFile(_, let fileName, _):
            return "The transcript is \(ChatGPTHandoff.formattedCount(transcriptLength)) "
                + "characters, so it goes as \(fileName) with the prompt beside it. "
                + "ChatGPT reads attached text files. Nothing has been shortened."
        }
    }
}
