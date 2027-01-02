import ScribeCore
import ScribeInsight
import SwiftUI

/// A few words, typed while people talk. Afterwards Scribe says what was said about them.
///
/// It writes into a file of its own and never touches the recorder.
@MainActor
public struct Notepad: View {
    /// The folder of the meeting that is being recorded.
    private let folder: URL?
    private let elapsed: () -> TimeInterval
    @State private var book = NoteBook()
    @State private var text = ""
    /// The note being typed, once it has been saved for the first time.
    @State private var draft: UUID?
    @State private var problem: String?
    @FocusState private var isTyping: Bool

    #if os(macOS)
    private static let hint = "Jot something down. Scribe fills it in afterwards."
    #else
    private static let hint = "Jot it down. Scribe fills it in later."
    #endif

    public init(folder: URL?, elapsed: @escaping () -> TimeInterval) { self.folder = folder; self.elapsed = elapsed }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            if !book.notes.filter({ $0.id != draft }).isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(book.notes.filter { $0.id != draft }) { note in
                            HStack(alignment: .firstTextBaseline, spacing: Space.small) {
                                Text(formatDuration(note.mediaTime)).font(TextSize.small).monospacedDigit().foregroundStyle(Palette.quiet).frame(minWidth: 40, alignment: .trailing)
                                Text(note.text).font(TextSize.finding).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Button("Remove", systemImage: "xmark") { change(note.id, to: "") }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Palette.quiet).frame(width: TextSize.target, height: 20).help("Remove this note")
                            }
                        }
                    }
                }
                .frame(maxHeight: 110).defaultScrollAnchor(.bottom)
            }
            HStack(spacing: Space.small) {
                Image(systemName: "pencil.line").foregroundStyle(Palette.quiet).accessibilityHidden(true)
                TextField(Self.hint, text: $text, prompt: Text(Self.hint).foregroundStyle(Palette.quiet)).textFieldStyle(.plain).font(TextSize.finding).submitLabel(.done).focused($isTyping).onSubmit(finish)
                if !text.isEmpty { Button("Keep", action: finish).controlSize(.small) }
            }
            if let problem { Text(problem).quiet() }
        }
        .card(padding: Space.medium)
        .task(id: folder) { book = folder.map(NoteBook.load) ?? NoteBook(); text = ""; draft = nil }
        // Saved while it is being typed, so that a crash costs at most two seconds of it.
        .task(id: text) {
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty || draft != nil else { return }
            try? await Task.sleep(for: .milliseconds(1_500))
            guard !Task.isCancelled else { return }
            keepDraft()
        }
        // A note from the menu bar. What is being typed here stays as it is.
        .onReceive(NotificationCenter.default.publisher(for: NoteBook.changed)) { _ in if let folder { book = NoteBook.load(from: folder) } }
        .accessibilityElement(children: .contain).accessibilityLabel("Your notes")
    }

    private func keepDraft() {
        if let id = draft, book.notes.contains(where: { $0.id == id }) { book.change(id, to: text) } else {
            let before = Set(book.notes.map(\.id))
            book.add(text, at: elapsed())
            draft = book.notes.first { !before.contains($0.id) }?.id
        }
        save()
    }

    private func finish() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        keepDraft()
        draft = nil
        text = ""
        isTyping = true
    }

    private func change(_ id: UUID, to text: String) { book.change(id, to: text); save() }

    private func save() {
        guard let folder else { return }
        do { try book.save(to: folder); problem = nil } catch { problem = "This note could not be saved: \(error.localizedDescription)" }
    }
}

/// The user's own words, and under each what was said about it.
@MainActor
public struct NotesCard: View {
    private let notes: [Note]
    /// `nil` until the meeting has been read.
    private let filled: [FilledNote]?
    private let actions: InsightActions

    public init(notes: [Note], filled: [FilledNote]?, actions: InsightActions) { self.notes = notes; self.filled = filled; self.actions = actions }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            Label("Your notes", systemImage: "pencil.line").sectionTitle()
            ForEach(notes) { note in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.small) {
                        Text(note.text).font(TextSize.note).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Text(formatDuration(note.mediaTime)).quiet().monospacedDigit()
                    }
                    if let found = filled?.first(where: { $0.noteID == note.id }) {
                        Text(found.text).font(TextSize.answer).lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        ProofLine(found.evidence, actions: actions)
                    } else if filled != nil { Text("Nothing clear was said about this.").quiet() }
                }
                if note.id != notes.last?.id { Divider().opacity(0.5) }
            }
        }
        .card(isUnderstood: filled?.isEmpty == false)
    }
}
