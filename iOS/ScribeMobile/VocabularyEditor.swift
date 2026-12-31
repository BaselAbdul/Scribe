import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Names, company terms and jargon, kept per language.
///
/// Per language and in the native script, and that is not tidiness — it is the
/// whole safety property. Whisper's `initial_prompt` conditions the decoder's
/// *orthography*, not only its vocabulary: feeding Latin-script context into an
/// Urdu decode previously made this app return romanised Latin instead of
/// Nastaliq, destroying the feature it was meant to help. So a term is refused
/// unless it is written in the script of the list it is joining, and the refusal
/// says why rather than just shaking the field.
///
/// The same `Vocabulary` value the Mac edits, and it reaches the recogniser by
/// the same route: `TranscriptionCoordinator` builds the prompt fragment for
/// whichever language a batch was routed to. On iOS whisper runs as a pass
/// after the recording rather than during it, and that pass goes through the
/// same code, so vocabulary applies there without anything extra.
struct VocabularyEditor: View {

    @Environment(Settings.self) private var settings

    @State private var language: TranscriptLanguage = .urdu
    @State private var draft = ""
    /// The reason the last attempt was refused, cleared as soon as the field
    /// changes so it reads as feedback rather than as a permanent error.
    @State private var rejection: Vocabulary.Rejection?

    private var terms: [VocabularyTerm] {
        settings.vocabulary.terms(for: language)
    }

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    ForEach(TranscriptLanguage.vocabularyLanguages, id: \.self) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .onChange(of: language) { rejection = nil }
            } footer: {
                Text("Terms are kept per language and have to be written in that "
                     + "language's own script. A term in the wrong script does not "
                     + "just get ignored — it tells the recogniser to write the "
                     + "whole recording in that script, which is why Scribe "
                     + "refuses it here.")
            }

            Section("Add a term") {
                HStack {
                    TextField(placeholder, text: $draft)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: draft) { rejection = nil }
                        .onSubmit(add)
                        .environment(\.layoutDirection,
                                     language.script.isRightToLeft ? .rightToLeft : .leftToRight)
                    Button("Add", action: add)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let rejection {
                    Label(rejection.explanation, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Palette.ink)
                }
            }

            Section {
                if terms.isEmpty {
                    Text("Nothing yet for \(language.displayName).")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(terms) { term in
                        Text(term.text)
                            .font(TranscriptTypography.font(for: language.script, size: 17))
                            .environment(\.layoutDirection,
                                         language.script.isRightToLeft ? .rightToLeft : .leftToRight)
                            .frame(maxWidth: .infinity,
                                   alignment: language.script.isRightToLeft ? .trailing : .leading)
                    }
                    .onDelete { offsets in
                        for index in offsets { settings.vocabulary.remove(terms[index].id) }
                    }
                }
            } header: {
                Text("\(language.displayName) terms")
            } footer: {
                if terms.count > Vocabulary.maximumTermsPerPrompt {
                    // Said rather than silently truncated. The prompt is
                    // prepended to every utterance, so an unbounded list costs
                    // time on every batch — and an over-long prompt is
                    // something whisper will emit as though it had heard it.
                    Text("The \(Vocabulary.maximumTermsPerPrompt) most recent are "
                         + "used for each recording. A longer prompt slows every "
                         + "batch down and starts appearing in the transcript.")
                }
            }
        }
        .navigationTitle("Vocabulary")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var placeholder: String {
        switch language.script {
        case .arabic: return "اردو میں لکھیں"
        case .devanagari: return "हिंदी में लिखें"
        default: return "Name or term"
        }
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
