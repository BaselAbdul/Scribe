import AVFoundation
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Which of two readings is closer to what was said, decided by the only person who knows.
///
/// It is there only while there are two versions to compare. Nothing in it leaves the Mac.
@MainActor
@Observable
final class EarTestModel {
    static let shared = EarTestModel()
    static var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Scribe/Evaluation/ear", isDirectory: true)

    private(set) var test: EarTest?
    private(set) var problem: String?
    private(set) var isPlaying = false
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ending: Task<Void, Never>?

    func look() { if test == nil { test = EarTest.open(Self.folder) } }

    func play() {
        guard let pair = test?.next?.pair else { return }
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: Self.folder.appendingPathComponent(pair.audio).standardizedFileURL) else {
            problem = "This clip cannot be played. Choose \u{201C}Both wrong\u{201D} to go on."
            return
        }
        problem = nil
        self.player = player
        player.currentTime = max(0, pair.start - 0.25)
        player.play()
        isPlaying = true
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pair.end - pair.start + 0.6))
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        ending?.cancel()
        player?.stop()
        player = nil
        isPlaying = false
    }

    func answer(_ choice: EarTest.Choice) {
        stop()
        do { try test?.answer(choice) } catch { problem = "The answer could not be saved. Check that there is room on this Mac, and choose again." }
        if problem == nil, test?.next != nil { play() }
    }
}

/// On Today, until it is done.
@MainActor
struct EarTestCard: View {
    @State private var model = EarTestModel.shared
    @State private var isOpen = false
    @AppStorage("earTestPutAway") private var putAway = ""

    var body: some View {
        Slot {
            if let test = model.test, !test.isFinished, putAway != test.round.name {
                VStack(alignment: .leading, spacing: Space.medium) {
                    Label("Help Scribe hear you", systemImage: "ear").sectionTitle()
                    Text("Two versions of Scribe listened to short clips of your own meetings. Say which one is closer, without knowing which is which. It takes about five minutes and decides what Scribe uses next.")
                        .font(.sized(14)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Space.medium) {
                        Button(test.answered == 0 ? "Start" : "Go On") { isOpen = true }.buttonStyle(.ink).controlSize(.large)
                        Button("Not Now") { putAway = test.round.name }.controlSize(.large)
                        if test.answered > 0 { Text("\(test.answered) answered").quiet() }
                    }
                }
                .card(padding: Space.wide)
            }
        }
        .onAppear { model.look() }
        .sheet(isPresented: $isOpen) { EarTestSheet() }
    }
}

/// In Settings, where it can be found again.
@MainActor
struct EarTestSection: View {
    @State private var model = EarTestModel.shared
    @State private var isOpen = false

    var body: some View {
        Section {
            if let test = model.test {
                LabeledContent("Help Scribe hear you") { Button(test.isFinished ? "See the Result" : test.answered == 0 ? "Start" : "Go On") { isOpen = true } }
            }
        } footer: {
            if model.test != nil { Text("Short clips of your own meetings, each written down by two versions of Scribe. You say which is closer. Nothing leaves this Mac.").quiet() }
        }
        .onAppear { model.look() }
        .sheet(isPresented: $isOpen) { EarTestSheet() }
    }
}

