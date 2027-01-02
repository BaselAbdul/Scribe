import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// The most important thing, or nothing. What was opened by hand takes its place.
@MainActor
struct OneCard: View {
    let desk: MenuBarDesk
    @Environment(\.accessibilityReduceMotion) private var isStill

    private var assistant: Assistant { desk.assistant }
    private var engine: RecordingEngine { desk.engine }

    private var isUnderstood: Bool { desk.hand == .ask || desk.hand == nil && desk.model.card?.isUnderstood == true }
    private var isWorking: Bool { desk.hand == .ask ? desk.asking.stage == .asking : desk.hand == nil && desk.model.card?.isWorking == true }

    /// The same card with other words in it stays where it is. Another card comes in.
    private var kind: String {
        switch (desk.hand, desk.model.card) {
        case (.ask?, _): "ask"
        case (.ear?, _): "ear"
        case (nil, nil): ""
        case (nil, .trouble(let trouble)?): "trouble \(trouble)"
        case (nil, .ending?): "ending"
        case (nil, .call?): "call"
        case (nil, .setUp?): "setUp"
        case (nil, .fresh(let fresh)?): "fresh \(fresh.brief != nil)"
        case (nil, .soon?): "soon"
        case (nil, .due?): "due"
        }
    }

    var body: some View {
        if !kind.isEmpty {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 13)
                .background(Palette.line.opacity(0.05), in: shape)
                .overlay { if isUnderstood { PrismEdge(in: shape, isWorking: isWorking) } }
                .id(kind)
                .transition(isStill ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
                .padding(.top, Space.medium)
                .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder private var content: some View {
        switch (desk.hand, desk.model.card) {
        case (.ask?, _): AskCard(desk: desk)
        case (.ear?, _): EarCard(desk: desk)
        case (nil, .trouble(let trouble)?): TroubleCard(desk: desk, trouble: trouble)
        case (nil, .ending(let app)?): ending(app)
        case (nil, .call(let call)?): offer(call)
        case (nil, .setUp?):
            say("Scribe needs its ears first", "Until its models are here, it writes down English only. They are downloaded once.")
            row { Button("Get Scribe Ready") { desk.open(pane: "today") }.buttonStyle(SoftButtonStyle(isStrong: true)); Button("Later") { desk.putAway() }.buttonStyle(SoftButtonStyle()) }
        case (nil, .fresh(let fresh)?): FreshCard(desk: desk, fresh: fresh)
        case (nil, .soon(let soon)?): before(soon)
        case (nil, .due(let promise, let more)?): due(promise, more)
        case (nil, nil): EmptyView()
        }
    }

    private func say(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.sized(14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.sized(12.5)).foregroundStyle(Palette.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(@ViewBuilder _ buttons: () -> some View) -> some View { HStack(spacing: Space.small) { buttons() }.padding(.top, 11) }

    // MARK: A call

    @ViewBuilder private func offer(_ call: MenuBarModel.Call) -> some View {
        say("\(call.app) has opened the microphone", call.startsIn != nil ? "You asked Scribe to record it by itself." : "Press Record if this is a meeting to keep.")
        row {
            Button(call.startsIn != nil ? "Not This One" : "Not Now") { engine.declineMeetingOffer() }.buttonStyle(SoftButtonStyle())
            if call.startsIn == nil { Button("Never for \(call.app)") { engine.declineMeetingOfferAndSilenceApp() }.buttonStyle(SoftButtonStyle()).help("Stops asking about \(call.app) until Scribe is opened again. The list of apps is in Settings.") }
        }
    }

    /// Going on is the strong button. A lost ending cannot be made again, and Stop is above.
    @ViewBuilder private func ending(_ app: String) -> some View {
        say("\(app) has left the call", desk.endingIn.map { "Still recording. Stopping in \(formatDuration(TimeInterval($0)))." } ?? "Still recording.").monospacedDigit()
        row { Button("Keep Recording") { engine.declineMeetingEndOffer() }.buttonStyle(SoftButtonStyle(isStrong: true)).help("Carries on, and does not ask again about this recording.") }
    }

    // MARK: What is open

    @ViewBuilder private func before(_ soon: MenuBarModel.Soon) -> some View {
        if let last = soon.before?.lastTime {
            Button { desk.open(last.sessionID) } label: { Text("Last time, \(last.date.formatted(.dateTime.day().month(.wide)))").sectionTitle() }.buttonStyle(.plain).help("Open that meeting")
            if let line = last.lines.first { Text(line).font(.sized(15, design: .serif)).lineSpacing(3).lineLimit(3).fixedSize(horizontal: false, vertical: true).padding(.top, 4) }
        }
        let yours = soon.before?.yours ?? [], theirs = soon.before?.theirs ?? []
        ForEach(yours.prefix(2)) { one in
            TickRow(text: one.text, detail: ["You still owe this", one.when.map { "by \($0)" }].compactMap(\.self).joined(separator: ", "), isDone: desk.ticked.contains(one.id)) { desk.tick(one.id) }.padding(.top, 6)
        }
        if yours.isEmpty, let one = theirs.first { Text("\(one.owner) still owes you: \(one.text)").font(.sized(13)).fixedSize(horizontal: false, vertical: true).padding(.top, 6) }
        let more = max(0, yours.count - 2) + (yours.isEmpty ? max(0, theirs.count - 1) : theirs.count)
        if more > 0 { link("\(more) more") { desk.open(pane: "today") } }
    }

    @ViewBuilder private func due(_ promise: Promise, _ more: Int) -> some View {
        let isLate = promise.dueDate.map { $0 < Calendar.current.startOfDay(for: Date()) } == true
        Text(isLate ? "Late" : "Due today").sectionTitle()
        TickRow(text: promise.text, detail: promise.proofs.first?.title, isDone: desk.ticked.contains(promise.id)) { desk.tick(promise.id) }.padding(.top, 5)
        if more > 0 { link("\(more) more") { desk.open(pane: "today") } }
    }

    private func link(_ title: String, _ action: @escaping () -> Void) -> some View { Button(title, action: action).buttonStyle(.textLink).font(.sized(12)).padding(.leading, 28).padding(.top, 5) }
}

/// Something to tick off. The words are struck through, and pressed again they are back.
@MainActor
struct TickRow: View {
    var text: String
    var detail: String?
    var isDone: Bool
    var action: () -> Void
    @State private var isUnder = false
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                ZStack {
                    Circle().strokeBorder(isUnder || isDone ? Palette.ink : Palette.quiet, lineWidth: 1.6)
                    Circle().fill(Palette.ink).scaleEffect(isDone ? 1 : 0.01)
                    Checkmark().trim(from: 0, to: isDone ? 1 : 0).stroke(Palette.paper, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)).frame(width: 9, height: 8)
                }
                .frame(width: 18, height: 18).scaleEffect(isUnder && !isStill ? 1.1 : 1).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                VStack(alignment: .leading, spacing: 1) {
                    Text(text).font(.sized(13.5)).strikethrough(isDone).foregroundStyle(isDone ? Palette.quiet : Palette.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    if let detail = isDone ? "Done. Press again to undo" : detail { Text(detail).quiet().lineLimit(1).contentTransition(.opacity) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .multilineTextAlignment(.leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isUnder = $0 }
        .animation(isStill ? nil : .snappy(duration: 0.25), value: isDone)
        .animation(isStill ? nil : .easeOut(duration: 0.12), value: isUnder)
        .accessibilityLabel("\(isDone ? "Done" : "Mark as done"): \(text)")
    }

    private struct Checkmark: Shape {
        func path(in box: CGRect) -> Path { Path { $0.move(to: CGPoint(x: box.minX, y: box.midY)); $0.addLine(to: CGPoint(x: box.minX + box.width * 0.38, y: box.maxY)); $0.addLine(to: CGPoint(x: box.maxX, y: box.minY)) } }
    }
}

/// Where a proof is heard, without opening anything.
@MainActor
struct PlayChip: View {
    var evidence: Evidence
    var session: Session
    let assistant: Assistant

    var body: some View {
        let isPlaying = assistant.player.isPlaying(evidence, in: session.id)
        Button { assistant.play(evidence, of: session) } label: {
            Label(formatDuration(evidence.start), systemImage: isPlaying ? "stop.fill" : "play.fill").labelStyle(.titleAndIcon).imageScale(.small).font(.sized(12, weight: .semibold)).monospacedDigit()
                .contentTransition(.symbolEffect(.replace))
                .padding(.horizontal, 9).frame(height: 24).background(Palette.ink.opacity(isPlaying ? 0.24 : 0.10), in: Capsule()).contentShape(Capsule().inset(by: -4))
        }
        .buttonStyle(.plain).fixedSize().disabled(assistant.engine.state.isActive)
        .help(isPlaying ? "Stop" : "Hear this moment").accessibilityLabel(isPlaying ? "Stop" : "Hear this moment, at \(formatDuration(evidence.start))")
    }
}

/// The meeting that has just ended: written down, read, and then what came of it.
@MainActor
private struct FreshCard: View {
    let desk: MenuBarDesk
    var fresh: MenuBarModel.Fresh
    @State private var shown = 0
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        if let brief = fresh.brief {
            Text("Just now, \(MenuBarModel.length(fresh.duration))").sectionTitle()
            why
            // The name writes itself, once.
            Text(name).font(.sized(17, weight: .semibold, design: .serif)).lineLimit(2).fixedSize(horizontal: false, vertical: true).padding(.top, 4).accessibilityLabel(fresh.title).accessibilityAddTraits(.isHeader)
                .task(id: fresh.title) {
                    guard !isStill, desk.wrote != fresh.title else { shown = .max; return }
                    desk.wrote = fresh.title
                    for count in 0...fresh.title.count { shown = count; try? await Task.sleep(for: .milliseconds(max(8, min(22, 500 / max(1, fresh.title.count))))) }
                    shown = .max
                }
            Text(brief).font(.sized(14.5, design: .serif)).lineSpacing(3).lineLimit(4).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            ForEach(fresh.promises) { one in
                TickRow(text: one.text, detail: "You promised" + (one.duePhrase.flatMap { EnglishText.hasOtherLetters($0) ? nil : ", \($0)" } ?? ""), isDone: one.state == .done) { desk.assistant.setState(one.state == .done ? .open : .done, for: one, in: fresh.id) }.padding(.top, 8)
            }
            buttons
        } else {
            switch fresh.work {
            case .reading(let fraction, let label)?:
                head("Reading the meeting", label)
                Bones().padding(.top, 8)
                Bar(fraction: fraction).padding(.top, 10)
            case .writing(let what)?: head("Writing it down", what ?? "What was said is being written down, carefully.")
            case .waiting?: head("Waiting to be read", "It is read when this Mac has time for it.")
            case .failed(let why)?: head("It could not be read", why); buttons
            case nil: head(fresh.title, MenuBarModel.length(fresh.duration)); why; buttons
            }
        }
    }

    @ViewBuilder private var why: some View { if let why = desk.whyStopped { Text(why).quiet().fixedSize(horizontal: false, vertical: true).padding(.top, 2) } }

    private var name: String { shown == .max || isStill ? fresh.title : String(fresh.title.prefix(shown)) + " " }

    private func head(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.sized(14, weight: .semibold)).lineLimit(2)
            Text(detail).font(.sized(12.5)).foregroundStyle(Palette.quiet).monospacedDigit().lineLimit(3).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity)
        }
    }

    private var buttons: some View {
        HStack(spacing: Space.small) {
            Button("Open Meeting") { desk.open(fresh.id) }.buttonStyle(SoftButtonStyle(isStrong: true))
            Button("Later") { desk.putAway() }.buttonStyle(SoftButtonStyle()).help("It stays in your meetings")
        }
        .padding(.top, 11)
    }

    /// Where words will be.
    private struct Bones: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 7) { ForEach([0.72, 1, 0.84], id: \.self) { part in GeometryReader { space in RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.line.opacity(0.10)).frame(width: space.size.width * part) }.frame(height: 10) } }.accessibilityHidden(true)
        }
    }

    private struct Bar: View {
        var fraction: Double
        var body: some View {
            GeometryReader { space in Capsule().fill(Palette.line.opacity(0.10)).overlay(alignment: .leading) { Capsule().fill(Palette.ink).frame(width: max(4, space.size.width * min(1, max(0, fraction)))) } }.frame(height: 4)
                .animation(.easeOut(duration: 0.3), value: fraction)
                .accessibilityElement().accessibilityLabel("How far").accessibilityValue("\(Int(fraction * 100)) percent")
        }
    }
}

