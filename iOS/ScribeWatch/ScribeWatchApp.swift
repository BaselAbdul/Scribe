import AppIntents
import SwiftUI
import WatchKit

/// Scribe on the wrist: a recorder that needs nothing else, and a remote for the phone.
@main
struct ScribeWatchApp: App {
    @State private var remote = WatchRemote.shared
    @State private var listener = WatchListener.shared
    @State private var delivery = WatchDelivery.shared
    @Environment(\.scenePhase) private var phase
    @WKApplicationDelegateAdaptor(WatchDelegate.self) private var delegate

    init() {
        ListenRequest.handler = { action in
            switch action {
            case .start(let limit): Task { await WatchListener.shared.start(limit) }
            case .stop: WatchListener.shared.stop()
            }
        }
        #if DEBUG
        // The simulator has no watch face to touch.
        if UserDefaults.standard.bool(forKey: "ListenNow") { ListenRequest.ask(.start(ListenLimit(rawValue: UserDefaults.standard.integer(forKey: "ListenFor")))) }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(remote).environment(listener).environment(delivery)
                .onOpenURL { url in
                    // From the watch face, where one touch has to be enough.
                    if url == ListenLink.start { ListenRequest.ask(.start(nil)) } else if url == ListenLink.stop { ListenRequest.ask(.stop) }
                }
        }
        .onChange(of: phase) { _, now in
            if now == .active {
                WatchDelivery.shared.pump()
                if listener.state == .interrupted { listener.resume() }
            }
        }
    }
}

/// Woken by the system when the phone has answered, with nobody looking.
final class WatchDelegate: NSObject, WKApplicationDelegate {
    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            guard task is WKWatchConnectivityRefreshBackgroundTask else { task.setTaskCompletedWithSnapshot(false); continue }
            WatchDelivery.shared.pump()
            // The answers come through the session's own delegate a moment later.
            Task { try? await Task.sleep(for: .seconds(3)); WatchDelivery.shared.pump(); task.setTaskCompletedWithSnapshot(false) }
        }
    }
}

struct ScribeWatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ListenIntent(), phrases: ["Listen with \(.applicationName)", "Start listening with \(.applicationName)", "Record with \(.applicationName)", "Start \(.applicationName)"],
                    shortTitle: "Listen", systemImageName: "waveform")
        AppShortcut(intent: StopListeningIntent(), phrases: ["Stop listening with \(.applicationName)", "Stop \(.applicationName)"], shortTitle: "Stop Listening", systemImageName: "stop.fill")
    }
}