@MainActor
struct EarTestSheet: View {
    @State private var model = EarTestModel.shared
    @Environment(RecordingEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            if engine.state.isActive {
                Text("Stop recording first").font(.sized(22, weight: .semibold, design: .serif))
                Text("The clips would be recorded too. Your answers so far are kept.").font(.sized(14))
            } else if let test = model.test, let question = test.next { ask(question, test) } else if let test = model.test { finished(test.result) }
            HStack {
                if let problem = model.problem { Label(problem, systemImage: "exclamationmark.circle").quiet() }
                Spacer()
                Button(model.test?.isFinished == true ? "Done" : "Stop for Now") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(Space.wide).frame(width: 620).background(Palette.ground)
        .onAppear { model.look(); if !engine.state.isActive { model.play() } }
        .onDisappear { model.stop() }
    }

    @ViewBuilder private func ask(_ question: EarTestPlan.Question, _ test: EarTest) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Which is closer to what was said?").font(.sized(22, weight: .semibold, design: .serif)).accessibilityAddTraits(.isHeader)
            Spacer()
            Text("\(test.answered + 1) of \(test.answered < EarTestPlan.enough ? min(EarTestPlan.enough, test.questions.count) : test.questions.count)").quiet().monospacedDigit()
        }
        Button { model.isPlaying ? model.stop() : model.play() } label: { Label(model.isPlaying ? "Stop" : "Play Again", systemImage: model.isPlaying ? "stop.fill" : "play.fill").frame(maxWidth: .infinity) }
            .controlSize(.large).keyboardShortcut(.space, modifiers: [])
        HStack(alignment: .top, spacing: Space.medium) {
            reading("A", question.first, .first)
            reading("B", question.second, .second)
        }
        HStack(spacing: Space.medium) {
            Button("Both Fine") { model.answer(.bothFine) }.keyboardShortcut("f", modifiers: [])
            Button("Both Wrong") { model.answer(.bothWrong) }.keyboardShortcut("w", modifiers: [])
            Spacer()
            Text("Space plays. A, B, F and W answer.").quiet()
        }
        .controlSize(.large)
    }

    private func reading(_ name: String, _ text: String, _ choice: EarTest.Choice) -> some View {
        Button { model.answer(choice) } label: {
            VStack(alignment: .leading, spacing: Space.medium) {
                Text(name).font(.sized(13, weight: .semibold)).foregroundStyle(Palette.quiet)
                Text(text.isEmpty ? "(nothing)" : text).font(.sized(16)).lineSpacing(5).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            }
            .card(padding: Space.large).contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(.plain).keyboardShortcut(KeyEquivalent(Character(name.lowercased())), modifiers: [])
        .accessibilityLabel("\(name): \(text)").accessibilityHint("Chooses this one")
    }

    @ViewBuilder private func finished(_ result: EarTestResult) -> some View {
        Text("Thank you. That settles it.").font(.sized(22, weight: .semibold, design: .serif)).accessibilityAddTraits(.isHeader)
        Text(sentence(result)).font(.sized(15)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        Text("Both were wrong in \(result.bothWrong.formatted(.percent.precision(.fractionLength(0)))) of the clips. That is what is left to improve.").quiet()
    }

    private func sentence(_ result: EarTestResult) -> String {
        let share = result.preferred.formatted(.percent.precision(.fractionLength(0)))
        return switch result.verdict {
        case .new: "You chose the new version in \(share) of \(result.decided) choices. That is too many to be luck."
        case .old: "You chose today\u{2019}s version more often. The new one was chosen in \(share) of \(result.decided) choices, so it will not replace it."
        case .same, .more: "You chose the new version in \(share) of \(result.decided) choices. That is too close to call."
        }
    }
}

#if DEBUG
extension EarTestModel {
    /// A round nobody said, for pictures. Its clips are silent.
    static func invent() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lines = [("हम इसे सोमवार को client को भेज देंगे और उसके बाद उनका जवाब देखेंगे", "ہم اسے سوموار کو کلائنٹ کو بیچ دیں گے اور اس کے بعد ان کا جواب دیکھیں گے"),
                     ("we should move the launch to the fifteenth because the tests are not finished", "we should move the lunch to the fifteen because the test are not finish")]
        let pairs = (0..<40).map { EarPair(id: "\($0)", meeting: "\($0 / 2)", audio: "quiet.wav", start: 1, end: 6, old: lines[$0 % 2].1, new: lines[$0 % 2].0) }
        try JSONEncoder().encode(EarRound(name: "invented", pairs: pairs)).write(to: folder.appendingPathComponent("round.json"))
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!, buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160_000)!
        buffer.frameLength = 160_000
        try AVAudioFile(forWriting: folder.appendingPathComponent("quiet.wav"), settings: format.settings).write(from: buffer)
    }
}
#endif