/// What is wrong, and the button that mends it.
@MainActor
private struct TroubleCard: View {
    let desk: MenuBarDesk
    var trouble: MenuBarModel.Trouble

    var body: some View {
        let (title, detail) = words
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill").font(.sized(13)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sized(14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).font(.sized(12.5)).foregroundStyle(Palette.quiet).fixedSize(horizontal: false, vertical: true) }
            }
        }
        HStack(spacing: Space.small) { buttons }.padding(.top, 11)
    }

    private var words: (String, String?) {
        switch trouble {
        case .sound(let notice): (notice.title, notice.advice)
        case .disk(let free, let hours, let isCritical): (isCritical ? "Only \(free) are left on this Mac" : "\(free) are left on this Mac", "That is about \(hours < 1.5 ? "one hour" : "\(Int(hours.rounded())) hours") of recording." + (isCritical ? " Below this, Scribe pauses, to keep what it has." : ""))
        case .noMicrophone: ("Scribe may not use the microphone", "Without it, only the others are recorded.")
        case .noListening(let why): ("Always Listening cannot listen", why)
        case .message(let message): (message, nil)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch trouble {
        case .sound(let notice):
            if notice == .cannotHearOthers { Button("Try Again") { desk.hearAgain() }.buttonStyle(SoftButtonStyle(isStrong: true)).help("Opens the sound of the call again") } else {
                Button("Choose a Microphone") { desk.engine.settings.settingsPane = "audio"; desk.open(pane: "settings") }.buttonStyle(SoftButtonStyle(isStrong: true))
            }
            Button("It Is Fine") { desk.putAway() }.buttonStyle(SoftButtonStyle())
        case .disk: Button("Show What Takes Room") { desk.engine.settings.settingsPane = "storage"; desk.open(pane: "settings") }.buttonStyle(SoftButtonStyle())
        case .noMicrophone: Button("Open System Settings") { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }; desk.close() }.buttonStyle(SoftButtonStyle(isStrong: true))
        case .noListening: Button("Turn Off") { desk.engine.alwaysListening.turnOff() }.buttonStyle(SoftButtonStyle())
        case .message: Button("OK") { desk.putAway() }.buttonStyle(SoftButtonStyle())
        }
    }
}

