import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

enum WindowID {
    static let main = "main"
}

/// Where the program starts.
///
/// In a file not called `main.swift`, because SwiftPM treats that name as top-level
/// code, which cannot live beside a `@main` type.
@main
enum Launch {
    @MainActor static func main() {
        #if DEBUG
        // Draws every screen from invented meetings and leaves. Never in a release.
        if let folder = Snapshot.requested { Snapshot.run(into: folder) }
        if Stress.isRequested { Stress.run() }
        if let folder = Pretend.panels { Pretend.draw(into: folder) }
        #endif
        // Opened by the Mac at login it shows no window, and so none is put back either that was
        // there when the Mac was shut down. Only for this start, and not written down.
        if LoginItem.isLoginStart {
            var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments["ApplePersistenceIgnoreState"] = true
            UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        ScribeAppMain.main()
    }
}

struct ScribeAppMain: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// One engine for the whole process. Both scenes observe this instance;
    /// nothing else creates one.
    @State private var engine: RecordingEngine
    @State private var assistant: Assistant

    init() {
        #if DEBUG
        let (engine, assistant) = Pretend.app ?? { let engine = RecordingEngine(); return (engine, Assistant(engine: engine)) }()
        #else
        let engine = RecordingEngine(), assistant = Assistant(engine: engine)
        #endif
        _engine = State(initialValue: engine)
        _assistant = State(initialValue: assistant)
        // Handed over before anything is on the screen: opened by the Mac itself there is no
        // window, and the menu bar and the recorder have to be there all the same.
        AppDelegate.launched = (engine, assistant)
    }

    private var mainWindow: some Scene {
        let window = Window("Scribe", id: WindowID.main) {
            MainWindowView()
                .environment(engine)
                .environment(assistant)
                .frame(minWidth: MainWindowView.smallest.width, minHeight: MainWindowView.smallest.height)
                .tint(Palette.ink)
        }
        .defaultSize(width: 1120, height: 740)
        .commands { ScribeCommands(engine: engine, delegate: appDelegate) }
        // Opened by the Mac, it stays in the menu bar until somebody wants to see it. Before
        // macOS 15 a window cannot be held back, and is closed as soon as it is there.
        if #available(macOS 15, *) { return window.defaultLaunchBehavior(LoginItem.isLoginStart ? .suppressed : .automatic) } else { return window }
    }

    var body: some Scene {
        mainWindow

        // `Settings` is qualified because `ScribeCore` also exports a type of
        // that name.
        SwiftUI.Settings {
            SettingsView()
                .environment(engine)
                .environment(assistant)
                .toggleStyle(.ink)
                .tint(Palette.ink)
        }
    }
}

