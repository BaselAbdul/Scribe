#if DEBUG
import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeUI
import SwiftUI

/// Uses the real window the way a person does, over a library as big as a real one, and says
/// how long each thing took.
///
///     Scribe --stress [path for a picture]
///
/// With `--by-hand` it stays open and writes down what happens, for real clicks from outside: a
/// list does not take them from inside. Everything in it is invented, and it touches nothing of
/// the user's.
@MainActor
enum Stress {
    nonisolated static var isRequested: Bool { CommandLine.arguments.contains("--stress") }

    static func run() -> Never {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { do { try await measure() } catch { print("stress failed: \(error)") }; exit(0) }
        NSApplication.shared.run()
        exit(0)
    }

    /// Asks the main thread to answer, over and over, and remembers how long it took.
    private final class Pulse: @unchecked Sendable {
        private let lock = NSLock()
        private var slowest = 0.0, lost = 0.0, isOn = true
        init() {
            Thread.detachNewThread { [self] in
                while lock.withLock({ isOn }) {
                    let asked = DispatchTime.now(), heard = DispatchSemaphore(value: 0)
                    DispatchQueue.main.async { heard.signal() }
                    heard.wait()
                    let took = Double(DispatchTime.now().uptimeNanoseconds - asked.uptimeNanoseconds) / 1e6
                    lock.withLock { slowest = max(slowest, took); if took > 16 { lost += took } }
                    usleep(1_500)
                }
            }
        }
        func take() -> (slowest: Double, lost: Double) { lock.withLock { defer { slowest = 0; lost = 0 }; return (slowest, lost) } }
        func stop() { lock.withLock { isOn = false } }
    }