/// Always Listening explains itself before it is turned on, and not every day.
@MainActor
private struct EarCard: View {
    let desk: MenuBarDesk

    private var ear: AlwaysListeningController { desk.engine.alwaysListening }

    var body: some View {
        let isOn = ear.mode.isArmed
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.sized(14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.sized(12.5)).foregroundStyle(Palette.quiet).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: Space.small) {
            if isOn {
                if ear.mode == .paused { Button("Resume") { ear.resume() }.buttonStyle(SoftButtonStyle(isStrong: true)) } else if !ear.isBlocked { Button("Pause") { ear.pause() }.buttonStyle(SoftButtonStyle()) }
                Button("Turn Off") { ear.turnOff(); desk.hand = nil }.buttonStyle(SoftButtonStyle())
            } else {
                Button("Turn On") { ear.turnOn() }.buttonStyle(SoftButtonStyle(isStrong: true))
                Button("Not Now") { desk.hand = nil }.buttonStyle(SoftButtonStyle())
            }
        }
        .padding(.top, 11)
    }

    private var title: String {
        switch ear.mode {
        case .off: "Listen all day?"
        case .blocked: "It cannot listen"
        case .paused: "Paused. The microphone is closed"
        case .yielding: "It waits while you record"
        default: ear.conversationsCaptured == 0 ? "Nothing has been kept yet" : "\(ear.conversationsCaptured) \(ear.conversationsCaptured == 1 ? "conversation" : "conversations") kept, \(Format.bytes(ear.bytesCaptured))"
        }
    }

    private var detail: String {
        if case .blocked(let why) = ear.mode { return why }
        let days = desk.engine.settings.alwaysListeningRetentionDays
        guard ear.mode.isArmed else { return "Scribe then hears your microphone and everything your Mac plays, and keeps only conversations. Tell the people around you." }
        return "It hears your microphone and everything your Mac plays. " + (days == 0 ? "What it keeps is never deleted." : "What it keeps is deleted after \(days) \(days == 1 ? "day" : "days").")
            + (ear.pendingTranscriptions > 0 ? " \(ear.pendingTranscriptions) waiting to be written down." : "")
    }
}

