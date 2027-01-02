import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Names, products and jargon the recogniser keeps mangling.
///
/// One list per language, and the interface makes that unavoidable rather than
/// advisory: there is no "all languages" list to add to, because a term in the
/// wrong script does not merely fail to help, it changes the script the whole
/// recording comes back in. A term that does not match its list's script is
/// refused at the point of typing, with the reason, rather than accepted and
/// quietly ignored later.
@MainActor
struct VocabularySettings: View {

    @Environment(RecordingEngine.self) private var engine
    @State private var language: TranscriptLanguage = .english
    @State private var draft = ""
    @State private var rejection: Vocabulary.Rejection?

    private var settings: ScribeCore.Settings { engine.settings }

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    ForEach(TranscriptLanguage.vocabularyLanguages, id: \.self) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: language) { _, _ in rejection = nil }

                HStack {
                    TextField(placeholder, text: $draft)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if let rejection {
                    Label(rejection.explanation, systemImage: "exclamationmark.triangle.fill")
                        .font(.sized(.caption))
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Names and words Scribe should know")
            } footer: {
                Text(explanation)
                    .font(.sized(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                let terms = settings.vocabulary.terms(for: language)
                if terms.isEmpty {
                    Text("Nothing yet.")
                        .font(.sized(.caption))
                        .foregroundStyle(.secondary)
                }
                ForEach(terms) { term in
                    HStack {
                        Text(term.text)
                        Spacer()
                        Button {
                            settings.vocabulary.remove(term.id)
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                if terms.count > Vocabulary.maximumTermsPerPrompt {
                    Text("The first \(Vocabulary.maximumTermsPerPrompt) are used. With more, Scribe starts to hear words that nobody said.")
                        .font(.sized(.caption))
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("In \(language.displayName)")
            }
        }
        .formStyle(.grouped)
    }

    private var placeholder: String {
        switch language {
        case .urdu, .hindustani: return "اردو میں لکھیں"
        case .hindi: return "हिन्दी में लिखें"
        case .english: return "A name, product or piece of jargon"
        }
    }

    private var explanation: String {
        "Write each word in the letters of its language: an Urdu word in Urdu letters. Add a name to every language you say it in. What you correct in a transcript is learned by itself."
    }

    private func add() {
        switch settings.vocabulary.add(draft, language: language) {
        case .success:
            draft = ""
            rejection = nil
        case .failure(let reason):
            rejection = reason
        }
    }
}
