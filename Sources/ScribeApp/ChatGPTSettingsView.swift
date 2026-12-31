import ScribeAudio
import ScribeCore
import SwiftUI

/// The ChatGPT tab in Settings: the switch that removes the feature, the state
/// of the consent, and the saved prompts.
///
/// In its own file rather than in `SettingsView.swift` so that the shared file
/// gains one line, and because the privacy copy here wants space to be written
/// properly rather than squeezed into a footer.
struct ChatGPTSettings: View {

    @Environment(RecordingEngine.self) private var engine

    @State private var renaming: CustomPrompt?
    @State private var draftName = ""

    private var settings: ScribeCore.Settings { engine.settings }

    /// Held as data rather than built inline, because a `VStack` of long
    /// concatenated literals is what the type checker gives up on.
    private static let privacyParagraphs = [
        "Everything else in Scribe is local. Recording, transcription and storage "
        + "never leave this Mac.",
        "A hand-off sends the text of one transcript to OpenAI through your own "
        + "ChatGPT account, and only when you choose an action on a recording. The "
        + "audio is never sent. Scribe has no API key and makes no network requests "
        + "of its own — it opens your ChatGPT app or chatgpt.com with the message "
        + "already written, and you press send.",
        "Turning this off removes the button.",
    ]

    private static let emptyPromptsNote =
        "Prompts you write and keep appear here. Choose “Custom Prompt…” from a "
        + "recording's Ask ChatGPT menu."

    private static let advancedFooter =
        "Only used when the hand-off goes to a browser. “q” is the documented "
        + "parameter and is what worked when this was measured; if chatgpt.com ever "
        + "stops pre-filling from it, “prompt” is the alternative and needs no new "
        + "version of Scribe."

    var body: some View {
        Form {
            Section {
                Toggle("Offer ChatGPT hand-off", isOn: Binding(
                    get: { settings.chatGPTHandoffEnabled },
                    set: { settings.chatGPTHandoffEnabled = $0 }))
            } header: {
                Text("Hand-off")
            } footer: {
                // Stated at the top of the tab, not buried: this is the only
                // part of Scribe that sends anything anywhere, and a user who
                // wants the app to stay local should not have to infer that
                // from the absence of a warning.
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Self.privacyParagraphs, id: \.self) { paragraph in
                        Text(paragraph)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                LabeledContent("Opens") {
                    Text(destinationDescription)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Confirmation") {
                    if settings.chatGPTPrivacyAcknowledged {
                        HStack(spacing: 8) {
                            Text("Accepted").foregroundStyle(.secondary)
                            Button("Ask Again") {
                                settings.chatGPTPrivacyAcknowledged = false
                            }
                            .controlSize(.small)
                        }
                    } else {
                        Text("Will be shown before the first hand-off")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Destination")
            } footer: {
                Text(destinationFooter)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                if settings.customPrompts.isEmpty {
                    Text(Self.emptyPromptsNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(settings.customPrompts) { prompt in
                        row(for: prompt)
                    }
                }
            } header: {
                Text("Saved prompts")
            }

            Section {
                Picker("Browser link uses", selection: Binding(
                    get: { settings.chatGPTWebQueryKey },
                    set: { settings.chatGPTWebQueryKey = $0 }
                )) {
                    ForEach(ChatGPTHandoff.WebQueryKey.allCases, id: \.self) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                .disabled(!settings.chatGPTHandoffEnabled)
            } header: {
                Text("Advanced")
            } footer: {
                Text(Self.advancedFooter)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .alert("Rename Prompt", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $draftName)
            Button("Rename") {
                if let prompt = renaming {
                    settings.renameCustomPrompt(prompt.id, to: draftName)
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func row(for prompt: CustomPrompt) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(prompt.name)
                    .font(.body)
                Text(prompt.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                draftName = prompt.name
                renaming = prompt
            } label: {
                Image(systemName: "pencil")
            }
            .help("Rename")
            Button(role: .destructive) {
                settings.deleteCustomPrompt(prompt.id)
            } label: {
                Image(systemName: "trash")
            }
            .help("Delete")
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 2)
    }

    private var destinationDescription: String {
        switch ChatGPTHandoff.preferredDestination {
        case .claudeApp: "The Claude app"
        case .desktopApp: "The ChatGPT app"
        case .web: "chatgpt.com (the ChatGPT app is not installed)"
        case .shareSheet: "The share sheet"
        }
    }

    /// Says what the length rule is and where the numbers came from, because
    /// the fallback is the part of this feature a user is most likely to be
    /// surprised by.
    private var destinationFooter: String {
        let limit = ChatGPTHandoff.inlineLimit(for: ChatGPTHandoff.preferredDestination)
        return "Short transcripts go straight into the message box. Above roughly "
            + "\(limit.formatted()) characters of link — which Urdu reaches about six "
            + "times sooner than English, because each Nastaliq letter costs six "
            + "characters once encoded — the transcript is copied to the clipboard "
            + "instead and ChatGPT opens with the prompt and a place to paste it. "
            + "Nothing is ever shortened."
    }
}
