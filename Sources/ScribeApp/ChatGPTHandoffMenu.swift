import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// The "Ask ChatGPT" menu on a session row, beside the Export menu.
///
/// Deliberately the same shape as `SessionExportMenu`: a menu of things that
/// can be done with a finished transcript, in the place the user already looks
/// for them. The difference is that everything in this one leaves the machine,
/// which is why it is the only menu in Scribe with a consent step in front of
/// it.
///
/// Nothing is sent by Scribe. The transcript reaches ChatGPT through the
/// user's own signed-in client — the desktop app over `codex://`, or the
/// browser — and the user presses send themselves. No URL scheme can submit a
/// message on their behalf, and the interface does not imply otherwise.
@MainActor
struct ChatGPTHandoffMenu: View {

    @Environment(RecordingEngine.self) private var engine

    let session: Session
    /// Claude, or whichever way to ChatGPT there is.
    var destination = ChatGPTHandoff.preferredDestination
    /// What Scribe found, for asking what it missed.
    var findings: [String] = []
    private var assistantName: String { destination.assistant }

    /// A hand-off waiting on the consent sheet, or on the user reading what the
    /// fallback is about to do.
    @State private var pending: PendingHandoff?
    @State private var isWritingCustomPrompt = false
    @State private var customPromptText = ""
    @State private var customPromptName = ""
    @State private var failure: String?
    @State private var isPreparing = false

    private var settings: ScribeCore.Settings { engine.settings }

    private var hasTranscript: Bool { !session.transcript.isEmpty }

