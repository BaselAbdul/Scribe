import ScribeAudio
import ScribeCore
import ScribeUI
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
        "The words of a meeting leave this Mac only when you choose so, one meeting at a time: when you press Claude or ChatGPT in it, or let connected AI apps read it.",
        "Pressing one opens its app with the words already written, and you press send. The sound is never sent.",
    ]

    private static let emptyPromptsNote =
        "A question you use often can be kept. Open a meeting, press Share, and choose Custom Prompt."

    private static let advancedFooter =
        "Only if chatgpt.com opens with an empty box: try the other one."

    var body: some View {
        Form {
            Section {
                Toggle("Offer Claude and ChatGPT", isOn: Binding(
                    get: { settings.chatGPTHandoffEnabled },
                    set: { settings.chatGPTHandoffEnabled = $0 }))
            } header: {
                Text("Asking Claude or ChatGPT")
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
                .font(.sized(.caption))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                LabeledContent("ChatGPT opens in") {
                    Text(destinationDescription)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Before anything is sent") {
                    if settings.chatGPTPrivacyAcknowledged {
                        HStack(spacing: 8) {
                            Text("You have agreed").foregroundStyle(.secondary)
                            Button("Ask Again") {
                                settings.chatGPTPrivacyAcknowledged = false
                            }
                            .controlSize(.small)
                        }
                    } else {
                        Text("You are asked once")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("How")
            } footer: {
                Text(destinationFooter)
                    .font(.sized(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                if settings.customPrompts.isEmpty {
                    Text(Self.emptyPromptsNote)
                        .font(.sized(.callout))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(settings.customPrompts) { prompt in
                        row(for: prompt)
                    }
                }
            } header: {
                Text("Questions you kept")
            }

            Section {
                Picker("Link to chatgpt.com", selection: Binding(
                    get: { settings.chatGPTWebQueryKey },
                    set: { settings.chatGPTWebQueryKey = $0 }
                )) {
                    ForEach(ChatGPTHandoff.WebQueryKey.allCases, id: \.self) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                .disabled(!settings.chatGPTHandoffEnabled)
            } header: {
                Text("If it does not work")
            } footer: {
                Text(Self.advancedFooter)
                    .font(.sized(.caption))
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
                    .font(.sized(.body))
                Text(prompt.text)
                    .font(.sized(.caption))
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
        "A long meeting does not fit into a link. It is copied instead, and you paste it. Nothing is ever left out."
    }
}
