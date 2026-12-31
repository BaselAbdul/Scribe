import AppIntents
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI
import UIKit

/// The recording screen.
struct StandbyScreen: View {

    @Environment(RecordingEngine.self) private var engine
    @Environment(Settings.self) private var settings
    @Environment(HandoffPresenter.self) private var handoff
    @State private var hasWatchApp = false
    /// Whether the last mark landed. `markCurrentMoment` coalesces marks that
    /// are seconds apart, so a second tap can legitimately do nothing and the
    /// haptic should not claim otherwise.
    @State private var isShowingCustomTimeout = StandbyScreen.showsTimeoutEditorAtLaunch
    @State private var isConfirmingNeverTimeout = false
    /// The custom standby duration being edited, kept apart from the setting so
    /// that cancelling the sheet leaves the stored value alone.
    @State private var customHours = 1
    @State private var customMinutes = 0

    var body: some View {
        ScrollView { standby.card().padding(Space.card) }
            .background { Wash() }
            .navigationTitle("Watch Standby")
            // The standby card's two presentations hang here rather than on the
            // card, which is inside an `if`: a sheet attached to a view that
            // comes and goes is a sheet that can be dismissed by its own
            // presenter disappearing.
            .sheet(isPresented: $isShowingCustomTimeout) {
                StandbyTimeoutEditor(hours: $customHours, minutes: $customMinutes) { chosen in
                    settings.armedStandbyIdleTimeout = chosen
                }
            }
            // Confirmed rather than picked, and confirmed *before* it takes
            // effect. Every other row on that menu describes a microphone that
            // closes by itself; this one removes that, and the difference has
            // to be stated where the choice is made rather than discovered
            // from a flat battery.
            .confirmationDialog("Keep the microphone open until you turn it off?",
                                isPresented: $isConfirmingNeverTimeout,
                                titleVisibility: .visible) {
                Button("Never Turn Off", role: .destructive) {
                    settings.armedStandbyIdleTimeout = ArmedStandbyTimeout.never
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Standby will hold the microphone open with the orange dot "
                     + "lit for as long as your phone stays awake — through a "
                     + "locked screen, a pocket, and overnight — and only you can "
                     + "end it. Scribe will remind you after two hours and again "
                     + "after eight, but nothing will turn it off for you.")
            }
            .task {
                hasWatchApp = PhoneWatchLink.shared.isWatchAppInstalled
                applyDebugLaunchArguments()
            }
    }

    // MARK: Watch standby

    /// Arming and disarming, with the price written next to the switch.
    ///
    /// The cost is stated here rather than in Settings on purpose. Standby holds
    /// the microphone open, which drains the battery and lights the orange
    /// indicator for as long as it is on, and the moment to tell someone that is
    /// the moment they turn it on — not on a screen they visited once during
    /// setup. Every word below is load-bearing: without them this is a switch
    /// labelled "Standby" that quietly runs the microphone all afternoon.
    @ViewBuilder
    private var standby: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()

