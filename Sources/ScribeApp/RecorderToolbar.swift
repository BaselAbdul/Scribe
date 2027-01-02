import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Recording, in the window's toolbar.
///
/// Record and Stop are one button in one place, because the moment somebody needs
/// Stop is not the moment to look for it. The rest appears beside it only while
/// there is something for it to act on.
@MainActor
struct RecorderToolbar: ToolbarContent {
    let engine: RecordingEngine

    private var isLive: Bool { engine.state == .recording || engine.state == .paused }

    var body: some ToolbarContent {
        // Keeps everything here at the far end, now that there is no title to do it.
        if #available(macOS 26, *) { ToolbarSpacer(.flexible, placement: .primaryAction) } else { ToolbarItem(placement: .principal) { Spacer() } }
        if isLive {
            ToolbarItem(placement: .primaryAction) { RecorderStatus(engine: engine) }
            if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Mark Moment", systemImage: "bookmark") { engine.markCurrentMoment() }
                    .help("Mark this moment, so you can find it again (⌘D)")
                Button(engine.isMicrophoneMuted ? "Unmute" : "Mute", systemImage: engine.isMicrophoneMuted ? "mic.slash.fill" : "mic") { engine.toggleMicrophoneMute() }
                    .help(engine.isMicrophoneMuted ? "Record your voice again" : "Leave your voice out. The others are still recorded")
                    .disabled(!engine.settings.micEnabled)
                Button(engine.state == .paused ? "Resume" : "Pause", systemImage: engine.state == .paused ? "play.fill" : "pause.fill") {
                    if engine.state == .paused { engine.resume() } else { engine.pause() }
                }
                .help(engine.state == .paused ? "Carry on recording" : "Stop recording for a moment")
            }
            if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        }
        if engine.state == .idle {
            ToolbarItem(placement: .primaryAction) {
                Menu("Recording Options", systemImage: "slider.horizontal.3") { RecordingOptions(engine: engine) }.menuIndicator(.hidden).help("What the next recording will do")
            }
        }
        // In the satin of the ribbon, and so without the toolbar's own glass under it.
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) { RecordButton(engine: engine) }.sharedBackgroundVisibility(.hidden)
        } else { ToolbarItem(placement: .primaryAction) { RecordButton(engine: engine) } }
    }
}

/// What is being heard, for how long.
@MainActor
struct RecorderStatus: View {
    let engine: RecordingEngine

    var body: some View {
        HStack(spacing: Space.small) {
            // Filled and beating while it records, and open while it does not.
            if engine.state == .paused { Image(systemName: "pause.circle").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink) } else { BeatingDot() }
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Text(formatDuration(engine.elapsedNow)).font(.system(size: 13, weight: .semibold)).monospacedDigit().accessibilityLabel("\(engine.state.label), \(formatDuration(engine.elapsedNow))")
            }
            LevelBars(engine: engine, isLive: engine.state == .recording)
            if let limit = engine.settings.autoStopAfter, limit > 0 {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in Text("\(formatDuration(max(0, limit - engine.elapsedNow))) left").font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.quiet) }
            }
        }
        .padding(.horizontal, 10)
        .fixedSize()
        .help("You: \(engine.microphoneSuspensionNote ?? "being recorded"). Others: \(engine.systemAudioActive ? "being recorded" : "nothing is playing").")
        .accessibilityElement(children: .combine)
    }
}

/// Five bars that move with the sound, which is how somebody knows it is working.
///
/// Layers, which look at the sound by themselves and are moved by the system. As views they made
/// the whole window draw itself again for every picture on the screen, and that took half a
/// processor core for as long as it recorded.
struct LevelBars: NSViewRepresentable {
    let engine: RecordingEngine
    var isLive: Bool
    @Environment(\.accessibilityReduceMotion) private var isStill

    func makeNSView(context: Context) -> Bars { Bars(engine) }
    func updateNSView(_ view: Bars, context: Context) { view.follow(isLive, isStill: isStill) }
    static func dismantleNSView(_ view: Bars, coordinator: ()) { view.follow(false, isStill: true) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Bars, context: Context) -> CGSize? { CGSize(width: 22, height: 18) }

