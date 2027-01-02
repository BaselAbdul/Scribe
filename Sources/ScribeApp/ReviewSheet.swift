import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// Settles unclear moments one at a time: listen, choose, next.
@MainActor
struct ReviewSheet: View {
    var session: Session
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @State private var moments: [UnclearMoment] = []
    @State private var index = 0
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.wide) {
            HStack {
                Text("What was said here?").font(.sized(22, weight: .semibold, design: .serif))
                Spacer()
                if index < moments.count { Text("\(index + 1) of \(moments.count)").quiet().monospacedDigit() }
            }
            if index < moments.count { card(moments[index]) } else {
                VStack(alignment: .leading, spacing: Space.small) {
                    Label("All settled", systemImage: "checkmark.circle.fill").font(.sized(15, weight: .semibold)).foregroundStyle(Palette.good)
                    Text("Anything that rested on these words has been looked at again.").quiet()
                }
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
            }
            HStack {
                if index < moments.count { Button("Finish Later") { dismiss() }.keyboardShortcut(.cancelAction) }
                Spacer()
                if index >= moments.count { Button("Done") { dismiss() }.buttonStyle(.ink).keyboardShortcut(.defaultAction) } else { Button("Skip") { advance() }.keyboardShortcut("s", modifiers: []).disabled(isTyping).help("Leave this one as it is (S)") }
            }
            .controlSize(.large)
        }
        .padding(Space.wide).frame(width: 540).background(Palette.ground)
        .onAppear { moments = assistant.moments(in: session); listen() }
        .onDisappear { assistant.player.stop() }
    }

    private func card(_ moment: UnclearMoment) -> some View {
        VStack(alignment: .leading, spacing: Space.large) {
            HStack {
                Button(isPlaying ? "Stop" : "Play Again", systemImage: isPlaying ? "stop.fill" : "play.fill") { isPlaying ? assistant.player.stop() : listen() }
                    .controlSize(.large).disabled(engine.state.isActive)
                Text("\(formatDuration(moment.start)). \(moment.why).").quiet()
            }
            VStack(spacing: Space.small) {
                ForEach(Array(moment.readings.enumerated()), id: \.offset) { number, reading in
                    Button { settle(moment, reading) } label: {
                        HStack(spacing: Space.medium) {
                            Text("\(number + 1)").font(.sized(12, weight: .semibold)).monospacedDigit().foregroundStyle(Palette.quiet).frame(width: 20, height: 20)
                                .background(Palette.line.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                            ScriptText(reading, size: TextSize.points(15))
                            Spacer(minLength: 0)
                        }
                        .padding(Space.medium).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.page, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: Radius.inner, style: .continuous).strokeBorder(Palette.line.opacity(0.12), lineWidth: 1) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).keyboardShortcut(KeyEquivalent(Character("\(number + 1)")), modifiers: []).disabled(isTyping)
                }
            }
            HStack {
                TextField("Or type what was said", text: $typed).textFieldStyle(.roundedBorder).controlSize(.large).focused($isTyping).onSubmit { settle(moment, typed) }
                Button("Use This") { settle(moment, typed) }.controlSize(.large).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var isPlaying: Bool { assistant.player.playing?.session == session.id }

    private func listen() {
        guard moments.indices.contains(index) else { return }
        let moment = moments[index]
        // A line can end a little after the recording does.
        let start = min(max(0, moment.start - 2), max(0, session.duration - 1)), end = max(start, min(session.duration, moment.end + 1))
        assistant.player.play(start...end, of: session, in: engine.store, isRecording: engine.state.isActive)
    }

    private func settle(_ moment: UnclearMoment, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        assistant.correct(moment.lineID, to: text, in: session.id)
        advance()
    }

    private func advance() {
        assistant.player.stop()
        typed = ""
        isTyping = false
        index += 1
        listen()
    }
}