    /// Whether this recording actually read the screen, at any point and for
    /// any length of time. The screen prompt is offered only then: on a
    /// recording with no slides it would be the combined prompt plus an
    /// invitation to describe some.
    private var hasScreenText: Bool {
        session.screenText?.contains {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? false
    }

    var body: some View {
        Menu("Ask \(assistantName)") {
            Section {
                if !findings.isEmpty {
                    Button { begin(.secondOpinion(findings)) } label: { Label("What Was Missed?", systemImage: "questionmark.text.page") }
                        .help("Sends the list of findings with the transcript, and asks what is missing or wrong")
                }
                ForEach(PromptKind.offered(hasScreenText: hasScreenText), id: \.self) { kind in
                    Button {
                        begin(HandoffPrompt(kind))
                    } label: {
                        Label(kind.title, systemImage: kind.symbolName)
                    }
                    .help(kind.subtitle)
                }
            }

            Section {
                Button("Custom Prompt…") {
                    customPromptText = ""
                    customPromptName = ""
                    isWritingCustomPrompt = true
                }
                .help("Write your own instruction, and keep it for next time")
            }

            if !settings.customPrompts.isEmpty {
                Section("Saved Prompts") {
                    // Newest last, matching the order they were added, so the
                    // menu does not reshuffle between openings.
                    ForEach(settings.customPrompts) { prompt in
                        Button(prompt.name) { begin(HandoffPrompt(prompt)) }
                            .help(prompt.text)
                    }
                    Divider()
                    Button("Manage Saved Prompts…") { openHandoffSettings() }
                }
            }

            Section {
                // Said here rather than only in Settings: this is the moment
                // the user is deciding, and the destination changes what
                // happens next.
                Text(destinationNote)
            }
        }
        .disabled(!hasTranscript || !settings.chatGPTHandoffEnabled || isPreparing)
        .fixedSize()
        .help(menuHelp)
        .sheet(item: $pending) { handoff in
            HandoffConfirmationSheet(pending: handoff,
                                     settings: settings,
                                     onCancel: { pending = nil },
                                     onProceed: { acknowledge in
                                         if acknowledge { if destination == .claudeApp { settings.claudePrivacyAcknowledged = true } else { settings.chatGPTPrivacyAcknowledged = true } }
                                         let plan = handoff.plan
                                         pending = nil
                                         run(plan)
                                     })
        }
        .sheet(isPresented: $isWritingCustomPrompt) {
            CustomPromptSheet(text: $customPromptText,
                              name: $customPromptName,
                              onCancel: { isWritingCustomPrompt = false },
                              onUse: { save in
                                  let text = customPromptText
                                      .trimmingCharacters(in: .whitespacesAndNewlines)
                                  guard !text.isEmpty else { return }
                                  isWritingCustomPrompt = false
                                  let prompt: HandoffPrompt
                                  if save, let stored = settings.saveCustomPrompt(
                                      text, name: customPromptName) {
                                      prompt = HandoffPrompt(stored)
                                  } else {
                                      prompt = HandoffPrompt(
                                          title: customPromptName.isEmpty
                                              ? CustomPrompt.derivedName(from: text)
                                              : customPromptName,
                                          instruction: text)
                                  }
                                  begin(prompt)
                              })
        }
        .alert("Could Not Open \(assistantName)", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private var menuHelp: String {
        if !settings.chatGPTHandoffEnabled {
            return "The ChatGPT hand-off is switched off in Settings."
        }
        if !hasTranscript {
            return "Transcribe this recording first."
        }
        return "Open ChatGPT with this transcript and a prompt. The transcript "
            + "leaves your Mac; the audio never does."
    }

    private var destinationNote: String {
        switch destination {
        case .desktopApp: "Opens the ChatGPT app"
        case .web: "Opens chatgpt.com — the ChatGPT app is not installed"
        case .shareSheet: "Opens the share sheet"
        case .claudeApp: "Opens the Claude app"
        }
    }

    // MARK: Flow

    /// Builds the plan, then either asks for consent, warns about a fallback,
    /// or just does it.
    private func begin(_ prompt: HandoffPrompt) {
        guard settings.chatGPTHandoffEnabled, hasTranscript else { return }
        isPreparing = true

        let destination = destination
        let handoff = ChatGPTHandoff(scriptPreference: settings.scriptPreference,
                                     webQueryKey: settings.chatGPTWebQueryKey)
        let session = session
        let needsConsent = !(destination == .claudeApp ? settings.claudePrivacyAcknowledged : settings.chatGPTPrivacyAcknowledged)

        Task {
            // Off the main actor: rendering the Markdown for a two-hour meeting
            // is thousands of segments of string building, and doing it here
            // would stall the window at the moment the user clicked.
            let plan = await Task.detached(priority: .userInitiated) {
                handoff.plan(prompt: prompt,
                             session: session,
                             segments: session.transcript,
                             destination: destination)
            }.value

            isPreparing = false
            // The consent sheet comes first, always. A fallback plan also stops
            // here, because "your transcript is on the clipboard, paste it at
            // the marker" is not something to discover after the fact with
            // ChatGPT already in front of the window.
            if needsConsent || !plan.isInline {
                pending = PendingHandoff(plan: plan,
                                         promptTitle: prompt.title,
                                         requiresConsent: needsConsent)
            } else {
                run(plan)
            }
        }
    }

    private func run(_ plan: HandoffPlan) {
        if let error = ChatGPTHandoffRunner.perform(plan) { failure = error }
    }

    /// Opens the Settings window, where the ChatGPT tab holds the rename and
    /// delete affordances.
    private func openHandoffSettings() {
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
}

// MARK: - Pending

/// A plan waiting on the user, with what the sheet needs to describe it.
struct PendingHandoff: Identifiable {
    let id = UUID()
    let plan: HandoffPlan
    let promptTitle: String
    /// True the first time, when the sheet has to explain the privacy change
    /// rather than only the mechanics.
    let requiresConsent: Bool
}

// MARK: - Confirmation

/// The one-time privacy confirmation, and the standing explanation of a
/// fallback.
///
/// Both live in one sheet because on a first hand-off of a long transcript the
/// user needs both, and two sheets in a row is worse than one that says two
/// things.
@MainActor
struct HandoffConfirmationSheet: View {

    let pending: PendingHandoff
    let settings: ScribeCore.Settings
    let onCancel: () -> Void
    /// `true` when the user asked not to be asked again.
    let onProceed: (Bool) -> Void

    @State private var dontAskAgain = false

    private var plan: HandoffPlan { pending.plan }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if pending.requiresConsent { privacyBody }
                    mechanics
                }
                .padding(20)
            }
            Divider()
            footer
        }
        .frame(width: 480).background(Palette.ground)
        .frame(maxHeight: 560)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: pending.requiresConsent
                  ? "hand.raised.fill" : "arrow.up.forward.app.fill")
                .font(.sized(.title))
                .foregroundStyle(Palette.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text(pending.requiresConsent
                     ? "This sends your transcript to \(pending.plan.destination.assistant == "Claude" ? "Anthropic" : "OpenAI")"
                     : "Ready to hand off")
                    .font(.sized(.headline))
                Text(pending.promptTitle)
                    .font(.sized(.subheadline))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(20)
    }

    /// Said plainly, and only once, but not softened.
    ///
    /// Scribe has been entirely local until this feature existed: no recording
    /// and no transcript has ever left the machine. That is a property the user
    /// chose the app for, so changing it is not a detail to put in a settings
    /// footnote — it gets a sheet, before the first hand-off, with the option
    /// to never see it again and a pointer to the switch that removes the
    /// feature.
    private var privacyBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            let name = pending.plan.destination.assistant, company = name == "Claude" ? "Anthropic" : "OpenAI"
            Text("Everything Scribe does by itself stays on this Mac. This does not.")
            Text("The words of this meeting will be sent to \(company) through your own \(name) account, under their terms and your account’s own privacy settings.").fontWeight(.medium)
            VStack(alignment: .leading, spacing: 6) {
                bullet("The sound is never sent, only the words.")
                bullet("Nothing goes until you press send in \(name) yourself.")
                bullet("Scribe connects to nothing. It opens \(name) with the message already written.")
                bullet("You can switch this off in Settings.")
            }
            .padding(.leading, 2)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("•").foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.sized(.callout))
    }

    /// What is about to happen, in the words of the plan itself, so a fallback
    /// explains itself at the moment it happens rather than afterwards.
    private var mechanics: some View {
        VStack(alignment: .leading, spacing: 8) {
            if pending.requiresConsent {
                Divider().padding(.vertical, 2)
            }
            Label {
                Text(plan.explanation)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: plan.isInline ? "checkmark.circle" : "doc.on.clipboard")
            }
            .font(.sized(.callout))

            Text(detail)
                .font(.sized(.caption))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var detail: String {
        let transcript = "Transcript: \(plan.transcriptLength.formatted()) characters"
        switch plan.destination {
        case .desktopApp:
            return transcript + " · going to the ChatGPT app"
        case .web:
            return transcript + " · going to chatgpt.com in your browser, because the "
                + "ChatGPT app is not installed"
        case .shareSheet:
            return transcript + " · going to the share sheet"
        case .claudeApp:
            return transcript + " · going to the Claude app"
        }
    }

    private var footer: some View {
        HStack {
            if pending.requiresConsent {
                Toggle("Don't ask again", isOn: $dontAskAgain)
                    .toggleStyle(.checkbox)
            }
            Spacer()
            Button("Cancel", role: .cancel) { onCancel() }
                .keyboardShortcut(.cancelAction)
            Button(plan.isInline ? "Open \(plan.destination.assistant)" : "Copy and Open \(plan.destination.assistant)") {
                onProceed(dontAskAgain)
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.ink)
        }
        .padding(16)
    }
}