/// A question, and the first three answers, each with its proof.
@MainActor
private struct AskCard: View {
    let desk: MenuBarDesk
    @State private var text = ""
    @FocusState private var isTyping: Bool

    private var asking: QuickAsk { desk.asking }

    var body: some View {
        HStack(spacing: 9) {
            TextField("Ask about your meetings", text: $text, prompt: Text(asking.question.isEmpty ? "Ask about your meetings" : "Ask something else").foregroundStyle(Palette.quiet)).textFieldStyle(.plain).font(.sized(14)).focused($isTyping).onSubmit { send(text) }
                .frame(height: TextSize.points(26))
            if !text.isEmpty { Text("return").font(.sized(11, weight: .medium)).foregroundStyle(Palette.quiet).accessibilityHidden(true) }
        }
        .onAppear { isTyping = true }
        if desk.engine.state.isActive { Text("While it records, the AI waits. What was promised and decided before can be asked.").quiet().fixedSize(horizontal: false, vertical: true).padding(.top, 4) }
        switch asking.stage {
        case .none:
            VStack(alignment: .leading, spacing: 6) { ForEach(QuickAsk.ideas, id: \.self) { idea in Button(idea) { send(idea) }.buttonStyle(SoftButtonStyle()) } }.padding(.top, 9)
        case .asking:
            asked
            HStack(spacing: Space.small) { Text("Looking through your meetings on this Mac").quiet(); Spacer(); Button("Stop") { asking.clear() }.buttonStyle(SoftButtonStyle()) }.padding(.top, 2)
        case .answered(let rows, let all):
            asked
            if rows.isEmpty { Text("Nothing was found in your meetings.").font(.sized(14.5, design: .serif)) }
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(row.text).font(.sized(14.5, design: .serif)).lineSpacing(2).lineLimit(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    if let evidence = row.evidence, evidence.origin == .speech, let session = row.meeting.flatMap(desk.assistant.session) { PlayChip(evidence: evidence, session: session, assistant: desk.assistant) }
                }
                .padding(.vertical, 4)
            }
            Button(all > rows.count ? "See All \(all) in Scribe" : "See It in Scribe") { desk.assistant.wantsAnswerTo = asking.question; desk.open(pane: "ask") }.buttonStyle(SoftButtonStyle()).padding(.top, 7)
        case .failed(let why):
            asked
            Text(why).font(.sized(13)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var asked: some View { Text(asking.question).sectionTitle().fixedSize(horizontal: false, vertical: true).padding(.top, 8).padding(.bottom, 3) }

    private func send(_ question: String) { asking.ask(question); text = ""; isTyping = true }
}
