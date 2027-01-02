import SwiftUI

/// The whole watch interface.
///
/// Ordered by what the user came to find out. The state and the elapsed media
/// time are at the top because "is it still recording, and how long" is the
/// question that made them raise their wrist; the transport is under it; and the
/// result of the last command is at the bottom but never truncated, because a
/// command that failed is the one thing here that the user has to act on.
struct WatchRootView: View {
    enum Page: Hashable { case listen, phone }
    #if DEBUG
    @State private var page = UserDefaults.standard.bool(forKey: "ShowPhone") ? Page.phone : .listen
    #else
    @State private var page = Page.listen
    #endif

    var body: some View {
        TabView(selection: $page) {
            NavigationStack { ListenScreen() }.tag(Page.listen)
            NavigationStack { PhoneRemoteScreen() }.tag(Page.phone)
        }
        .tabViewStyle(.verticalPage)
    }
}

/// Runs the recorder on the phone, for when its microphone is the better placed one.
struct PhoneRemoteScreen: View {

    @Environment(WatchRemote.self) private var remote

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                header
                // A clock that stands at nothing says nothing.
                if remote.hasHeardFromPhone, remote.snapshot.state != .idle { elapsed }
                // Only when the state behind it is fresh. A meter drawn from a
                // snapshot half a minute old says nothing about whether the
                // microphone is hearing anything now, and a stale meter is
                // indistinguishable from a live one.
                if remote.snapshot.state == .recording, remote.isConfirmed {
                    levelMeter(remote.snapshot.micLevel)
                }
                if showsStandbyBanner { standbyBanner }
                transport
                activity
            }
            .padding(.leading, 4).padding(.trailing, 8)
        }
        .navigationTitle("iPhone")
        .containerBackground(for: .navigation) { WatchWash() }
        // Polled for as long as this screen is up, and stopped by the task being
        // cancelled when it is not. The first pass is the one that matters most:
        // the application context the watch is holding can be arbitrarily old,
        // because the phone only pushes on state changes, and "no change since
        // yesterday" is indistinguishable from "no contact since yesterday"
        // without asking.
        .task { await remote.pollWhileVisible() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(stateTint)
                .frame(width: 8, height: 8)
            Text(stateLabel)
                .font(.headline)
                .foregroundStyle(stateTint)
            Spacer()
        }
    }

    private var stateLabel: String {
        guard remote.hasHeardFromPhone else { return "No answer yet" }
        switch remote.snapshot.state {
        // Deliberately "Ready", not "Standby" or anything that could be read as
        // capturing. The banner below explains what standby is; the headline's
        // job is to be unmistakable at a glance, and the only glanceable
        // distinction that matters is recording versus not.
        case .idle: return remote.snapshot.isArmed ? "Ready" : "Not recording"
        case .recording: return "Recording"
        case .paused: return remote.snapshot.awaitingManualResume ? "Interrupted" : "Paused"
        case .stopping: return "Saving"
        }
    }

    private var stateTint: Color {
        guard remote.hasHeardFromPhone else { return .secondary }
        switch remote.snapshot.state {
        case .idle: return remote.snapshot.isArmed ? .primary : .secondary
        case .recording: return .primary
        case .paused: return .secondary
        case .stopping: return .secondary
        }
    }

    // MARK: Elapsed

    /// The media clock, ticking locally.
    ///
    /// `TimelineView` rather than a `Timer`, so the redraws stop when the wrist
    /// drops without anything having to notice. The number itself is
    /// extrapolated from the last snapshot rather than requested every second:
    /// asking the phone once a second for a number the watch can compute would
    /// keep both radios awake for the length of a meeting.
    private var elapsed: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 2) {
                Text(WatchLink.formatDuration(remote.displayElapsed(at: context.date)))
                    .font(.system(size: 40, weight: .light, design: .rounded))
                    .monospacedDigit()
                    // Dimmed as well as frozen. A stopped counter alone reads as
                    // a recording that ended; a dim stopped counter with the
                    // caption under it reads as what it is — a number nobody can
                    // vouch for at the moment.
                    .foregroundStyle(remote.hasHeardFromPhone && remote.isConfirmed
                                     ? .primary : .secondary)
                Text("recorded")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                // Only when it is real. Showing "paused 0:00" on an idle
                // recorder would be noise, and Scribe shows this divergence on
                // the phone for a reason — a recording that lost four minutes
                // must not look like one that did not.
                if remote.snapshot.pausedDuration >= 1 {
                    Label(WatchLink.formatDuration(remote.snapshot.pausedDuration),
                          systemImage: "pause.circle")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                if !remote.isConfirmed, remote.hasHeardFromPhone {
                    Text(staleCaption)
                        .font(.caption2)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Why the number above has stopped moving.
    ///
    /// Names the cause when it is known, because "out of range" and "the phone
    /// has gone quiet" call for different things from the user: one is solved by
    /// walking back to the phone, the other by looking at it.
    private var staleCaption: String {
        let age = Int(Date().timeIntervalSince(remote.receivedAt))
        let phrase = age < 120 ? "\(age) seconds ago" : "\(age / 60) minutes ago"
        return remote.isReachable ? "As it was \(phrase)" : "Too far from your iPhone. As it was \(phrase)"
    }

    // MARK: Standby

    /// Shown whenever the phone is holding the microphone, including during a
    /// recording that standby made possible.
    private var showsStandbyBanner: Bool {
        remote.hasHeardFromPhone && remote.snapshot.isArmed && remote.isConfirmed
    }

    /// Says what standby is, and — more importantly — what it is not.
    ///
    /// The wording carries the whole distinction. "Standby" alone would be read
    /// as "recording" by anybody glancing at a wrist, so the second line says
    /// outright that nothing is being saved, and the meter under it proves the
    /// microphone is genuinely open rather than merely claimed to be. Armed and
    /// recording are two different states of the same hardware and this is the
    /// only place on the watch where both can be true at once.
    private var standbyBanner: some View {
        VStack(spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: "dot.radiowaves.left.and.right")
                Text("Your iPhone is waiting")
                    .font(.caption.weight(.semibold))
                Spacer()
                if let remaining = remote.snapshot.armed?.idleRemaining, remaining > 0 {
                    Text(WatchLink.formatDuration(remaining))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.primary)

            Text(remote.snapshot.state == .recording
                 ? "This recording is being saved."
                 : "Nothing is being recorded until you press Record.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Only when idle: during a recording the meter above is the real
            // one and two meters would be a puzzle rather than information.
            if remote.snapshot.state == .idle, let level = remote.snapshot.armed?.level {
                levelMeter(level)
            }
        }
        .padding(6)
        .background(WatchPalette.porcelain.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Level

    /// Doing a job rather than decorating one: a flat meter on a recording that
    /// the phone says is running is how a phone in a bag, or a microphone that
    /// was handed to another app, looks from the wrist.
    private func levelMeter(_ level: Float) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(WatchPalette.porcelain)
                    .frame(width: max(0, min(1, CGFloat(level))) * geometry.size.width)
            }
        }
        .frame(height: 6)
        .padding(.horizontal, 8)
    }

    // MARK: Transport

    @ViewBuilder
    private var transport: some View {
        switch remote.snapshot.state {
        case .idle:
            VStack(spacing: 6) {
                button("Record", systemImage: "mic.fill", tint: WatchPalette.porcelain, command: .start)
                // The caption, not the button, carries the honesty. Disabling
                // Record would be worse than useless: this snapshot can be
                // seconds or minutes old, the phone may have been picked up
                // since, and a button that refuses to try would be wrong exactly
                // when the user needs it. So the tap is always allowed and the
                // caption says what to expect — and if it does fail, the phone's
                // own reply replaces this text with what to do about it.
                // An unreachable phone outranks the standby advice: telling
                // someone to open Scribe on a phone the watch cannot even see
                // sends them to fix the wrong thing.
                if remote.hasHeardFromPhone, !remote.isConfirmed {
                    deliveryWarning
                } else if let caption = startExpectation {
                    Text(caption)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if remote.snapshot.isArmed {
                    // One tap, from either device, as promised. Sits under
                    // Record rather than beside it because releasing the
                    // microphone is not a transport control and should not be
                    // reachable by a mis-aimed thumb going for Record.
                    button("Stop Waiting", systemImage: "stop.circle",
                           tint: .secondary, command: .disarm)
                }
            }
        case .recording:
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    button("Pause", systemImage: "pause.fill", tint: .secondary, command: .pause)
                    button("Stop", systemImage: "stop.fill", tint: .secondary, command: .stop)
                }
                deliveryWarning
            }
        case .paused:
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    button("Resume", systemImage: "play.fill", tint: WatchPalette.porcelain, command: .resume)
                    button("Stop", systemImage: "stop.fill", tint: .secondary, command: .stop)
                }
                deliveryWarning
            }
        case .stopping:
            // No transport at all rather than a disabled one. A greyed-out Stop
            // beside the word "Saving" invites the user to keep pressing it.
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Saving the recording…").font(.caption2)
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// Said before the tap, not after it.
    ///
    /// The buttons stay live deliberately — the link may well be back by the time
    /// a thumb arrives, and a Stop that refuses to try is wrong exactly when
    /// somebody needs to stop a recording. But leaving them looking ordinary
    /// while the phone is unreachable invites the worst outcome this remote has:
    /// a user who taps Stop, sees nothing contradict them, and walks away
    /// believing a recording ended when it is still running. If a command does go
    /// undelivered it still reports failure rather than success; this is the
    /// warning that comes first.
    @ViewBuilder
    private var deliveryWarning: some View {
        if remote.hasHeardFromPhone, !remote.isConfirmed {
            Text(remote.isReachable
                 ? "Your iPhone does not answer. This may not reach it."
                 : "Your iPhone is too far away. This will not reach it.")
                .font(.caption2)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func button(_ title: String,
                        systemImage: String,
                        tint: Color,
                        command: WatchLink.Command) -> some View {
        Button {
            remote.send(command)
        } label: {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .frame(maxWidth: .infinity)
        }
        .tint(tint)
        .disabled(isSending)
    }

    /// What Record is likely to do, said before it is pressed.
    ///
    /// Three cases, because they need three different actions from the user.
    /// Armed is the one where the wrist is genuinely enough. A phone that was in
    /// the foreground when it last spoke can activate a session, so Record
    /// should work without comment. Otherwise iOS will refuse — verified on
    /// device — and the useful thing to say is how to make it stop refusing,
    /// which is arming standby rather than merely opening the app once.
    private var startExpectation: String? {
        guard remote.hasHeardFromPhone else { return nil }
        if remote.snapshot.isArmed { return nil }
        if remote.snapshot.phoneWasForeground, remote.isConfirmed { return nil }
        return "Scribe is closed on your iPhone. Open it there, or let this watch listen."
    }

    private var isSending: Bool {
        if case .sending = remote.activity { return true }
        return false
    }

    // MARK: Activity

    /// The result of the last command, and the only part of this screen that is
    /// allowed to persist until the user deals with it.
    @ViewBuilder
    private var activity: some View {
        switch remote.activity {
        case .idle:
            if !remote.hasHeardFromPhone {
                note("Open Scribe on your iPhone if this stays.",
                     systemImage: "iphone.slash", tint: .secondary)
            } else if !remote.isReachable {
                // Worth saying even when nothing has failed yet: it tells the
                // user that the button they are about to press will not work,
                // before they press it and stop trusting the app.
                note("Your iPhone is too far away.", systemImage: "wifi.slash", tint: .secondary)
            }

        case .sending(let command):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(sendingLabel(command)).font(.caption2)
            }
            .frame(maxWidth: .infinity)

        case .confirmed(let command):
            note(confirmedLabel(command), systemImage: "checkmark.circle.fill", tint: WatchPalette.porcelain)
                .onTapGesture { remote.acknowledge() }
                .accessibilityAddTraits(.isButton)

        case .failed(_, let reason):
            note(reason, systemImage: "exclamationmark.triangle.fill", tint: WatchPalette.porcelain)
                .onTapGesture { remote.acknowledge() }

        case .unresolved(_, let reason):
            note(reason, systemImage: "questionmark.circle.fill", tint: .secondary)
                .onTapGesture { remote.acknowledge() }
        }
    }

    private func note(_ text: String, systemImage: String, tint: Color) -> some View {
        Label {
            Text(text)
                .font(.caption2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    private func sendingLabel(_ command: WatchLink.Command) -> String {
        switch command {
        case .start: "Starting…"
        case .pause: "Pausing…"
        case .resume: "Resuming…"
        case .stop: "Stopping…"
        case .refresh: "Checking…"
        case .disarm: "Letting it go…"
        }
    }

    /// Past tense and specific. "Done" would leave the user to remember which
    /// button they pressed, which on a wrist is exactly the thing they are not
    /// paying attention to.
    private func confirmedLabel(_ command: WatchLink.Command) -> String {
        switch command {
        case .start: "Recording started."
        case .pause: "Paused."
        case .resume: "Recording again."
        // A stop is confirmed as soon as the phone accepts it, but the file is
        // not written until the container has been stitched, and on a long
        // recording that outlasts the reply. Claiming "saved" while the phone is
        // still saving would be a small lie of exactly the kind this screen is
        // built to avoid, so the wording follows the state the phone reported
        // rather than the command that was sent.
        case .stop:
            remote.snapshot.state == .stopping
                ? "Stopped. Your iPhone is still saving it."
                : "Saved on your iPhone."
        case .refresh: "Up to date."
        case .disarm: "Your iPhone no longer waits."
        }
    }
}