// MARK: - Custom prompt

/// Write an instruction, optionally keep it.
@MainActor
struct CustomPromptSheet: View {

    @Binding var text: String
    @Binding var name: String
    let onCancel: () -> Void
    /// `true` when the user asked to keep the prompt for next time.
    let onUse: (Bool) -> Void

    @State private var save = true

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Custom Prompt")
                .font(.sized(.headline))
            Text("What should ChatGPT do with this transcript? The meeting's date, "
                 + "length and languages are added for you, along with the transcript "
                 + "itself — so this is only the instruction.")
                .font(.sized(.caption))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextEditor(text: $text)
                .font(.sized(.body))
                .frame(height: 130)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("e.g. List every technical decision and the reason given for it.")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.3))
                }

            Toggle("Keep this prompt for next time", isOn: $save)
            if save {
                TextField("Name", text: $name,
                          prompt: Text(trimmed.isEmpty
                                       ? "Name"
                                       : CustomPrompt.derivedName(from: trimmed)))
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Continue") { onUse(save) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.ink)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460).background(Palette.ground)
    }
}

// MARK: - Performing

/// Executes a `HandoffPlan` on macOS.
///
/// Split from the menu so the sessions list and the transcript view perform a
/// hand-off the same way, and kept free of any state so it can be called from
/// either.
@MainActor
enum ChatGPTHandoffRunner {

    /// Performs the plan, returning a message to show the user on failure.
    static func perform(_ plan: HandoffPlan) -> String? {
        switch plan.route {
        case .open(let url):
            return open(url, destination: plan.destination)

        case .clipboardThenOpen(let url, let clipboard, _):
            // Clipboard first. If opening fails the user still has the
            // transcript and can paste it wherever they like, which is a
            // better failure than an empty clipboard and an error.
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(clipboard, forType: .string)
            return open(url, destination: plan.destination)

        case .shareText, .shareFile:
            // The share sheet is the iOS route; a Mac hand-off is a URL.
            return "This hand-off is meant for the share sheet, which this "
                + "window does not use."
        }
    }

    /// Opens the URL, falling back to the browser if the desktop app was
    /// expected and did not take it.
    ///
    /// The availability check happens before planning, but an app can be
    /// uninstalled between then and here, and `NSWorkspace.open` returning
    /// false is the only signal that the scheme went nowhere.
    private static func open(_ url: URL, destination: HandoffDestination) -> String? {
        if NSWorkspace.shared.open(url) { return nil }

        if destination == .claudeApp { return "The Claude app did not open. Check that it is installed, and try again." }
        guard destination == .desktopApp else {
            return "macOS would not open \(url.scheme ?? "the link"). Check that you "
                + "have a browser set as the default."
        }
        // Re-encode the same message for the browser rather than reusing the
        // codex:// URL, whose query the browser would not understand.
        let message = url.query(percentEncoded: false)?
            .replacingOccurrences(of: "prompt=", with: "", options: .anchored) ?? ""
        if let webURL = ChatGPTHandoff.url(destination: .web, message: message),
           webURL.absoluteString.count <= ChatGPTHandoff.webInlineLimit,
           NSWorkspace.shared.open(webURL) {
            return nil
        }
        if NSWorkspace.shared.open(ChatGPTHandoff.bareURL(destination: .web)) {
            return "The ChatGPT app did not open, so chatgpt.com was opened instead — "
                + "but the message was too long for a browser link. It is on your "
                + "clipboard if you chose an action that copied it."
        }
        return "Neither the ChatGPT app nor a browser would open."
    }
}

// MARK: - Sheet plumbing

private extension View {
    /// `sheet(item:)`, which SwiftUI spells `sheet(item:onDismiss:content:)`
    /// only for `Identifiable` bindings — wrapped here so the call site reads
    /// as the intent rather than as an optional dance.
    func sheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(isPresented: Binding(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )) {
            if let value = item.wrappedValue { content(value) }
        }
    }
}
