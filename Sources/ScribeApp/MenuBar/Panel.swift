import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// Holds the pane in its clear window, and lets it grow out of the icon.
@MainActor
struct PaneFrame: View {
    let desk: MenuBarDesk
    let place: PanePlace
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        VStack(spacing: 0) {
            if place.isUp { pane }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PanePlace.margin).padding(.top, PanePlace.gap)
        .frame(width: PanePlace.size.width, height: PanePlace.size.height)
    }

    private var pane: some View {
        MenuBarPanel(desk: desk)
            .frame(width: PanePlace.width)
            .scaleEffect(desk.isOpen || isStill ? 1 : 0.94, anchor: UnitPoint(x: place.icon, y: 0))
            .offset(y: desk.isOpen || isStill ? 0 : -6)
            .opacity(desk.isOpen ? 1 : 0)
            // It goes faster than it came.
            .animation(isStill ? nil : desk.isOpen ? .snappy(duration: 0.20, extraBounce: 0.04) : .easeOut(duration: 0.14), value: desk.isOpen)
    }
}

/// What is happening now, one button, and at most one card. What is in them is decided in
/// `MenuBarModel`.
@MainActor
struct MenuBarPanel: View {
    let desk: MenuBarDesk
    @Environment(\.accessibilityReduceMotion) private var isStill
    @State private var light: UnitPoint?
    @State private var saysSince = false

