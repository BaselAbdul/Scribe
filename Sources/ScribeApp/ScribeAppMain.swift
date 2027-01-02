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
        #endif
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
        let engine = RecordingEngine()
        _engine = State(initialValue: engine)
        _assistant = State(initialValue: Assistant(engine: engine))
    }

    private var mainWindow: some Scene {
        let window = Window("Scribe", id: WindowID.main) {
            MainWindowView()
                .environment(engine)
                .environment(assistant)
                .frame(minWidth: MainWindowView.smallest.width, minHeight: MainWindowView.smallest.height)
                .tint(Palette.ink)
                .onAppear { appDelegate.attach(engine, assistant) }
                .modifier(MainWindowReopener(delegate: appDelegate))
        }
        .defaultSize(width: 1120, height: 740)
        .commands { ScribeCommands(engine: engine) }
        // Opened by the Mac, it stays in the menu bar until somebody wants to see it. Before
        // macOS 15 a window cannot be held back, and is closed as soon as it is there.
        if #available(macOS 15, *) { return window.defaultLaunchBehavior(LoginItem.isLoginStart ? .suppressed : .automatic) } else { return window }
    }

    var body: some Scene {
        mainWindow

        // The menu bar item is the surface that matters during a meeting:
        // start, pause and stop without leaving the call window. `.window`
        // style rather than a plain menu because the level meters need real
        // drawing, which a menu cannot do.
        //
        // These two views take the engine by initialiser rather than through
        // the environment: a status item's label is hosted outside the window
        // scene, and `@Environment(RecordingEngine.self)` traps at runtime if
        // the value fails to propagate there.
        MenuBarExtra {
            MenuBarPanel(engine: engine, assistant: assistant).toggleStyle(.ink).tint(Palette.ink)
        } label: {
            // Also here, because there may be no window to do it.
            MenuBarLabel(engine: engine)
                .onAppear { appDelegate.attach(engine, assistant) }
                .modifier(MainWindowReopener(delegate: appDelegate))
        }
        .menuBarExtraStyle(.window)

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

/// Hands the delegate a way to open the main scene.
///
/// `openWindow` is only reachable from inside a scene, and the delegate needs
/// it from `applicationShouldHandleReopen`, so it is captured here on first
/// appearance and held. Reaching for `NSApp.windows` instead does not work: a
/// closed `Window` releases its content and leaves no `NSWindow` to order
/// front, so the scene itself has to be asked to open again.
private struct MainWindowReopener: ViewModifier {

    let delegate: AppDelegate

    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            delegate.provideMainWindowOpener { openWindow(id: WindowID.main) }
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

    func provideMainWindowOpener(_ open: @escaping () -> Void) {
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

    /// The engine is owned by the `App` struct, so the delegate is handed it
    /// when the first scene appears rather than creating its own.
    func attach(_ engine: RecordingEngine, _ assistant: Assistant) {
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
        markerHotKey.install(engine: engine)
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
    let markerHotKey = MarkerHotKey()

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