    private static func measure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-stress-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: "com.scribe.stress")!
        defaults.removePersistentDomain(forName: "com.scribe.stress")
        let store = SessionStore(root: root.appendingPathComponent("Library"))
        let big = try fill(store)
        EarTestModel.folder = root.appendingPathComponent("ear")
        LoginItem.shared.answered(false)
        UpdateWatch.shared.allowed = false
        if let index = CommandLine.arguments.firstIndex(of: "--text"), let size = CommandLine.arguments.dropFirst(index + 1).first.flatMap(Double.init) { TextScale.shared.pretend(size) }
        let engine = RecordingEngine(settings: Settings(defaults: defaults), store: store, support: root.appendingPathComponent("Support"))
        let assistant = Assistant(engine: engine, model: Snapshot.Quiet(), folder: root.appendingPathComponent("Support"))
        engine.settings.selectedPane = "meetings"
        let window = Snapshot.InUse(contentRect: CGRect(x: 60, y: 60, width: 1240, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingController(rootView: MainWindowView(startingAt: "meetings").tint(Palette.ink).environment(engine).environment(assistant).environment(\.controlActiveState, .key))
        host.sceneBridgingOptions = .all
        window.contentViewController = host
        window.setContentSize(CGSize(width: 1240, height: 860))
        window.toolbarStyle = .unified
        window.orderFrontRegardless()
        let pulse = Pulse(), begun = Date()
        engine.reloadSessions()
        if CommandLine.arguments.contains("--by-hand") { return try await watch(engine, pulse) }
        for _ in 0..<300 where !(engine.hasReadSessionsFolder && assistant.hasLoaded) { try await Task.sleep(for: .milliseconds(20)) }
        print(String(format: "%d meetings are there after %.0f ms", engine.sessions.count, Date().timeIntervalSince(begun) * 1_000))
        if CommandLine.arguments.contains("--names") { pulse.stop(); return try await names(in: window, engine) }
        if CommandLine.arguments.contains("--fits") { pulse.stop(); return try await fits(engine, assistant, defaults) }
        try await Task.sleep(for: .milliseconds(1_200))
        report("opening the window", pulse.take())

        /// The way the sidebar, the menus and the keys choose a page.
        func go(_ pane: String) async throws {
            _ = pulse.take()
            engine.settings.selectedPane = pane
            try await Task.sleep(for: .milliseconds(650))
            report("open \(pane)", pulse.take())
        }
        if let index = CommandLine.arguments.firstIndex(of: "--over-and-over"), CommandLine.arguments.count > index + 1 {
            // For looking at with `sample` or Instruments.
            let pages = CommandLine.arguments[index + 1].split(separator: ",").map(String.init)
            for n in 0..<60 { if pages[n % pages.count] == "long" { engine.revealSession(big) } else { engine.settings.selectedPane = pages[n % pages.count] }; try await Task.sleep(for: .milliseconds(150)) }
            return
        }
        for round in 1...2 {
            print("-- round \(round)")
            for pane in ["today", "promises", "ask", "live", "settings", "today", "meetings"] { try await go(pane) }
        }
        engine.revealSession(big)
        try await Task.sleep(for: .milliseconds(1_200))
        report("open the longest meeting", pulse.take())
        // Something about the recorder changes while it is being read, as it does all day.
        for _ in 0..<10 { engine.report("x"); try await Task.sleep(for: .milliseconds(60)); engine.report(nil); try await Task.sleep(for: .milliseconds(60)) }
        report("ten small changes while it is open", pulse.take())
        engine.reloadSessions()
        try await Task.sleep(for: .milliseconds(1_500))
        report("the library is read again", pulse.take())
        if let index = CommandLine.arguments.firstIndex(of: "--stress"), CommandLine.arguments.count > index + 1, !CommandLine.arguments[index + 1].hasPrefix("--") { try Snapshot.save(window, to: URL(fileURLWithPath: CommandLine.arguments[index + 1])) }
        pulse.stop()
    }

    /// Whether each page fits into the smallest window there can be. A page that needs more is
    /// cut off on both sides, and a picture does not show it, because a window for a picture
    /// grows until everything is in it.
    private static func fits(_ engine: RecordingEngine, _ assistant: Assistant, _ defaults: UserDefaults) async throws {
        let pages: [(String, String, String)] = [("today", "", ""), ("promises", "", ""), ("ask", "", ""), ("live", "", ""), ("meetings", "summary", ""), ("meetings", "transcript", "")]
            + ["intelligence", "audio", "recording", "listening", "meetings", "screen", "transcription", "vocabulary", "chatGPT", "storage", "permissions"].map { ("settings", "", $0) }
        var failed = 0
        for isNarrow in [false, true] {
            for (pane, side, settings) in pages {
                defaults.set(isNarrow, forKey: "sidebarIsNarrow")
                engine.settings.selectedPane = pane
                if !settings.isEmpty { engine.settings.settingsPane = settings }
                MeetingPage.firstSide = side == "transcript" ? .transcript : .summary
                // Long names with nowhere to break, as files have.
                if let first = engine.sessions.first { engine.change(first.id) { $0.title = "Digital_Library_Change-Request_With_A_Long_Name" } }
                let host = NSHostingController(rootView: MainWindowView(startingAt: pane).defaultAppStorage(defaults).toggleStyle(.ink).environment(engine).environment(assistant))
                let window = Snapshot.InUse(contentRect: CGRect(origin: CGPoint(x: 60, y: 60), size: MainWindowView.smallest), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentViewController = host
                window.setContentSize(MainWindowView.smallest)
                window.orderFrontRegardless()
                try await Task.sleep(for: .milliseconds(260))
                let needed = host.sizeThatFits(in: CGSize(width: 10, height: MainWindowView.smallest.height)).width, isFine = needed <= MainWindowView.smallest.width
                if !isFine { failed += 1 }
                print("\(isFine ? "fits   " : "CUT OFF") needs \(Int(needed)) of \(Int(MainWindowView.smallest.width))   \(isNarrow ? "icons" : "names")  \(pane) \(side)\(settings)")
                window.orderOut(nil)
            }
        }
        // The Meetings page shares out what there is and never asks for more, so what is in it
        // is measured by itself, at the widths that it gets.
        guard let session = engine.sessions.first(where: { assistant.insights[$0.id] != nil && $0.people?.isEmpty == false }) else { return print("no meeting to measure") }
        let sidebars = [GlassSidebar.wide + GlassSidebar.gap, GlassSidebar.narrow + GlassSidebar.gap]
        for (isPlaying, side) in [(false, MeetingPage.Side.summary), (true, .summary), (false, .transcript), (true, .transcript)] {
            assistant.player.pretend(isPlaying ? session.id : nil)
            MeetingPage.firstSide = side
            var worst = (room: CGFloat(0), needed: CGFloat(0), window: CGFloat(0))
            for window in stride(from: MainWindowView.smallest.width, through: 1_300, by: 20) {
                for sidebar in sidebars {
                    let share = ListAndPage(width: window - sidebar), room = window - sidebar - share.list - 1
                    let host = NSHostingController(rootView: MeetingPage(session: session).environment(\.isTight, share.isTight).environment(engine).environment(assistant))
                    _ = host.view
                    let needed = host.sizeThatFits(in: CGSize(width: room, height: 540)).width
                    if needed - room > worst.needed - worst.room || worst.room == 0 { worst = (room, needed, window) }
                }
            }
            let isFine = worst.needed <= worst.room + 0.5
            if !isFine { failed += 1 }
            print("\(isFine ? "fits   " : "CUT OFF") a meeting, \(side.rawValue)\(isPlaying ? ", playing" : ""): needs \(Int(worst.needed)) of \(Int(worst.room)) in a window of \(Int(worst.window))")
        }
        assistant.player.pretend(session.id)
        MeetingPage.firstSide = .summary
        for isTight in [true, false] {
            let least = NSHostingController(rootView: MeetingPage(session: session).environment(\.isTight, isTight).environment(engine).environment(assistant)).sizeThatFits(in: CGSize(width: 10, height: 540)).width
            print("a meeting needs at least \(Int(least)) with \(isTight ? "pictures" : "names") on its buttons")
        }
        assistant.player.pretend(nil)
        if let index = CommandLine.arguments.firstIndex(of: "--fits"), CommandLine.arguments.count > index + 1 {
            // One window, made smaller and larger again, as somebody does by hand.
            let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defaults.set(false, forKey: "sidebarIsNarrow")
            engine.settings.selectedPane = "meetings"
            engine.revealSession(session.id)
            let view = MainWindowView(startingAt: "meetings").frame(minWidth: MainWindowView.smallest.width, minHeight: MainWindowView.smallest.height)
            let host = NSHostingController(rootView: view.defaultAppStorage(defaults).toggleStyle(.ink).tint(Palette.ink).environment(engine).environment(assistant).environment(\.controlActiveState, .key))
            host.sceneBridgingOptions = .all
            let window = Snapshot.InUse(contentRect: CGRect(x: 60, y: 60, width: 1_240, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentViewController = host
            window.toolbarStyle = .unified
            window.orderFrontRegardless()
            for (step, width) in [1_240, 1_000, 930, 860, 1_000].enumerated() {
                let from = window.frame.width
                for part in 1...12 { window.setContentSize(CGSize(width: from + (CGFloat(width) - from) * CGFloat(part) / 12, height: 620)); try await Task.sleep(for: .milliseconds(16)) }
                try await Task.sleep(for: .milliseconds(600))
                print("asked for \(width), the window is \(Int(window.contentView?.frame.width ?? 0))")
                try Snapshot.save(window, to: folder.appendingPathComponent("\(step)-\(width).png"))
            }
        }
        print(failed == 0 ? "everything fits" : "\(failed) cut off")
    }

    /// What VoiceOver would meet on every page, and what of it has no name.
    /// SwiftUI only says what things are called once somebody is listening.
    static func listen() { _ = (NSApp as NSObject).perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface") }

    /// What VoiceOver would say for everything in a window that can be used, and what has no name.
    static func spoken(in window: NSWindow) -> (names: [String], nameless: [String]) {
        var names: [String] = [], bad: [String] = [], seen = Set<ObjectIdentifier>()
        func text(_ one: NSObject, _ name: String) -> Any? { one.responds(to: NSSelectorFromString(name)) ? one.perform(NSSelectorFromString(name))?.takeUnretainedValue() : nil }
        func walk(_ element: Any, _ depth: Int) {
            guard depth < 80, let one = element as? NSObject, seen.insert(ObjectIdentifier(one)).inserted else { return }
            let role = text(one, "accessibilityRole") as? String ?? "", subrole = text(one, "accessibilitySubrole") as? String ?? ""
            // The system names the parts of these itself.
            if role == "AXScrollBar" || ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(subrole) { return }
            let speaks: Set<String> = ["AXButton", "AXTextField", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSlider", "AXImage", "AXLink", "AXTextArea", "AXComboBox"]
            if speaks.contains(role) {
                let titled = (text(one, "accessibilityTitleUIElement") as? NSObject).flatMap { text($0, "accessibilityValue") as? String ?? text($0, "accessibilityLabel") as? String }
                let name = ["accessibilityLabel", "accessibilityTitle", "accessibilityPlaceholderValue", "accessibilityHelp"].compactMap { text(one, $0) as? String }.first { !$0.isEmpty } ?? titled
                if CommandLine.arguments.contains("--say") { print("      ", role, name ?? "???") }
                let frame = (one as? NSAccessibilityElementProtocol)?.accessibilityFrame() ?? .zero
                names.append(name ?? "")
                if name == nil { bad.append("\(role) at \(Int(frame.minX - window.frame.minX)),\(Int(window.frame.maxY - frame.maxY)) size \(Int(frame.width))x\(Int(frame.height))") }
            }
            for child in text(one, "accessibilityChildren") as? [Any] ?? [] { walk(child, depth + 1) }
        }
        walk(window, 0)
        return (names, bad)
    }

    private static func names(in window: NSWindow, _ engine: RecordingEngine) async throws {
        listen()
        let meeting = engine.sessions.first { !$0.isAlwaysListening }?.id
        var nameless = 0
        for page in ["today", "meetings", "a meeting", "promises", "ask", "live", "settings"] {
            if page == "a meeting", let meeting { engine.revealSession(meeting) } else { engine.settings.selectedPane = page }
            try await Task.sleep(for: .milliseconds(700))
            let (names, bad) = spoken(in: window), all = names.count
            nameless += bad.count
            print("\(page): \(all) things to use, \(bad.count) without a name"); bad.forEach { print("   ", $0) }
        }
        print(nameless == 0 ? "everything has a name" : "\(nameless) have none")
    }

    /// Left open for somebody, or something, outside to use. Writes down what happens.
    private static func watch(_ engine: RecordingEngine, _ pulse: Pulse) async throws {
        NSApp.setActivationPolicy(.regular)
        let log = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STRESS_LOG"] ?? "/dev/null")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let file = try FileHandle(forWritingTo: log), begun = Date()
        var last = ""
        while Date().timeIntervalSince(begun) < 900 {
            let now = engine.settings.selectedPane, beat = pulse.take()
            if now != last || beat.slowest > 50 {
                file.write(Data(String(format: "%7.2f  page %@  longest freeze %.0f ms\n", Date().timeIntervalSince(begun), now, beat.slowest).utf8))
                last = now
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func report(_ what: String, _ pulse: (slowest: Double, lost: Double)) {
        print(what.padding(toLength: 36, withPad: " ", startingAt: 0), String(format: "longest freeze %5.0f ms   frozen in all %5.0f ms   %5d MB", pulse.slowest, pulse.lost, megabytes))
        fflush(stdout)
    }

    // MARK: A library like a real one

    /// How many meetings. `--many 1000` is what some years of work look like.
    private static var many: Int { CommandLine.arguments.firstIndex(of: "--many").flatMap { CommandLine.arguments.indices.contains($0 + 1) ? Int(CommandLine.arguments[$0 + 1]) : nil } ?? 100 }

    /// What this program takes of the memory, as Activity Monitor counts it.
    private static var megabytes: Int {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let worked = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return worked == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }

    /// A hundred and three meetings and 29,000 lines, the longest of 3,300, if nobody asks for more.
    private static func fill(_ store: SessionStore) throws -> UUID {
        _ = try Invented.fill(store)
        let said = ["We should send the report to the client before Friday.", "کل تک یہ کام ہو جائے گا، لیکن testing ابھی باقی ہے۔", "मुझे लगता है कि हमें पहले demo दिखाना चाहिए।", "I will check the numbers and come back to you.", "The design is almost finished, only two pages are left.", "Okay."]
        let people = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1", name: "Rishi"), SessionPerson(id: "speaker-2")]
        var longest = UUID()
        for index in 0..<many {
            let count = index == 1 ? 3_300 : index == 2 ? 1_900 : 60 + (index * 37) % 360, length = Double(count) * 3.2
            // One thing at a time: as a single expression this was too much for the compiler on
            // a slower machine.
            let lines: [TranscriptSegment] = (0..<count).map { (n: Int) -> TranscriptSegment in
                let start = Double(n) * 3.2, source: AudioSource = n % 3 == 0 ? .microphone : .systemAudio
                return TranscriptSegment(text: said[(n + index) % said.count], startMediaTime: start, endMediaTime: start + 3, source: source, speakerID: people[n % 3].id, certainty: .likely)
            }
            let track = Session.Track(source: .microphone, fileName: "mic.m4a", duration: length, sampleRate: 48_000, channelCount: 1, byteCount: 9_000_000, segmentCount: 1)
            let created = Date().addingTimeInterval(-Double(index) * 40_000 - 9_000)
            var session = Session(title: "Meeting \(index + 1) about the plan", createdAt: created, duration: length, tracks: [track], transcript: lines)
            session.people = people
            try store.save(session)
            if index == 1 || index == 2 || index % 4 == 0 && many > 100 {
                if index == 1 { longest = session.id }
                let kinds: [InsightKind] = [.commitment, .decision, .openQuestion, .keyFact]
                let found: [Insight] = (0..<(index < 3 ? 50 : 8)).map { (n: Int) -> Insight in
                    let line = session.transcript[(n * 31) % count], owner = n % 8 == 0 ? "you" : "speaker-1"
                    let proof = Evidence(lineIDs: [line.id], quote: line.text, start: line.startMediaTime, end: line.endMediaTime, origin: .speech)
                    return Insight(kind: kinds[n % 4], text: "Something number \(n) that somebody said about the plan in meeting \(index)", ownerID: owner, evidence: [proof])
                }
                try InsightStore(store: store).save(MeetingInsights(sessionID: session.id, transcriptFingerprint: TranscriptIndex.fingerprint(of: session.transcript), modelID: "x", brief: [BriefLine(text: "They talked about the plan.", insightIDs: [])], insights: found, coverage: []))
            }
        }
        return longest
    }
}
#endif