    private var engine: RecordingEngine { desk.engine }
    private var model: MenuBarModel { desk.model }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            head
            // The words take their room from the wave, and not from below it: Record becomes Stop
            // where it is, and does not move from under the finger.
            VStack(spacing: 0) {
                VoiceWave(desk: desk)
                if showsWords { LiveWords(desk: desk).transition(.opacity) }
            }
            .frame(height: VoiceWave.height).padding(.top, 4)
            buttons.padding(.top, 10)
            if model.isLive {
                keys.padding(.top, Space.medium).transition(arriving)
                if model.card == nil { Jot(desk: desk).padding(.top, Space.medium).transition(arriving) }
            }
            if let note { Text(note).quiet().fixedSize(horizontal: false, vertical: true).padding(.top, 10).transition(.opacity) }
            OneCard(desk: desk)
            Dock(desk: desk).padding(.top, 13)
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 11)
        .modifier(HangingPane(shape: shape, isListening: model.isLive, light: light))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onContinuousHover { phase in if case .active(let at) = phase, size.width > 0 { light = UnitPoint(x: at.x / size.width, y: at.y / size.height) } else { light = nil } }
        .animation(isStill ? nil : .snappy(duration: 0.26), value: layout)
        .accessibilityElement(children: .contain).accessibilityLabel("Scribe")
    }
    @State private var size = CGSize.zero

    private var arriving: AnyTransition { isStill ? .opacity : .opacity.combined(with: .offset(y: -6)) }

    /// What changes how high the pane is.
    private struct Layout: Equatable { var isLive: Bool, card: MenuBarModel.Card?, hand: MenuBarDesk.Hand?, stage: QuickAsk.Stage, note: String? }
    private var layout: Layout { Layout(isLive: model.isLive, card: model.card, hand: desk.hand, stage: desk.asking.stage, note: note) }

    private var note: String? { model.face == .saved || desk.whyStopped != nil && desk.note == desk.whyStopped ? nil : desk.note }

    private var showsWords: Bool { model.isLive && engine.settings.liveTranscriptionEnabled && model.face != .paused && model.face != .earKeeping }

    // MARK: What is happening

    private var head: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(desk.isQuiet && model.line == "Recording" ? "Recording. Nobody is speaking" : model.line).font(.sized(12, weight: .semibold)).foregroundStyle(Palette.quiet).lineLimit(1).contentTransition(.opacity)
            if model.isLive { time } else {
                Text(model.title).font(.sized(21, weight: .semibold, design: .serif)).lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.8).contentTransition(.opacity).frame(height: TextSize.points(40)).accessibilityAddTraits(.isHeader)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Beside it and not in line with it, or the first mark would move everything below.
        .overlay(alignment: .bottomTrailing) {
            if model.isLive, !engine.currentMarkers.isEmpty { Text("\(engine.currentMarkers.count) marked").quiet().monospacedDigit().padding(.bottom, 8).transition(.opacity) }
        }
        .animation(isStill ? nil : .easeOut(duration: 0.2), value: model.line)
    }

    /// Only the digit that changes rolls. Pressed, it says when it began.
    private var time: some View {
        Button { saysSince.toggle() } label: {
            Group {
                if saysSince, let begun = engine.currentSession?.createdAt { Text("Since \(begun.formatted(date: .omitted, time: .shortened))").font(.sized(21, weight: .semibold, design: .serif)) } else {
                    RollingTime(words: formatDuration(TimeInterval(desk.seconds)), size: 36, weight: .light, isRounded: true)
                }
            }
            .lineLimit(1).frame(height: TextSize.points(40)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(saysSince ? "Show how long" : "Show since when")
        .accessibilityLabel(saysSince ? "Recording since \(engine.currentSession?.createdAt.formatted(date: .omitted, time: .shortened) ?? "")" : "Recorded \(MenuBarModel.length(TimeInterval(desk.seconds)))")
        .onChange(of: model.isLive) { saysSince = false }
    }

    // MARK: The button, and what is beside it

    private var buttons: some View {
        HStack(spacing: Space.small) {
            BigButton(title: model.button, isStop: model.isLive, isBusy: engine.state == .stopping) { desk.main() }
            LimitDial(desk: desk)
        }
    }

    private var keys: some View {
        HStack(spacing: Space.small) {
            PaneKey(title: engine.isMicrophoneMuted ? "Unmute" : "Mute", symbol: engine.isMicrophoneMuted ? "mic.slash.fill" : "mic", isOn: engine.isMicrophoneMuted, help: engine.isMicrophoneMuted ? "Record your voice again (M)" : "Leave your voice out. The others are still recorded (M)") { desk.mute() }
                .disabled(!engine.settings.micEnabled)
            PaneKey(title: engine.state == .paused ? "Resume" : "Pause", symbol: engine.state == .paused ? "play.fill" : "pause", isOn: engine.state == .paused, help: engine.state == .paused ? "Carry on recording (P)" : "Stop recording for a moment (P)") { desk.pause() }
            PaneKey(title: "Mark", symbol: "bookmark", drops: engine.currentMarkers.count, help: "Mark this moment, to find it again (D). Option-Command-M does it from any app") { desk.mark() }
        }
    }
}

// MARK: - Pieces

/// Record, and in the same place Stop. The ring of the one becomes the square of the other.
@MainActor
struct BigButton: View {
    var title: String
    var isStop: Bool
    var isBusy: Bool
    var action: () -> Void
    @State private var flood = false
    @State private var isUnder = false
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        Button {
            if !isStop, !isStill { flood = false; withAnimation(.easeOut(duration: 0.5)) { flood = true } }
            action()
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: isStop ? 4 : 7.5, style: .continuous).strokeBorder(lineWidth: 2)
                    RoundedRectangle(cornerRadius: isStop ? 4 : 7.5, style: .continuous).opacity(isStop ? 1 : 0)
                    Circle().frame(width: 5, height: 5).scaleEffect(isStop ? 0 : 1)
                }
                .frame(width: 15, height: 15)
                .scaleEffect(isUnder && !isStill ? 1.14 : 1)
                .animation(isStill ? nil : .snappy(duration: 0.26, extraBounce: 0.2), value: isStop)
                Text(title).lineLimit(1).minimumScaleFactor(0.82).contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity).frame(height: PanePlace.grown(40))
            .background { Circle().fill(Palette.silver.opacity(0.55)).frame(width: 28, height: 28).scaleEffect(flood ? 18 : 0.01).opacity(flood ? 0 : 1) }
        }
        .buttonStyle(SatinStyle())
        .disabled(isBusy)
        .onHover { isUnder = $0 }
        .animation(isStill ? nil : .snappy(duration: 0.2), value: isUnder)
        .help(isStop ? "Stop and save (⌘.)" : "Start recording (Return)")
        .accessibilityLabel(isStop ? "Stop and save" : title)
    }
}