/// Keeps the app alive when its window closes, and makes sure a recording is
/// finalised before the process exits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var engine: RecordingEngine?
    private var assistant: Assistant?
    private var hasAttached = false
    private var openMainWindow: (() -> Void)?
    private var statusItem: StatusItem?
    /// The one engine and the one assistant, as the app made them.
    static var launched: (engine: RecordingEngine, assistant: Assistant)?

    /// `openWindow` can only be had inside a scene. The commands are one that is there from the
    /// start, also when there is no window.
    func provideMainWindowOpener(_ open: @escaping () -> Void) {
        guard openMainWindow == nil else { return }
        openMainWindow = {
            // With a window it is an app like any other, with a place in the Dock.
            NSApp.setActivationPolicy(.regular)
            open()
        }
    }

    /// Launching Scribe again while it is already running — from Finder, the
    /// Dock, or Spotlight — arrives here rather than starting a new process,
    /// because `applicationShouldTerminateAfterLastWindowClosed` deliberately
    /// keeps the menu bar item alive after the window closes. Without this the
    /// window is unreachable once closed: the second launch silently activates
    /// a windowless process and looks like nothing happened.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openMainWindow?()
            NSApp.activate()
        }
        return true
    }

    private func attach(_ engine: RecordingEngine, _ assistant: Assistant) {
        guard !hasAttached else { return }
        hasAttached = true
        self.engine = engine
        self.assistant = assistant
        assistant.start()
        engine.refreshInputDevices()
        engine.permissions.refresh()
        // "Until I turn it off" has to survive a relaunch, or quitting the app
        // becomes an accidental way of turning it off — which is the failure
        // where the user believes they are being recorded and is not. Done here
        // rather than in the engine's initialiser because it needs the
        // permission state, which is refreshed on the line above.
        engine.alwaysListening.restoreIfEnabled()
        // Same reasoning as always-listening: a watch the user switched on has
        // to still be watching after a relaunch, or the meeting it was meant to
        // catch is the one it misses.
        meetingNotifier.attach(to: engine)
        meetingNotifier.onOpened = { [weak self, weak assistant] info in
            assistant?.opened(info)
            self?.openMainWindow?()
            NSApp.activate()
        }
        engine.meetingOfferPresenter = { [weak meetingNotifier] offer in
            meetingNotifier?.present(offer)
        }
        engine.meetingOfferWithdrawer = { [weak meetingNotifier] identifier in
            meetingNotifier?.withdraw(identifier)
        }
        // The other end of the same meeting, and the same reason for a
        // notification rather than only a banner: when the call finishes, the
        // conferencing app is still what is on screen.
        engine.meetingEndPresenter = { [weak meetingNotifier] offer in
            meetingNotifier?.presentEnd(offer)
        }
        engine.meetingEndWithdrawer = { [weak meetingNotifier] identifier in
            meetingNotifier?.withdraw(identifier)
        }
        engine.trackNoticePresenter = { [weak meetingNotifier] in meetingNotifier?.present($0) }
        engine.refreshMeetingDetection()
        // Registered whether or not a recording is running: the key has to be
        // live the moment one starts, and it needs no permission to hold.
        // Marking when nothing records is a plausible mistake, and the engine says so rather than
        // doing nothing, because silence here reads as a broken key.
        keys.hold(.mark) { [weak engine] in engine?.markCurrentMoment(source: .mac) }
        followRecordKey()
        let desk = MenuBarDesk(engine: engine, assistant: assistant)
        desk.showWindow = { [weak self] in self?.openMainWindow?() }
        statusItem = StatusItem(desk)
        #if DEBUG
        if Drive.isRequested, let statusItem { Drive.run(statusItem, desk) }
        #endif
        // Either end of the meeting is reason enough to ask. Automatic stopping
        // is the half that acts on its own, so a user who has that on and
        // detection off must still be reachable — otherwise the first they know
        // of it is a recording that ended while they were looking elsewhere.
        if engine.settings.meetingDetection != .off || engine.settings.meetingAutoStop != .off {
            meetingNotifier.requestAuthorisationIfNeeded()
        }
    }

    func application(_ application: NSApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard assistant?.openFromSpotlight(userActivity) == true else { return false }
        openMainWindow?()
        NSApp.activate()
        return true
    }

    let meetingNotifier = MeetingNotifier()
    private let keys = GlobalKeys()

    private func followRecordKey() {
        guard let engine else { return }
        let isOn = withObservationTracking { engine.settings.recordKey } onChange: { [weak self] in Task { @MainActor in self?.followRecordKey() } }
        if isOn { keys.hold(.record) { [weak self] in self?.statusItem?.desk.main() } } else { keys.letGo(.record) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A normal windowed app with an additive menu bar item, not an agent.
        NSApp.setActivationPolicy(LoginItem.isLoginStart ? .accessory : .regular)
        if LoginItem.isLoginStart, #unavailable(macOS 15) {
            Task { @MainActor in NSApp.windows.filter { $0.title == "Scribe" }.forEach { $0.close() } }
        }

        // Cmd-Q ends in AppKit's own `exit(0)`, which is far below anything
        // Scribe controls and which runs the C++ static destructors that free
        // ggml's Metal device out from under whisper. This is the only hook
        // that reaches that path. Installed here rather than in `ProcessTeardown`
        // because it assumes a zero exit status, which is true of an app and
        // false of a test runner — see `ProcessExit.interceptNormalExit`.
        ProcessExit.interceptNormalExit()
        // After the window. The system opens it when this is over, and only if the app has nothing
        // on the screen yet: with the icon made here, a start by hand showed no window.
        Task { @MainActor in
            if let launched = Self.launched { self.attach(launched.engine, launched.assistant) }
            guard !LoginItem.isLoginStart else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) { self.openMainWindow?() }
        }
    }

    /// Closing the window leaves the menu bar item running — that is where the
    /// user starts and stops recordings from.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Quitting mid-recording has to wait for the engine to flush and join its
    /// last segment, or that audio is lost with the container never closed.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Release the microphone first, whichever way out of here we take. The
        // setting stays on, so the mode comes back on the next launch; what
        // must not happen is the gate outliving the decision to quit and
        // holding the input open while the process winds down.
        engine?.alwaysListening.shutDown()
        // A child process would outlive the app and keep the GPU busy for
        // minutes on behalf of nobody.
        engine?.deepTranscripts?.shutdown()
        assistant?.thinking.shutdown()
        guard let engine, engine.state.canStop || engine.isFinalisingTranscript else {
            // Even on the quick exit path the reservations have to go. They
            // are capped at five per machine and outlive the process that took
            // them, so a leak here quietly costs the user a slot until
            // something else releases it.
            if let engine {
                Task {
                    await engine.releaseSpeechReservations()
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
                return .terminateLater
            }
            return .terminateNow
        }
        Task {
            await engine.finishBeforeQuitting()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Belt and braces: `applicationShouldTerminate` can be bypassed by a
    /// forced quit path, and a leaked reservation is invisible to the user but
    /// permanently costly.
    func applicationWillTerminate(_ notification: Notification) {
        if let engine {
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                await engine.releaseSpeechReservations()
                semaphore.signal()
            }
            // This is the one place a bounded block on the main thread is
            // justified: the process is about to exit, so there is nothing left
            // to keep responsive, and the alternative is leaking global state.
            _ = semaphore.wait(timeout: .now() + 3)
        }

        // AppKit writes these out as part of terminating, and terminating is
        // what this method is about to finish by hand.
        UserDefaults.standard.synchronize()

        // And then leave, rather than returning into `-[NSApplication
        // terminate:]`, whose next act is `exit(0)` — which runs ggml's static
        // destructor, frees the Metal device, and crashes whatever inference is
        // still running. This is the deterministic half of the fix: it depends
        // on the delegate contract rather than on `atexit` ordering, which is
        // what the first attempt relied on and what it got wrong.
        //
        // Safe to do here and not earlier: `applicationShouldTerminate` has
        // already waited for the recording to flush its last segment and for
        // the transcript to finish, and the reservations are released above.
        ProcessExit.now(0)
    }
}
