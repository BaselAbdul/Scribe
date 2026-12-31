import ScribeCore
import ScribeUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The ChatGPT hand-off on a recording's screen.
///
/// Everything goes through the system share sheet rather than through a
/// ChatGPT-specific URL. That is a deliberate choice and not a limitation: the
/// ChatGPT app registers a share extension, so a shared string or file reaches
/// it and opens a new conversation, and routing through the share sheet means
/// the same button also works for Notes, Mail, Messages, or whatever the user
/// would rather do with a transcript. Hardcoding one destination would take
/// that away for no gain.
///
/// A long transcript goes as a `.txt` attachment rather than as inline text.
/// The share sheet carries a file natively, ChatGPT reads attached text files,
/// and pasting forty thousand characters into a composer on a phone is
/// miserable. Nothing is ever shortened either way.
struct ChatGPTHandoffSection: View {

    let session: Session

    @Environment(Settings.self) private var settings
    /// The flow and every sheet it puts up live in `HandoffPresenter`, one per
    /// app. This view is now the buttons and nothing else, so that a hand-off
    /// started here and one started from the record screen cannot both try to
    /// present at the same time.
    @Environment(HandoffPresenter.self) private var presenter

    private var hasTranscript: Bool { !session.transcript.isEmpty }

    var body: some View {
        Section {
            if !settings.chatGPTHandoffEnabled {
                Text("Switched off in Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if !hasTranscript {
                Text("Transcribe this recording first.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(HandoffPresenter.offeredKinds(
                    hasScreenText: HandoffPresenter.hasScreenText(session)), id: \.self) { kind in
                    Button {
                        presenter.begin(HandoffPrompt(kind), for: session)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(kind.title)
                                Text(kind.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: kind.symbolName)
                        }
                    }
                    .disabled(presenter.isPreparing)
                }

                if !settings.customPrompts.isEmpty {
                    Menu {
                        ForEach(settings.customPrompts) { prompt in
                            Button(prompt.name) {
                                presenter.begin(HandoffPrompt(prompt), for: session)
                            }
                        }
                    } label: {
                        Label("Saved Prompts", systemImage: "bookmark")
                    }
                    .disabled(presenter.isPreparing)
                }

                Button {
                    presenter.beginCustom(for: session)
                } label: {
                    Label("Custom Prompt…", systemImage: "square.and.pencil")
                }
                .disabled(presenter.isPreparing)
            }
        } header: {
            Text("Ask ChatGPT")
        } footer: {
            // The privacy line is on the screen with the button, not only in
            // Settings. This is the one thing in Scribe that sends anything
            // anywhere.
            Text("Opens the share sheet with the prompt and this transcript. Pick "
                 + "ChatGPT to start a conversation. The transcript text leaves your "
                 + "iPhone; the audio never does.")
        }
    }
}

// MARK: - Record screen

/// The hand-off on the record screen, for the recording just finished.
///
/// The same capability as `ChatGPTHandoffSection` and deliberately not the same
/// shape. That one is a `Section` of rows inside a session's `List`, where the
/// user has already gone looking for the recording. Here there is one obvious
/// subject — the meeting that just ended — and the screen is a `ScrollView` of
/// controls, so the affordance is a single button that opens a menu rather than
/// four rows competing with the transport controls above them.
struct RecordScreenHandoff: View {

    let session: Session

    @Environment(Settings.self) private var settings
    @Environment(HandoffPresenter.self) private var presenter