/// The satin of the ribbon, as on every main button, and higher.
private struct SatinStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let isDark = scheme == .dark
        configuration.label
            .font(.sized(15, weight: .semibold)).foregroundStyle(Palette.paper).padding(.horizontal, 10)
            .background(LinearGradient(colors: [Palette.slate, Palette.ink], startPoint: .top, endPoint: .bottom))
            .clipShape(Capsule())
            .overlay { Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(isDark ? 0.9 : 0.42), .white.opacity(0)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
            .shadow(color: .black.opacity(isDark ? 0.4 : 0.22), radius: configuration.isPressed ? 2 : 7, y: configuration.isPressed ? 1 : 4)
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.975 : 1).animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// When it stops by itself. Pressed it is a list. Scrolled over it turns like a dial, and the
/// trackpad ticks at each step.
@MainActor
struct LimitDial: View {
    let desk: MenuBarDesk
    @State private var isUnder = false
    @State private var watch: Any?
    @State private var turned: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var isStill

    private static let steps = [0, 15, 30, 60, 120]
    private var minutes: Int { Int((desk.engine.settings.autoStopAfter ?? 0) / 60) }

    private static func name(_ minutes: Int) -> String { minutes == 0 ? "No limit" : minutes < 60 ? "\(minutes) min" : minutes == 60 ? "1 hour" : minutes % 60 == 0 ? "\(minutes / 60) hours" : "\(minutes) min" }

    var body: some View {
        Menu {
            Picker("It stops", selection: Binding(get: { minutes }, set: { desk.setAutoStop($0) })) {
                Text("When I Stop It").tag(0)
                ForEach(Self.steps.dropFirst(), id: \.self) { Text("After " + ($0 < 60 ? "\($0) Minutes" : $0 == 60 ? "1 Hour" : "\($0 / 60) Hours")).tag($0) }
                if !Self.steps.contains(minutes) { Text("After \(minutes) Minutes").tag(minutes) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            VStack(spacing: 0) {
                if desk.model.isLive, let left = desk.left {
                    RollingTime(words: formatDuration(TimeInterval(left)), size: 12.5, weight: .semibold, isBackwards: true)
                    Text("left").font(.sized(11)).foregroundStyle(Palette.quiet)
                } else {
                    Text(Self.name(minutes)).contentTransition(isStill ? .identity : .numericText())
                    if minutes > 0 { Text("then it stops").font(.sized(11)).foregroundStyle(Palette.quiet) }
                }
            }
            .font(.sized(12.5, weight: .semibold)).lineLimit(1).fixedSize()
            .frame(minWidth: 88).frame(height: PanePlace.grown(40)).padding(.horizontal, 6)
            .background(Palette.line.opacity(isUnder ? 0.13 : 0.075), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .animation(isStill ? nil : .snappy(duration: 0.16), value: minutes)
        .onHover { under in isUnder = under; under ? listen() : rest() }
        .onDisappear(perform: rest)
        .help("When it stops by itself. Press for a list, or scroll over it")
        .accessibilityLabel("It stops").accessibilityValue(minutes == 0 ? "when you stop it" : "after \(Self.name(minutes))")
    }

    private func listen() {
        guard watch == nil else { return }
        turned = 0
        watch = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated {
                // A wheel comes in whole steps, and a trackpad in points.
                turned += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 18 : event.scrollingDeltaY
                // What goes on by itself after the fingers have left does not turn it.
                if event.momentumPhase != [] { turned = 0 }
                if abs(turned) >= 1 { turn(turned > 0 ? -1 : 1); turned = 0 }
            }
            return nil
        }
    }

    private func rest() { if let watch { NSEvent.removeMonitor(watch) }; watch = nil }

    private func turn(_ way: Int) {
        let now = Self.steps.lastIndex { $0 <= minutes } ?? 0, next = min(Self.steps.count - 1, max(0, now + way))
        guard next != now else { return }
        desk.setAutoStop(Self.steps[next])
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

/// A key with a picture and a word. Full when it is on.
@MainActor
struct PaneKey: View {
    var title: String
    var symbol: String
    var isOn = false
    /// Counts what it did, when it is not a thing that stays on.
    var drops = 0
    var help: String
    var action: () -> Void
    @State private var isUnder = false
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.sized(15, weight: .medium)).frame(height: 18)
                    .contentTransition(isStill ? .identity : .symbolEffect(.replace))
                    .symbolEffect(.bounce.down, options: isStill ? .speed(0) : .default, value: drops)
                    .offset(y: isUnder && !isStill ? -1 : 0)
                Text(title).font(.sized(11.5, weight: .medium)).contentTransition(.opacity)
            }
            .foregroundStyle(isOn ? Palette.paper : Palette.ink)
            .frame(maxWidth: .infinity).frame(height: PanePlace.grown(52))
            .background(isOn ? AnyShapeStyle(Palette.ink) : AnyShapeStyle(Palette.line.opacity(isUnder ? 0.12 : 0.065)), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SinkStyle())
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isUnder = $0 }
        .animation(isStill ? nil : .easeOut(duration: 0.12), value: isUnder)
        .animation(isStill ? nil : .snappy(duration: 0.2), value: isOn)
        .help(help)
        .accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Gives way a little under the finger.
struct SinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.95 : 1).animation(.easeOut(duration: 0.1), value: configuration.isPressed) }
}

