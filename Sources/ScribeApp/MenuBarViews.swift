import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// What the user sees in the menu bar without opening anything: the state, and
/// the running time while there is one. A recording that is easy to forget
/// about is a recording that eats the disk.
@MainActor
struct MenuBarLabel: View {

    let engine: RecordingEngine

    var body: some View {
        // Always Listening wins the label whenever it is armed, including while
        // it is recording. An always-on microphone is the single most important
        // thing this app can be doing, and it is the thing the user is least
        // able to verify any other way, so it is never allowed to hide behind
        // an ordinary recording indicator.
        // `yielding` is the exception: the mode is armed but has stood aside for
        // a recording the user started, so the honest label is that recording's
        // own — complete with its running time — rather than an ear that would
        // imply the mode is the thing holding the microphone.
        if engine.alwaysListening.mode.isArmed, engine.alwaysListening.mode != .yielding {
            HStack(spacing: 4) {
                Image(systemName: alwaysListeningSymbol)
                if engine.alwaysListening.mode.isCapturing {
                    Text(formatDuration(engine.mediaElapsed))
                        .monospacedDigit()
                }
            }
            .accessibilityLabel("Always Listening: \(engine.alwaysListening.statusLine)")
        } else {
            switch engine.state {
            case .idle, .stopping:
                Image(systemName: engine.state.menuBarSymbol).accessibilityLabel("Scribe, \(engine.state.label)")
            case .recording, .paused:
                HStack(spacing: 4) {
                    // A pending stop displaces the elapsed time rather than
                    // sitting beside it. This is the only surface guaranteed to
                    // be on screen when a call ends — the window is behind
                    // Teams and a notification may have been swiped away — so
                    // it carries the one fact that is about to change, not the
                    // one that has been true all meeting.
                    if let remaining = engine.meetingEndCountdownRemaining {
                        Image(systemName: "stop.circle")
                        Text("Stopping \(formatDuration(max(0, remaining.rounded())))")
                            .monospacedDigit()
                    } else {
                        Image(systemName: engine.state.menuBarSymbol)
                        Text(formatDuration(engine.mediaElapsed))
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    /// Four distinguishable shapes rather than four colours.
    ///
    /// A menu bar extra's label is template-rendered, so tint is not reliably
    /// available and cannot be the thing carrying the meaning — and the states
    /// that must not be confused are "armed and recording you" against "armed
    /// and not recording you", which is exactly the distinction a colour-blind
    /// or a dark-menu-bar user would lose.
    private var alwaysListeningSymbol: String {
        switch engine.alwaysListening.mode {
        // `saving` keeps the recording shape: the container is still being
        // closed, so "it is recording you" is still the truthful answer.
        case .capturing, .saving: "record.circle.fill"
        case .paused: "pause.circle.fill"
        case .blocked: "exclamationmark.triangle.fill"
        case .listening, .off, .yielding: "ear.fill"
        }
    }
}

/// The primary control surface.
@MainActor
struct MenuBarPanel: View {

    let engine: RecordingEngine
    let assistant: Assistant

    @Environment(\.openWindow) private var openWindow

    private var isLive: Bool { engine.state == .recording || engine.state == .paused }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            hero
            if isLive { liveControls } else { due }
            messages
            if engine.diskGuard.level != .ok { disk }
            Divider().opacity(0.6)
            AlwaysListeningSection(engine: engine)
            Divider().opacity(0.6)
            footer
        }
        .padding(Space.large)
        .frame(width: 320)
    }

    /// The one thing this is opened for.
    private var hero: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.state == .idle ? "Ready" : engine.state.label).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.quiet)
                    Text(isLive ? formatDuration(engine.mediaElapsed) : "Record a meeting").font(isLive ? .system(size: 34, weight: .light, design: .rounded) : .system(size: 20, weight: .semibold, design: .serif)).monospacedDigit()
                }
                Spacer()
                if isLive { LevelBars(level: max(engine.micLevel, engine.systemLevel), isLive: engine.state == .recording).scaleEffect(1.5).padding(.trailing, 6) }
            }
            Group {
                if engine.state == .idle { Button { engine.start() } label: { Label("Record", systemImage: "record.circle").frame(maxWidth: .infinity) } } else {
                    Button { engine.stop() } label: { Label(engine.state == .stopping ? "Saving…" : "Stop", systemImage: "stop.fill").frame(maxWidth: .infinity) }.disabled(!engine.state.canStop)
                }
            }
            .buttonStyle(.ink).controlSize(.extraLarge)
            timer
        }
    }

    private var timer: some View {
        HStack {
            Picker("Stops", selection: Binding(get: { engine.settings.autoStopAfter }, set: { engine.setAutoStop($0) })) {
                Text("When I stop it").tag(TimeInterval?.none)
                Text("After 15 minutes").tag(TimeInterval?.some(900))
                Text("After 30 minutes").tag(TimeInterval?.some(1_800))
                Text("After 1 hour").tag(TimeInterval?.some(3_600))
                Text("After 2 hours").tag(TimeInterval?.some(7_200))
            }
            Spacer()
            if let remaining = engine.remaining { Text("\(formatDuration(remaining)) left").quiet().monospacedDigit() }
        }
    }

    private var liveControls: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            HStack(spacing: Space.small) {
                control(engine.state == .paused ? "Resume" : "Pause", engine.state == .paused ? "play.fill" : "pause.fill") { if engine.state == .paused { engine.resume() } else { engine.pause() } }
                control(engine.isMicrophoneMuted ? "Unmute" : "Mute", engine.isMicrophoneMuted ? "mic.slash.fill" : "mic") { engine.toggleMicrophoneMute() }.disabled(!engine.settings.micEnabled)
                control(engine.currentMarkers.isEmpty ? "Mark" : "Mark (\(engine.currentMarkers.count))", "bookmark") { engine.markCurrentMoment(source: .mac) }.help("Option-Command-M does the same from any app.")
            }
            if engine.isReadingScreen { Button("Stop Reading the Screen", systemImage: "text.viewfinder") { Task { await engine.stopReadingScreen() } } }
            // Each side by itself, so that a call that is not being heard is noticed
            // while it can still be put right.
            LevelMeter(title: "You", systemImage: AudioSource.microphone.symbol, level: engine.micLevel, isEnabled: engine.settings.micEnabled, suspendedNote: engine.microphoneSuspensionNote)
            LevelMeter(title: "The others", systemImage: AudioSource.systemAudio.symbol, level: engine.systemLevel, isEnabled: engine.settings.systemAudioEnabled)
            if let notice = engine.trackNotice {
                Label(notice.advice, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Palette.attention).fixedSize(horizontal: false, vertical: true)
            } else if engine.settings.systemAudioEnabled, !engine.systemAudioActive {
                Label("The others are not being heard. Check that the call is playing on this Mac.", systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Palette.attention).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func control(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { VStack(spacing: 4) { Image(systemName: symbol).font(.system(size: 15)); Text(title).font(.system(size: 11)) }.frame(maxWidth: .infinity, minHeight: 38) }
            .disabled(engine.state == .stopping)
    }

    @ViewBuilder private var due: some View {
        let today = TodayModel.make(promises: assistant.promises, hasInsights: !assistant.insights.isEmpty, unread: 0)
        if !assistant.insights.isEmpty {
            Button {
                engine.settings.selectedPane = "today"
                NSApp.setActivationPolicy(.regular)
                openWindow(id: WindowID.main)
                NSApp.activate()
            } label: {
                HStack { Image(systemName: "sun.max"); Text(today.headline); Spacer(); Image(systemName: "chevron.right").foregroundStyle(.tertiary) }.font(.system(size: 13)).frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }


    private var disk: some View {
        HStack(spacing: 6) {
            Image(systemName: diskSymbol)
                .foregroundStyle(diskTint)
            Text("\(engine.diskGuard.formattedAvailable) free")
            Text("· about \(Format.hours(estimatedHours)) of recording")
                .foregroundStyle(Palette.quiet)
            Spacer(minLength: 0)
        }
        .font(.caption)
    }

    private var estimatedHours: Double {
        // The engine always writes the mix in addition to whichever sources
        // are enabled, so the mix counts as one of them.
        let sources = 1
            + (engine.settings.micEnabled ? 1 : 0)
            + (engine.settings.systemAudioEnabled ? 1 : 0)
        return engine.diskGuard.estimatedHoursRemaining(
            bitRatePerSource: engine.settings.bitRatePerSource,
            sources: sources)
    }

    private var diskSymbol: String {
        switch engine.diskGuard.level {
        case .ok: "internaldrive"
        case .warning, .critical: "exclamationmark.triangle.fill"
        }
    }

    private var diskTint: Color {
        switch engine.diskGuard.level {
        case .ok: .secondary
        case .warning: Palette.ink
        case .critical: Palette.ink
        }
    }

    // MARK: Messages

    @ViewBuilder
    private var messages: some View {
        if let status = engine.statusMessage {
            message(status, symbol: "info.circle", tint: Palette.ink)
        }
        if let error = engine.lastError {
            message(error, symbol: "exclamationmark.octagon.fill", tint: Palette.ink)
        }
    }

    private func message(_ text: String, symbol: String, tint: Color) -> some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.caption)
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button("Open Scribe") {
                NSApp.setActivationPolicy(.regular)
                openWindow(id: WindowID.main)
                NSApp.activate()
            }
            Spacer()
            Button("Quit") {
                NSApp.terminate(nil)
            }
        }
    }
}
