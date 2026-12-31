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
            Image(systemName: engine.state == .paused ? "pause.circle" : "record.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                .symbolEffect(.pulse, isActive: engine.state == .recording)
            Text(formatDuration(engine.mediaElapsed)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            LevelBars(level: max(engine.micLevel, engine.systemLevel), isLive: engine.state == .recording)
            if let remaining = engine.remaining {
                Text("\(formatDuration(remaining)) left").font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.quiet)
            }
        }
        .padding(.horizontal, 10)
        .fixedSize()
        .help("You: \(engine.microphoneSuspensionNote ?? "being recorded"). Others: \(engine.systemAudioActive ? "being recorded" : "nothing is playing").")
        .accessibilityElement()
        .accessibilityLabel("\(engine.state.label), \(formatDuration(engine.mediaElapsed))")
    }
}

/// Five bars that move with the sound, which is how somebody knows it is working.
struct LevelBars: View {
    var level: Float
    var isLive: Bool
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                // The middle ones move most, the way a voice looks.
                let weight = [0.45, 0.8, 1, 0.7, 0.4][index]
                Capsule().fill(isLive ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .frame(width: 2.5, height: isLive ? 4 + CGFloat(level.squareRoot()) * 14 * weight : 4)
            }
        }
        .frame(width: 22, height: 18)
        .animation(isStill ? nil : .easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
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