/// A button inside a card.
struct SoftButtonStyle: ButtonStyle {
    var isStrong = false
    @State private var isUnder = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.sized(12.5, weight: .semibold)).lineLimit(1).foregroundStyle(isStrong ? Palette.paper : Palette.ink)
            .padding(.horizontal, 13).frame(minHeight: 30)
            .background(isStrong ? AnyShapeStyle(LinearGradient(colors: [Palette.slate, Palette.ink], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Palette.line.opacity(isUnder ? 0.16 : 0.09)), in: Capsule())
            .contentShape(Capsule()).onHover { isUnder = $0 }
            .scaleEffect(configuration.isPressed ? 0.96 : 1).animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// The last thing that was said, and by whom.
@MainActor
struct LiveWords: View {
    let desk: MenuBarDesk
    static var height: CGFloat { PanePlace.grown(20) }

    private var last: LiveTurn? {
        let transcription = desk.engine.transcription
        let segments = transcription.displaySegments.suffix(8).filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !segments.isEmpty else { return nil }
        return LiveTurn.make(Array(segments), speakers: desk.engine.liveSpeakers(of: Array(segments))).last
    }

    var body: some View {
        let turn = last, isLeftward = turn?.script.isRightToLeft == true
        HStack(spacing: 7) {
            if let turn {
                let who = turn.speaker == .you ? "You" : turn.speaker == .others ? "Others" : nil
                if let who { Text(who).fontWeight(.semibold).fixedSize() }
                // The end is what was said last, so the beginning is what is cut.
                Text(turn.text).lineLimit(1).truncationMode(.head).environment(\.layoutDirection, isLeftward ? .rightToLeft : .leftToRight)
            } else if let invented = desk.invented {
                Text("Others").fontWeight(.semibold).fixedSize()
                Text(invented).lineLimit(1)
            } else { Text("What is said appears here").foregroundStyle(Palette.quiet) }
            Spacer(minLength: 0)
        }
        .font(.sized(13)).frame(height: Self.height)
        .accessibilityElement(children: .combine)
    }
}

/// One line for a note. Afterwards Scribe writes under it what was said about it.
@MainActor
struct Jot: View {
    let desk: MenuBarDesk
    @State private var text = ""
    @State private var problem = false
    @FocusState private var isTyping: Bool

    private var hint: String { problem ? "That could not be saved. Try again" : desk.notedAt.map { "Noted at \(formatDuration(TimeInterval($0)))" } ?? "Jot something down" }

    var body: some View {
        HStack(spacing: Space.small) {
            Image(systemName: desk.notedAt != nil && text.isEmpty ? "checkmark" : "pencil.line").foregroundStyle(Palette.quiet).contentTransition(.symbolEffect(.replace)).frame(width: 16).accessibilityHidden(true)
            TextField("Jot something down", text: $text, prompt: Text(hint).foregroundStyle(Palette.quiet)).textFieldStyle(.plain).focused($isTyping).onSubmit(keep)
            if !text.isEmpty { Text("return").font(.sized(11, weight: .medium)).foregroundStyle(Palette.quiet).transition(.opacity).accessibilityHidden(true) }
        }
        .font(.sized(13)).padding(.horizontal, 11).frame(height: PanePlace.grown(36))
        .background(Palette.line.opacity(0.055), in: RoundedRectangle(cornerRadius: Space.medium, style: .continuous))
        .overlay { if isTyping { RoundedRectangle(cornerRadius: Space.medium, style: .continuous).strokeBorder(Palette.ink, lineWidth: 1.5) } }
        .help("A note for yourself. Afterwards Scribe writes under it what was said")
    }

    private func keep() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        problem = !desk.jot(text)
        if !problem { text = "" }
        isTyping = true
    }
}

