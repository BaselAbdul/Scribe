#if DEBUG
import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeUI
import SwiftUI

/// Draws the real window from invented meetings, so that every screen can be looked
/// at without anybody's private recordings on it.
///
///     Scribe --snapshots <folder> [pane …]
///
/// It has its own library and its own settings and touches nothing of the user's.
@MainActor
enum Snapshot {

    nonisolated static var requested: URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--snapshots"), arguments.count > index + 1 else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }

    static func run(into folder: URL) -> Never {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do { try await draw(into: folder) } catch { print("snapshots failed: \(error)") }
            exit(0)
        }
        NSApplication.shared.run()
        exit(0)
    }

    private static func draw(into folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-snapshots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: "com.scribe.snapshots")!
        defaults.removePersistentDomain(forName: "com.scribe.snapshots")
        let store = SessionStore(root: root.appendingPathComponent("Library")), ids = try Invented.fill(store)
        let arguments = CommandLine.arguments, wanted = arguments.drop { $0 != "--snapshots" }.dropFirst(2)

        let engine = RecordingEngine(settings: Settings(defaults: defaults), store: store, support: root.appendingPathComponent("Support"))
        let assistant = Assistant(engine: engine, model: Quiet(), folder: root.appendingPathComponent("Support"))
        engine.reloadSessions()
        for _ in 0..<100 where !engine.hasReadSessionsFolder { try await Task.sleep(for: .milliseconds(20)) }
        assistant.load()
        for _ in 0..<100 where assistant.promises.isEmpty { try await Task.sleep(for: .milliseconds(20)) }

        let screens: [(String, String, UUID?, CGSize)] = [
            ("today", "today", nil, CGSize(width: 1120, height: 860)), ("meeting", "meetings", ids[0], CGSize(width: 1180, height: 980)),
            ("unread", "meetings", ids[2], CGSize(width: 1120, height: 740)), ("promises", "promises", nil, CGSize(width: 1120, height: 740)),
            ("ask", "ask", nil, CGSize(width: 1120, height: 740)), ("live", "live", nil, CGSize(width: 1120, height: 740)),
            ("settings", "settings", nil, CGSize(width: 1120, height: 860)), ("settings-1000", "settings", nil, CGSize(width: 1000, height: 530)), ("settings-small", "settings", nil, CGSize(width: 860, height: 540)), ("settings-long", "settings", nil, CGSize(width: 1000, height: 530)), ("small", "meetings", ids[0], CGSize(width: 860, height: 540)),
            ("icons", "today", nil, CGSize(width: 1120, height: 740)), ("icons-meeting", "meetings", ids[0], CGSize(width: 1120, height: 740)),
            ("tall", "meetings", ids[0], CGSize(width: 1000, height: 1900)), ("transcript", "meetings", ids[0], CGSize(width: 1120, height: 1100)),
        ]
        // A Mac that Scribe was installed on a minute ago: no meetings and no models.
        let bare = RecordingEngine(settings: Settings(defaults: UserDefaults(suiteName: "com.scribe.snapshots.first")!), store: SessionStore(root: root.appendingPathComponent("Empty")), support: root.appendingPathComponent("EmptySupport"))
        let newcomer = Assistant(engine: bare, model: Absent(), folder: root.appendingPathComponent("EmptySupport"))
        bare.settings.selectedPane = "today"
        bare.reloadSessions()
        await newcomer.checkHealth()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] where wanted.isEmpty || wanted.contains("first") {
            GetReadyCard.isPretendingToBeNew = true
            defer { GetReadyCard.isPretendingToBeNew = false }
            let window = InUse(contentRect: CGRect(x: 80, y: 80, width: 1120, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingController(rootView: MainWindowView(startingAt: "today").tint(Palette.ink).environment(bare).environment(newcomer).environment(\.controlActiveState, .key))
            host.sceneBridgingOptions = .all
            window.contentViewController = host
            window.setContentSize(CGSize(width: 1120, height: 860))
            window.toolbarStyle = .unified
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(900))
            try save(window, to: folder.appendingPathComponent("first-\(appearance == .aqua ? "light" : "dark").png"))
            window.orderOut(nil)
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for (name, view) in [("menu", AnyView(MenuBarPanel(engine: engine, assistant: assistant).toggleStyle(.ink))), ("share", AnyView(ShareSheet(session: engine.sessions[0]))), ("review", AnyView(ReviewSheet(session: engine.sessions[0]))), ("settings-window", AnyView(SettingsView().toggleStyle(.ink).frame(width: 860, height: 600)))]
            where wanted.isEmpty || wanted.contains(name) {
                let host = NSHostingController(rootView: view.tint(Palette.ink).environment(engine).environment(assistant).environment(\.controlActiveState, .key))
                let window = InUse(contentViewController: host)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                window.setFrameOrigin(CGPoint(x: 80, y: 80))
                window.orderFrontRegardless()
                try await Task.sleep(for: .milliseconds(700))
                try save(window, to: folder.appendingPathComponent("\(name)-\(appearance == .aqua ? "light" : "dark").png"))
                window.orderOut(nil)
            }
            for (name, pane, id, size) in screens where wanted.isEmpty || wanted.contains(name) {
                engine.settings.selectedPane = pane
                defaults.set(name.hasPrefix("icons"), forKey: "sidebarIsNarrow")
                engine.settings.settingsPane = name == "settings-1000" ? "recording" : name == "settings-small" ? "meetings" : name == "settings-long" ? "listening" : "intelligence"
                MeetingPage.firstSide = name == "transcript" ? .transcript : .summary
                if let id { engine.revealSession(id) }
                let window = InUse(contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                let host = NSHostingController(rootView: MainWindowView(startingAt: pane).defaultAppStorage(defaults).tint(Palette.ink).environment(engine).environment(assistant).environment(\.controlActiveState, .key))
                host.sceneBridgingOptions = .all
                window.contentViewController = host
                window.setContentSize(size)
                window.toolbarStyle = .unified
                window.orderFrontRegardless()
                try await Task.sleep(for: .milliseconds(900))
                try save(window, to: folder.appendingPathComponent("\(name)-\(appearance == .aqua ? "light" : "dark").png"))
                window.orderOut(nil)
            }
        }
    }

    /// Asks the window server for the window as it is on the screen, which is the only
    /// place where glass exists. An app may always look at its own windows.
    static func save(_ window: NSWindow, to url: URL) throws {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let image = unsafeBitCast(symbol, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("could not capture \(url.lastPathComponent)")
            return
        }
        try data.write(to: url)
        print(url.path)
    }

    /// Looks like the window being used, without taking the keyboard from whatever
    /// the user is really doing.
    final class InUse: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    /// What a Mac without Ollama has.
    private struct Absent: ThinkingModel {
        let id = "absent"
        func reply(system: String, user: String, schema: String, window: Int) async throws -> Data { throw MindError.badReply }
        func health() async -> Health { .notInstalled }
    }

    /// Never thinks, so that nothing is waiting for a model.
    struct Quiet: ThinkingModel {
        let id = "quiet"
        func reply(system: String, user: String, schema: String, window: Int) async throws -> Data { throw MindError.badReply }
    }
}

#endif