    var body: some View {
        VStack(spacing: 8) {
            Menu {
                ForEach(HandoffPresenter.offeredKinds(
                    hasScreenText: HandoffPresenter.hasScreenText(session)), id: \.self) { kind in
                    Button {
                        presenter.begin(HandoffPrompt(kind), for: session)
                    } label: {
                        Label(kind.title, systemImage: kind.symbolName)
                    }
                }

                if !settings.customPrompts.isEmpty {
                    Divider()
                    ForEach(settings.customPrompts) { prompt in
                        Button {
                            presenter.begin(HandoffPrompt(prompt), for: session)
                        } label: {
                            Label(prompt.name, systemImage: "bookmark")
                        }
                    }
                }

                Divider()
                Button {
                    presenter.beginCustom(for: session)
                } label: {
                    Label("Custom Prompt…", systemImage: "square.and.pencil")
                }
            } label: {
                HStack(spacing: 8) {
                    if presenter.isPreparing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "bubble.left.and.text.bubble.right")
                    }
                    Text(presenter.isPreparing ? "Preparing…" : "Ask ChatGPT")
                        .fontWeight(.medium)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(presenter.isPreparing)

            // Names the recording, because this button outlives the moment: the
            // screen still shows it after the user has wandered off and come
            // back, and by then "the last one" is not something they can check.
            Text("About “\(session.title)”")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Pending

struct PendingMobileHandoff: Identifiable {
    let id = UUID()
    let plan: HandoffPlan
    let promptTitle: String
}

/// What to hand `UIActivityViewController`.
struct SharePayload: Identifiable {
    let id = UUID()
    /// A string, or a string and a file URL.
    let items: [Any]
    let note: String
}

// MARK: - Consent

/// The one-time confirmation, before the first hand-off ever happens.
struct MobileHandoffConfirmation: View {

    let pending: PendingMobileHandoff
    let onCancel: () -> Void
    /// `true` when the user asked not to be asked again.
    let onProceed: (Bool) -> Void

    @State private var dontAskAgain = false

    private static let paragraphs = [
        "Until now, nothing in Scribe has left this iPhone. Recording, "
        + "transcription and storage all happen on the device.",
        "Sharing to ChatGPT is different. The text of this transcript will be sent "
        + "to OpenAI through your own ChatGPT account, and is subject to their terms "
        + "and to whatever training settings your account has.",
    ]

    private static let bullets = [
        "The audio is never sent — only the transcript text.",
        "Nothing is sent automatically. You choose the action, you pick ChatGPT in "
        + "the share sheet, and you press send in ChatGPT.",
        "Scribe has no OpenAI API key and makes no network requests of its own.",
        "You can switch this off entirely in Settings.",
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Image(systemName: "hand.raised.fill")
                            .font(.title)
                            .foregroundStyle(Palette.ink)
                        Text("This sends your transcript to OpenAI")
                            .font(.headline)
                    }

                    ForEach(Self.paragraphs, id: \.self) { paragraph in
                        Text(paragraph)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Self.bullets, id: \.self) { bullet in
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text("•").foregroundStyle(.secondary)
                                Text(bullet)
                            }
                        }
                    }
                    .font(.callout)

                    Divider()

                    Label(pending.plan.explanation, systemImage: "square.and.arrow.up")
                        .font(.callout)

                    Toggle("Don't ask again", isOn: $dontAskAgain)
                        .padding(.top, 4)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(pending.promptTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") { onProceed(dontAskAgain) }
                }
            }
        }
    }
}

// MARK: - Custom prompt

struct MobileCustomPromptSheet: View {

    let onCancel: () -> Void
    /// The text, the name, and whether to keep it for next time.
    ///
    /// Passed out rather than bound in: the sheet is presented from one place
    /// for the whole app now, and two-way bindings to a presenter that also
    /// drives presentation is how a half-typed prompt ends up applied to the
    /// wrong session.
    let onUse: (String, String, Bool) -> Void

    @State private var text = ""
    @State private var name = ""
    @State private var save = true

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What should ChatGPT do with this transcript?",
                              text: $text, axis: .vertical)
                        .lineLimit(4...10)
                } footer: {
                    Text("The meeting's date, length and languages are added for you, "
                         + "along with the transcript — so this is only the instruction.")
                }
                Section {
                    Toggle("Keep for next time", isOn: $save)
                    if save {
                        TextField("Name",
                                  text: $name,
                                  prompt: Text(trimmed.isEmpty
                                               ? "Name"
                                               : CustomPrompt.derivedName(from: trimmed)))
                    }
                }
            }
            .navigationTitle("Custom Prompt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") { onUse(text, name, save) }
                        .disabled(trimmed.isEmpty)
                }
            }
        }
    }
}

// MARK: - Share sheet

/// `UIActivityViewController`, wrapped.
///
/// Used rather than SwiftUI's `ShareLink` because a hand-off shares two items
/// at once — the prompt as text and the transcript as a file — and `ShareLink`
/// takes one payload.
struct ActivityView: UIViewControllerRepresentable {