/// Four things that are always there, and always in the same place.
@MainActor
struct Dock: View {
    let desk: MenuBarDesk

    private var engine: RecordingEngine { desk.engine }

    var body: some View {
        // The one with the long name is wider, and the others are alike.
        ProportionalRow(shares: [1, 1.5, 1, 1], spacing: 4) {
            DockButton(title: "Ask", isOn: desk.hand == .ask, help: "Ask about your meetings (A)") { desk.hand = desk.hand == .ask ? nil : .ask } picture: {
                Image(systemName: "magnifyingglass").font(.sized(11, weight: .semibold)).frame(width: 22, height: 22).overlay { PrismEdge(in: Circle()) }
            }
            DockButton(title: "Always Listening", isOn: engine.alwaysListening.mode.isArmed || desk.hand == .ear, help: "Listens all day, and keeps only conversations") { desk.hand = desk.hand == .ear ? nil : .ear } picture: {
                Image(systemName: engine.alwaysListening.mode.isArmed ? "ear.badge.waveform" : "ear").font(.sized(14, weight: .medium)).contentTransition(.symbolEffect(.replace))
            }
            DockButton(title: "Open", help: "Open Scribe") { desk.open(pane: engine.state.isActive ? "live" : "today") } picture: { Image(systemName: "macwindow").font(.sized(14, weight: .medium)) }
            Menu {
                if engine.isReadingScreen { Button("Stop Reading the Screen", systemImage: "text.viewfinder") { Task { await engine.stopReadingScreen() } }; Divider() }
                Button("Settings…") { desk.open(pane: "settings") }.keyboardShortcut(",")
                Button("Check for a New Version") { UpdateWatch.shared.look(byHand: true); engine.settings.settingsPane = "intelligence"; desk.open(pane: "settings") }
                Divider()
                Button("Quit Scribe") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: { DockLabel(title: "More", isOn: false) { Image(systemName: "ellipsis").font(.sized(15, weight: .semibold)) } }
                .menuStyle(.button).buttonStyle(SinkStyle()).menuIndicator(.hidden)
                .accessibilityElement(children: .ignore).accessibilityLabel("More").accessibilityAddTraits(.isButton)
        }
        .padding(.top, 9)
        .overlay(alignment: .top) { Rectangle().fill(Palette.line.opacity(0.09)).frame(height: 1).accessibilityHidden(true) }
    }
}

private struct ProportionalRow: Layout {
    var shares: [CGFloat], spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { CGSize(width: proposal.width ?? 300, height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0) }
    func placeSubviews(in box: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let one = (box.width - spacing * CGFloat(subviews.count - 1)) / shares.prefix(subviews.count).reduce(0, +)
        var x = box.minX
        for (view, share) in zip(subviews, shares) { view.place(at: CGPoint(x: x, y: box.minY), proposal: ProposedViewSize(width: one * share, height: box.height)); x += one * share + spacing }
    }
}

@MainActor
private struct DockButton<Picture: View>: View {
    var title: String
    var isOn = false
    var help: String
    var action: () -> Void
    @ViewBuilder var picture: Picture

    var body: some View {
        Button(action: action) { DockLabel(title: title, isOn: isOn) { picture } }.buttonStyle(SinkStyle()).help(help).accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

@MainActor
private struct DockLabel<Picture: View>: View {
    var title: String
    var isOn: Bool
    @ViewBuilder var picture: Picture
    @State private var isUnder = false

    var body: some View {
        VStack(spacing: 2) {
            picture.frame(height: 22)
            Text(title).font(.sized(11, weight: isOn ? .semibold : .medium)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(isOn || isUnder ? Palette.ink : Palette.quiet)
        .padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: PanePlace.grown(46))
        .background(Palette.line.opacity(isOn ? 0.10 : isUnder ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle()).onHover { isUnder = $0 }.animation(.easeOut(duration: 0.12), value: isUnder)
    }
}