            HStack(alignment: .firstTextBaseline) {
                Label("Watch Standby", systemImage: "applewatch.radiowaves.left.and.right")
                    .font(.headline)
                Spacer()
                if engine.isArmed {
                    Text("On")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Palette.ink.opacity(0.25), in: Capsule())
                }
            }

            if engine.isArmed {
                // Said again, in the present tense, because this is the state
                // somebody might sit in for an hour without meaning to.
                Text("The microphone is open and the orange dot is lit. "
                     + (engine.state == .idle
                        ? "Nothing is being recorded — your watch can start a recording instantly."
                        : "This recording is being saved."))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if let remaining = engine.armedIdleRemaining {
                        Label("Turns itself off in \(formatDuration(remaining))",
                              systemImage: "timer")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    } else if engine.state != .idle {
                        Label("The countdown is paused while recording.",
                              systemImage: "timer")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else if settings.armedStandbyIdleTimeout == ArmedStandbyTimeout.never {
                        // The one armed state with nothing counting down, so it
                        // is the one that has to say so. Held open, and said in
                        // red rather than grey, because the absent safeguard is
                        // the whole of what is different about this state.
                        VStack(alignment: .leading, spacing: 2) {
                            Label("No automatic turn-off. This stays on until you "
                                  + "turn it off.", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Palette.ink)
                            if let since = engine.armedSince {
                                Text("Held for \(formatDuration(Date().timeIntervalSince(since))).")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }

                Button(role: .destructive) {
                    engine.disarm(reason: "Standby turned off.")
                } label: {
                    Label("Turn Standby Off", systemImage: "stop.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                Text("Lets you start a recording from your Apple Watch. iOS will "
                     + "not let Scribe switch the microphone on while it is closed, "
                     + "so Scribe holds it open for you instead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                standbyCost

                timeoutMenu

                Button {
                    engine.arm()
                } label: {
                    Label("Turn Standby On", systemImage: "applewatch")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.ink)
                // Arming needs the input node, and a running recording already
                // has it. Disabled rather than hidden, because a control that
                // vanishes while recording looks like a feature that broke.
                .disabled(!engine.canArm)

                if !engine.canArm, engine.state != .idle {
                    Text("Available when the recording has stopped.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    /// How long standby waits, and the two ways out of the list of numbers.
    ///
    /// A `Menu` of buttons rather than a `Picker`, for two reasons that a
    /// picker cannot give. It holds rows that are not values — "Custom…" opens
    /// a sheet and "Never" opens a confirmation — and it lets Never carry the
    /// destructive role, so the one choice that removes the safeguard is red
    /// in the list rather than looking like the longest number on it.
    private var timeoutMenu: some View {
        let current = settings.armedStandbyIdleTimeout
        return HStack(spacing: 8) {
            Text("Turn off after")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Menu {
                ForEach(ArmedStandbyTimeout.presets, id: \.self) { preset in
                    timeoutRow(preset, ArmedStandbyTimeout.label(preset))
                }
                // The user's own number, kept on the list while it is the one
                // in force. Without it a custom setting has no row to be
                // ticked and the menu looks like it forgot the choice.
                if !ArmedStandbyTimeout.isPreset(current), current != ArmedStandbyTimeout.never {
                    timeoutRow(current, ArmedStandbyTimeout.label(current))
                }
                Divider()
                Button("Custom…") {
                    let minutes = Int(((current > 0 ? current : ArmedStandbyTimeout.default)
                                       / 60).rounded())
                    customHours = minutes / 60
                    customMinutes = minutes % 60
                    isShowingCustomTimeout = true
                }
                Button(role: .destructive) {
                    isConfirmingNeverTimeout = true
                } label: {
                    if current == ArmedStandbyTimeout.never {
                        Label("Never", systemImage: "checkmark")
                    } else {
                        Text("Never")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(ArmedStandbyTimeout.label(current))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .font(.caption)
            }
            .accessibilityLabel("Turn standby off after \(ArmedStandbyTimeout.label(current))")
        }
    }

    private func timeoutRow(_ value: TimeInterval, _ title: String) -> some View {
        Button {
            settings.armedStandbyIdleTimeout = value
        } label: {
            if settings.armedStandbyIdleTimeout == value {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    /// The battery-and-orange-dot warning, in a voice that matches the number.
    ///
    /// The short settings keep the original sentence, which was written for a
    /// mode that turned itself off within the hour. Half a day of it is a
    /// different commitment and reads differently; no automatic turn-off at all
    /// is a different commitment again. Scaling the warning is the only way the
    /// card can offer twelve hours and still be telling the truth.
    @ViewBuilder
    private var standbyCost: some View {
        let timeout = settings.armedStandbyIdleTimeout
        if timeout == ArmedStandbyTimeout.never {
            Label("No automatic turn-off: the microphone stays open and the "
                  + "orange dot stays lit until you come back and turn Standby "
                  + "off yourself.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.ink)
        } else if ArmedStandbyTimeout.isLong(timeout) {
            Label("Holds the microphone for up to \(ArmedStandbyTimeout.label(timeout)). "
                  + "The orange dot stays lit and the battery drains for the whole "
                  + "of it, whether or not you record anything.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.ink)
        } else {
            Label("Uses extra battery and keeps the orange microphone dot lit "
                  + "the whole time it is on.", systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(Palette.ink)
        }
    }

    // MARK: Debug launch arguments

    /// Setting the standby timeout, and opening the sheet that sets it, from
    /// the command line.
    ///
    /// The same mechanism and the same justification as
    /// `RootView.TabIdentifier.initialFromLaunchArguments`, and needed more
    /// sharply here: a physical phone accepts no synthetic taps. `devicectl`
    /// installs, launches and screenshots and that is the whole of it, so a
    /// control that only appears after a button is pressed cannot otherwise be
    /// looked at on the device it ships to — and the last regression on this
    /// screen was one the compiler and the tests both passed.
    ///
    /// Deliberately the real path rather than a shortcut around it: the
    /// timeout is assigned exactly as the sheet's Done button assigns it, so
    /// what a screenshot then shows is the clamping, the persistence and the
    /// rendering the user will get, not a debug approximation of them.
    ///
    /// The arguments go after a bare `--`, and that is not stylistic:
    /// `devicectl`'s own parser reads a leading single dash as a cluster of
    /// its short options and rejects `-ScribeStandbyTimeout` for the `-t` in
    /// the middle of it.
    ///
    ///     xcrun devicectl device process launch --device <udid> \
    ///         com.scribe.mobile -- -ScribeStandbyTimeout 5400
    ///     xcrun devicectl device process launch --device <udid> \
    ///         com.scribe.mobile -- -ScribeStandbyEditor 1
    ///
    /// `ScribeAssumeWatchApp` shows the card where no watch is paired, which
    /// is what makes the menu reachable in a simulator.
    ///
    /// Compiled out of release builds, where a launch argument that changes how
    /// long the microphone stays open would be a way in rather than a tool.
    private func applyDebugLaunchArguments() {
        #if DEBUG
        // Presence first, then `double(forKey:)`: the argument domain stores
        // `-key value` as a string, so asking for the object and casting it to
        // a Double gets nil for a number that is plainly there.
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "ScribeStandbyTimeout") != nil {
            settings.armedStandbyIdleTimeout = defaults.double(forKey: "ScribeStandbyTimeout")
        }
        // The card is only shown to people who own the watch it exists for,
        // which means a simulator never shows it — and a simulator is the only
        // iOS surface here that can be clicked by a script. Without this the
        // menu could be read in the source and photographed nowhere.
        if defaults.bool(forKey: "ScribeAssumeWatchApp") { hasWatchApp = true }
        #endif
    }

    fileprivate static var showsTimeoutEditorAtLaunch: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "ScribeStandbyEditor")
        #else
        false
        #endif
    }
}

private struct StandbyTimeoutEditor: View {

    @Binding var hours: Int
    @Binding var minutes: Int
    let onSave: (TimeInterval) -> Void

    @Environment(\.dismiss) private var dismiss

    private static let maximumHours = Int(ArmedStandbyTimeout.maximum / 3600)

    private var total: TimeInterval { TimeInterval(hours * 3600 + minutes * 60) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                HStack(spacing: 0) {
                    Picker("Hours", selection: $hours) {
                        ForEach(0...Self.maximumHours, id: \.self) { Text("\($0) h").tag($0) }
                    }
                    .pickerStyle(.wheel)
                    .frame(maxWidth: .infinity)
                    .clipped()

                    Picker("Minutes", selection: $minutes) {
                        ForEach(0..<60, id: \.self) { Text("\($0) min").tag($0) }
                    }
                    .pickerStyle(.wheel)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    // At the ceiling there are no minutes left to add, so the
                    // wheel is frozen at zero rather than allowed to spin up a
                    // value that would be clamped back down behind the user.
                    .disabled(hours == Self.maximumHours)
                }
                .onChange(of: hours) { _, new in
                    if new == Self.maximumHours { minutes = 0 }
                }

                VStack(spacing: 8) {
                    if total > 0 {
                        Text("Standby turns itself off after "
                             + ArmedStandbyTimeout.label(total) + ".")
                            .font(.callout)
                        if ArmedStandbyTimeout.isLong(total) {
                            Label("The orange microphone dot stays lit and the "
                                  + "battery drains for the whole of it, whether "
                                  + "or not you record anything.",
                                  systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(Palette.ink)
                        }
                    } else {
                        Text("Pick at least one minute.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Text("Up to \(ArmedStandbyTimeout.label(ArmedStandbyTimeout.maximum)). "
                         + "For longer than that, choose Never on the menu — it is a "
                         + "bigger commitment than a longer number and it says so.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)

                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("Turn Off After")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSave(ArmedStandbyTimeout.clamp(total))
                        dismiss()
                    }
                    .disabled(total <= 0)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// The long-form version of the caption under the level meter.
struct MicrophoneScopeExplanation: View {

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Why") {
                    Text("iOS gives an app its own audio and the microphone, and "
                         + "nothing else. There is no API — public or private, "
                         + "entitlement or not — that lets one app record what "
                         + "another app is playing. This is a sandbox boundary, "
                         + "not a permission you can grant.")
                    Text("So on a call, Scribe records you directly and the other "
                         + "participants as they come out of the earpiece or "
                         + "speaker and back in through the microphone. Your voice "
                         + "will be clear; theirs will sound like a room.")
                }
                Section("What actually helps") {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use speakerphone").font(.headline)
                            Text("The loudspeaker is far louder than the earpiece, "
                                 + "so the far end reaches the microphone at a "
                                 + "usable level. Put the phone on the table rather "
                                 + "than holding it.")
                        }
                    } icon: {
                        Image(systemName: "speaker.wave.2.fill")
                    }
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Record on the Mac instead").font(.headline)
                            Text("macOS does allow system-audio capture, so Scribe "
                                 + "on a Mac records both sides of a call as "
                                 + "separate clean tracks. If the meeting matters "
                                 + "and you have the choice, record it there.")
                        }
                    } icon: {
                        Image(systemName: "desktopcomputer")
                    }
                }
                Section {
                    Text("Recordings made here are microphone-only, and each one "
                         + "records that fact, so a session opened on the Mac "
                         + "later reads as a deliberate choice rather than a "
                         + "recording with a missing track.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Microphone only")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
