import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeLink
import ScribeUI
import SwiftUI

/// The three tabs.
///
/// A `TabView` rather than the Mac's sidebar because the content divides the
/// same way but the navigation does not: three destinations is exactly what a
/// tab bar is for, and a phone-sized sidebar would be a drawer over the thing
/// the user came to look at.
struct RootView: View {

    enum TabIdentifier: String { case record, recordings, today, settings }

    @Environment(RecordingEngine.self) private var engine
    @Environment(HandoffPresenter.self) private var handoff
    @Environment(Settings.self) private var settings
    @Environment(PhoneLibrary.self) private var library
    @Environment(WatchArrivals.self) private var watch
    @Environment(MacLink.self) private var mac
    @Environment(\.scenePhase) private var phase
    @State private var open: UUID?
    @State private var pairing: String?
    @State private var selection = TabIdentifier.initialFromLaunchArguments

    /// The recording started during this run, watched until its transcript lands.
    ///
    /// Armed on start rather than on stop so that "has this recording's
    /// transcript finished" is a question about a known identifier instead of
    /// about whichever session happens to be newest — which at launch is one
    /// from a previous day.
    @State private var armedSessionID: UUID?
    @State private var asking: LinkSecret?

    var body: some View {
        TabView(selection: $selection) {
            Tab("Listen", systemImage: "waveform", value: .record) { ListenTab() }
            Tab("Meetings", systemImage: "rectangle.stack", value: .recordings) { RecordingsTab(open: $open) }
            Tab("Today", systemImage: "checklist", value: .today) { TodayTab(open: $open) }.badge(due)
            Tab("Settings", systemImage: "gearshape", value: .settings) {
                SettingsTab()
            }
        }
        // Every hand-off sheet in the app hangs here, above the tab bar, so one
        // started from a session row and one composed automatically cannot race
        // to present -- and so the automatic one has somewhere to appear that
        // does not depend on which tab is showing when it becomes ready.
        .handoffSheets(handoff)
        .tabBarMinimizeBehavior(.onScrollDown)
        .onChange(of: open) { _, id in if id != nil { selection = .recordings } }
        .onChange(of: engine.hasReadSessionsFolder, initial: true) { _, isRead in if isRead { library.load(); watch.build(); mac.sync() } }
        #if DEBUG
        .task { if UserDefaults.standard.bool(forKey: "PretendWatch") { try? watch.pretend() } }
        .task { if UserDefaults.standard.bool(forKey: "ScribeOpenFirst") { try? await Task.sleep(for: .seconds(1)); open = engine.sessions.first?.id } }
        #endif
        .onChange(of: phase) { _, now in if now == .active { watch.build(); mac.sync() } }
        .onChange(of: engine.state) { _, now in if now == .idle { mac.syncSoon() } else { library.player.stop() } }
        .onOpenURL { url in
            // A link can come from anywhere, so it opens the page and does not record.
            if url.scheme == "scribe" { if url.host() == "listen" { selection = .record } } else if let secret = MacLink.secret(in: url) { asking = secret } else { pairing = "That code could not be read. Make a new one on your Mac and try again." }
        }
        .alert("Pair with “\(asking?.name ?? "")”?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { secret in
            Button("Pair") { mac.pair(secret); pairing = "Paired with \(secret.name). What you record here is sent to it by itself." }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text(mac.mac == nil ? "Everything you record on this iPhone and your Watch will be sent to that Mac. Only go on if you have just made this code on your own Mac." : "Everything you record will be sent to that Mac in place of the one you have now. Only go on if you have just made this code on your own Mac.") }
        .alert("Your Mac", isPresented: Binding(get: { pairing != nil }, set: { if !$0 { pairing = nil } })) { Button("OK") {} } message: { Text(pairing ?? "") }
        .onChange(of: engine.currentSession?.id) { _, started in
            if let started { armedSessionID = started }
        }
        .onChange(of: readyForHandoff?.id) { _, ready in
            guard ready != nil, let session = readyForHandoff else { return }
            armedSessionID = nil
            handoff.lastFinishedSessionID = session.id
            // Self-guards on the setting, on consent, and on having fired for
            // this session already. Called unconditionally so the record
            // screen's button appears whether or not the automatic pass is on.
            handoff.automaticHandoffDidBecomeReady(for: session)
        }
        // Last in the chain so it covers the hand-off sheets above as well as
        // the tabs. `preferredColorScheme` resolves against the window rather
        // than the view it is attached to, so one call here settles the whole
        // app instead of each screen having to remember.
        .preferredColorScheme(settings.appearance.colorScheme)
        .tint(Palette.ink)
        .toggleStyle(.ink)
    }

    /// The armed recording, once it is genuinely finished being transcribed.
    ///
    /// The three conditions are all load-bearing. `isFinalisingTranscript` is
    /// what makes this wait: on iOS whisper runs as a foreground pass after the
    /// recording, so at the moment stop is pressed the transcript is either
    /// absent or the recogniser's rough draft, and the engine holds this flag up
    /// until the real one has been written and saved. An empty transcript is not
    /// ready either -- there is nothing to hand over and the hand-off would be a
    /// prompt about silence.
    private var due: Int {
        let today = TodayModel.make(promises: library.promises, hasInsights: true, unread: 0)
        return today.overdue.count + today.dueToday.count
    }

    private var readyForHandoff: Session? {
        guard let id = armedSessionID,
              engine.state == .idle,
              !engine.isFinalisingTranscript,
              let session = engine.sessions.first(where: { $0.id == id }),
              !session.transcript.isEmpty
        else { return nil }
        return session
    }
}

extension AppearancePreference {

    /// `nil` is how SwiftUI spells "follow the device", which is what `system`
    /// means — not a third appearance to be drawn.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension RootView.TabIdentifier {

    /// Which tab a debug launch opens on.
    ///
    /// Exists so a simulator run can be put into a known state without a UI
    /// test target, which is otherwise the only way to press a tab bar button
    /// from a script:
    ///
    ///     xcrun simctl launch <udid> com.scribe.mobile -ScribeInitialTab recordings
    ///
    /// `UserDefaults` reads `-key value` launch arguments for free, so this
    /// needs no argument parsing and no plumbing through the app. Compiled out
    /// of release builds: a shipping app should not have its starting screen
    /// settable by anything but the user.
    static var initialFromLaunchArguments: Self {
        #if DEBUG
        UserDefaults.standard.string(forKey: "ScribeInitialTab")
            .flatMap(Self.init(rawValue:)) ?? .record
        #else
        .record
        #endif
    }
}