    final class Bars: NSView {
        private let bars = (0..<5).map { _ in CALayer() }
        /// The middle ones move most, the way a voice looks.
        private static let weights: [CGFloat] = [0.45, 0.8, 1, 0.7, 0.4]
        private var isLive = false, isStill = false
        private let engine: RecordingEngine
        private var timer: Timer?
        private var level: Float = 0

        init(_ engine: RecordingEngine) {
            self.engine = engine
            super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 18))
            wantsLayer = true
            for (i, bar) in bars.enumerated() {
                bar.bounds = CGRect(x: 0, y: 0, width: 2.5, height: 4)
                bar.position = CGPoint(x: 2 + 1.25 + CGFloat(i) * 4.5, y: 9)
                bar.cornerRadius = 1.25
                layer?.addSublayer(bar)
            }
            colour()
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError("not from a file") }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); colour() }

        private func colour() { effectiveAppearance.performAsCurrentDrawingAppearance { let colour = (isLive ? NSColor.labelColor : .tertiaryLabelColor).cgColor; bars.forEach { $0.backgroundColor = colour } } }

        func follow(_ isLive: Bool, isStill: Bool) {
            self.isStill = isStill
            if isLive != self.isLive { self.isLive = isLive; level = 0; colour() }
            guard isLive != (timer != nil) else { return show() }
            timer?.invalidate()
            timer = nil
            if isLive {
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
            show()
        }

        private func look() {
            let now = engine.currentRMS
            level = min(1, max(max(now.you, now.others) * 4, level * 0.6))
            // Nobody sees it in a window that is covered or put away.
            if window?.occlusionState.contains(.visible) == true { show() }
        }

        private func show() {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setDisableActions(isStill)
            for (bar, weight) in zip(bars, Self.weights) { bar.bounds.size.height = isLive ? 4 + CGFloat(level.squareRoot()) * 14 * weight : 4 }
            CATransaction.commit()
        }
    }
}

/// A full ring that beats once in a while, for as long as it records. The system does the beating.
struct BeatingDot: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var isStill

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView(image: NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .semibold)) ?? NSImage())
        view.contentTintColor = .labelColor
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        return view
    }
    func updateNSView(_ view: NSImageView, context: Context) {
        view.layer?.removeAnimation(forKey: "beat")
        guard !isStill else { return }
        let beat = CABasicAnimation(keyPath: "opacity")
        beat.fromValue = 1; beat.toValue = 0.35
        beat.duration = 0.9; beat.autoreverses = true; beat.repeatCount = .infinity
        beat.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        view.layer?.add(beat, forKey: "beat")
    }
}

@MainActor
struct RecordButton: View {
    let engine: RecordingEngine

    var body: some View {
        Group {
            if engine.state == .idle {
                Button { engine.start() } label: { Label("Record", systemImage: "record.circle").labelStyle(.titleAndIcon) }
                    .help("Start recording this meeting (⌘R)")
            } else {
                Button { engine.stop() } label: { Label(engine.state == .stopping ? "Saving…" : "Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon) }
                    .disabled(!engine.state.canStop)
                    .help("Stop recording and save it (⌘.)")
            }
        }
        .buttonStyle(.ink).controlSize(.large)
    }
}

/// What the next recording will do.
@MainActor
struct RecordingOptions: View {
    let engine: RecordingEngine

    var body: some View {
        @Bindable var settings = engine.settings
        Picker("Stop By Itself", selection: Binding(get: { settings.autoStopAfter }, set: { engine.setAutoStop($0) })) {
            Text("When I Stop It").tag(TimeInterval?.none)
            ForEach([15, 30, 60, 120], id: \.self) { minutes in
                Text(minutes < 60 ? "After \(minutes) Minutes" : minutes == 60 ? "After 1 Hour" : "After \(minutes / 60) Hours").tag(TimeInterval?.some(Double(minutes) * 60))
            }
        }
        Divider()
        Toggle("Record My Voice", isOn: $settings.micEnabled)
        Toggle("Record the Others", isOn: $settings.systemAudioEnabled)
        Toggle("Read the Screen", isOn: $settings.screenTextEnabled)
    }
}
