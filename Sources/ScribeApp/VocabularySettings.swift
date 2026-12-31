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
                        .font(.caption)
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Custom vocabulary")
            } footer: {
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                let terms = settings.vocabulary.terms(for: language)
                if terms.isEmpty {
                    Text("No \(language.displayName) terms yet.")
                        .font(.caption)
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
                    Text("Only the first \(Vocabulary.maximumTermsPerPrompt) terms are used for "
                         + "each recording; a longer list slows every recording down and makes "
                         + "the recogniser more likely to hear words that were not said.")
                        .font(.caption)
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("\(language.displayName) terms")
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
        "Terms must be written in the language's own script. This is not tidiness: the "
        + "recogniser takes these words as an example of how this recording is written, so a "
        + "Latin-script name in the Urdu list would make the whole recording come back in "
        + "Latin letters instead of Nastaliq. Add each name to every language you say it in."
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