    let payload: SharePayload

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: payload.items,
                                                  applicationActivities: nil)
        // Nothing is excluded. The point of routing through the share sheet is
        // that the user picks, including things that are not ChatGPT.
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Settings

/// The ChatGPT section of the iOS Settings tab.
struct ChatGPTSettingsSection: View {

    @Environment(Settings.self) private var settings

    @State private var isAskingConsent = false

    private static let footer =
        "Everything else in Scribe is local. A hand-off sends the text of one "
        + "transcript to OpenAI through your own ChatGPT account, and only when you "
        + "choose an action on a recording. The audio is never sent, and Scribe has "
        + "no API key of its own. Turning this off removes the button."

    var body: some View {
        @Bindable var settings = settings

        return Section {
            Toggle("Offer ChatGPT hand-off", isOn: $settings.chatGPTHandoffEnabled)

            if settings.chatGPTHandoffEnabled {
                Toggle("Prepare a hand-off automatically",
                       isOn: Binding(get: { settings.automaticChatGPTHandoff },
                                     set: { wantsOn in
                                         // Turning this on is the sensible moment
                                         // to ask, rather than at the end of the
                                         // first meeting it fires after. Consent
                                         // is asked here and checked again when it
                                         // fires; neither alone is enough.
                                         if wantsOn && !settings.chatGPTPrivacyAcknowledged {
                                             isAskingConsent = true
                                         } else {
                                             settings.automaticChatGPTHandoff = wantsOn
                                         }
                                     }))

                if settings.automaticChatGPTHandoff {
                    // The wording is the feature. "Automatically shares" would be
                    // a lie in the only direction that matters, and a user who
                    // believed it would stop checking that anything was sent.
                    Text("When a recording finishes transcribing, Scribe opens the "
                         + "share sheet with a combined summary, takeaways and notes "
                         + "prompt. It never sends anything — you still pick ChatGPT "
                         + "and press send. If Scribe is in the background when the "
                         + "transcript lands, the hand-off waits until you open it "
                         + "again.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if settings.chatGPTPrivacyAcknowledged {
                Button("Show the privacy notice again") {
                    settings.chatGPTPrivacyAcknowledged = false
                }
            }

            if !settings.customPrompts.isEmpty {
                NavigationLink("Saved prompts") {
                    SavedPromptsList()
                }
            }
        } header: {
            Text("ChatGPT")
        } footer: {
            Text(Self.footer)
        }
        .alert("Send transcripts to OpenAI?", isPresented: $isAskingConsent) {
            Button("Cancel", role: .cancel) { }
            Button("Turn on") {
                settings.chatGPTPrivacyAcknowledged = true
                settings.automaticChatGPTHandoff = true
            }
        } message: {
            Text("Preparing a hand-off after every recording means the text of every "
                 + "transcript is put in front of your ChatGPT account. The audio is "
                 + "never sent, nothing is sent without you pressing send, and you can "
                 + "turn this off again at any time.")
        }
    }
}

/// Rename and delete the prompts the user has kept.
struct SavedPromptsList: View {

    @Environment(Settings.self) private var settings

    @State private var renaming: CustomPrompt?
    @State private var draftName = ""

    var body: some View {
        List {
            ForEach(settings.customPrompts) { prompt in
                VStack(alignment: .leading, spacing: 3) {
                    Text(prompt.name)
                    Text(prompt.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        settings.deleteCustomPrompt(prompt.id)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    Button {
                        draftName = prompt.name
                        renaming = prompt
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                }
            }
        }
        .navigationTitle("Saved prompts")
        .overlay {
            if settings.customPrompts.isEmpty {
                ContentUnavailableView("No saved prompts",
                                       systemImage: "bookmark",
                                       description: Text("Prompts you keep appear here."))
            }
        }
        .alert("Rename prompt", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $draftName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let prompt = renaming {
                    settings.renameCustomPrompt(prompt.id, to: draftName)
                }
                renaming = nil
            }
        }
    }
}

// MARK: - Sheet plumbing

extension View {
    /// `sheet` keyed on an optional `Identifiable`, so a payload and its
    /// presentation cannot get out of step.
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
