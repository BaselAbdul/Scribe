#if DEBUG
import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import SwiftUI

/// Uses the real menu bar of the real app the way a hand does, and says what came of it.
///
///     Scribe --pretend <folder> --drive --microphone-from <sound> --call-from <sound>
///
/// With `--pictures <folder>` it also takes a picture at each step.
@MainActor
enum Drive {
    nonisolated static var isRequested: Bool { CommandLine.arguments.contains("--drive") }
    private static var bad = 0

    private static func check(_ good: Bool, _ what: String) { print(good ? "  pass " : "  FAIL ", what); if !good { bad += 1 } }
    private static func wait(_ seconds: Double = 0.3) async { try? await Task.sleep(for: .seconds(seconds)) }
    private static func until(_ seconds: Double = 5, _ test: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 50) { if test() { return true }; await wait(0.02) }
        return test()
    }
    /// Of the main thread, where everything is drawn. What listens and writes down is elsewhere,
    /// and takes more or less as people talk more or less.
    private static func used() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
    /// How much of one processor core drawing takes, in percent.
    private static func load(_ seconds: Double) async -> Double { let before = used(), begun = ProcessInfo.processInfo.systemUptime; await wait(seconds); return (used() - before) / (ProcessInfo.processInfo.systemUptime - begun) * 100 }

    static func run(_ item: StatusItem, _ desk: MenuBarDesk) {
        Task {
            await drive(item, desk)
            print(bad == 0 ? "all good" : "\(bad) failed")
            fflush(stdout)
            ProcessExit.now(0)
        }
    }

    private static func drive(_ item: StatusItem, _ desk: MenuBarDesk) async {
        let engine = desk.engine
        if CommandLine.arguments.contains("--hands") {
            await wait(1)
            await item.hands()
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--hold-open"), CommandLine.arguments.count > index + 1, let seconds = Double(CommandLine.arguments[index + 1]) {
            // Records with the pane open for as long as is wanted, for a profiler or for a long test.
            // Beside the screen and without the keys, so that whoever is working is left in peace.
            await wait(2); item.openUnseen(); await wait(1); desk.record(); await wait(seconds)
            print("open \(desk.isOpen), \(engine.state), \(Int(engine.mediaElapsed)) s"); engine.stop()
            _ = await until(30) { engine.state == .idle }
            await wait(1)
            return
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        await wait(2.5)
        let windows = { NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) } }
        if CommandLine.arguments.contains("--as-login") {
            check(windows().isEmpty, "opened by the Mac, there is no window")
            check(NSApp.activationPolicy() == .accessory, "and no place in the Dock")
        } else { check(windows().count == 1, "the window is there (\(NSApp.windows.map { "\(type(of: $0)) \($0.isVisible)" }.joined(separator: ", ")))") }
        check(item.hasIcon, "the icon is there")
        check(engine.hasReadSessionsFolder, "the meetings are read")

        print("the pane")
        let begun = ProcessInfo.processInfo.systemUptime
        item.press()
        check(await until { desk.isOpen && item.pane.isVisible }, String(format: "it opens, after %.0f ms", (ProcessInfo.processInfo.systemUptime - begun) * 1000))
        check(await until(2) { item.pane.isKeyWindow }, "it has the keys")
        if CommandLine.arguments.contains("--as-login") {
            // The rest is the same as by hand. What matters here is that a window can be had.
            desk.open(pane: "today")
            check(await until { windows().count == 1 }, "Open shows the window")
            check(NSApp.activationPolicy() == .regular, "and the app is in the Dock")
            return
        }
        await wait(0.5)
        item.picture("open")
        if let card = desk.model.card, case .due(let promise, let more) = card {
            desk.tick(promise.id)
            await wait(0.4)
            item.picture("ticked")
            check(desk.ticked.contains(promise.id) && desk.assistant.promises.first { $0.id == promise.id }?.isOpen != true, "a promise is ticked off")
            desk.tick(promise.id)
            check(await until { desk.assistant.promises.first { $0.id == promise.id }?.isOpen == true }, "and comes back")
            check(more >= 0, "the others are counted: \(more)")
        } else { check(false, "something is due") }
        item.type("a"); await wait(0.4)
        check(desk.hand == .ask, "A asks")
        desk.asking.ask("What did I promise this week?"); await wait(0.5)
        if case .answered(let rows, let all) = desk.asking.stage { check(!rows.isEmpty && rows.count <= QuickAsk.most && rows.allSatisfy { $0.evidence != nil }, "\(rows.count) of \(all) answers, each with its proof") } else { check(false, "it is answered") }
        item.picture("asked")
        item.type("\u{1B}"); await wait(0.3)
        check(desk.hand == nil && desk.isOpen, "Escape closes the question first")
        item.type("\u{1B}")
        check(await until { !desk.isOpen && !item.pane.isVisible }, "and then the pane")

        // Not with a click, which waits a tenth of a second to show that it was made.
        let again = ProcessInfo.processInfo.systemUptime
        item.open()
        _ = await until { desk.isOpen && item.pane.isVisible }
        let took = (ProcessInfo.processInfo.systemUptime - again) * 1000
        check(took < 100, String(format: "the second time it is there after %.0f ms", took))
        await wait(0.4); item.type("\u{1B}"); await wait(0.4)

        print("at rest")
        check(engine.state == .idle, "nothing records")
        // What is done once after a start is over by then.
        await wait(4)
        let rest = await load(5)
        check(rest < 1, String(format: "it takes %.2f%% of a core", rest))

        print("recording")
        item.press(); _ = await until { desk.isOpen }
        item.type("\r")
        check(await until { engine.state == .recording }, "Return starts")
        await wait(0.25); item.picture("begun")
        var you = false, others = false
        check(await until(16) { you = you || desk.strip.moments.contains { $0.you > 0.3 }; others = others || desk.strip.moments.contains { $0.others > 0.3 }; return you && others }, "both sides are in the wave (\(desk.strip.moments.map(\.you).max() ?? 0), \(desk.strip.moments.map(\.others).max() ?? 0))")
        item.picture("recording")
        item.type("\r"); await wait(0.3)
        check(engine.state == .recording, "a second Return does not stop it")
        item.type("d"); await wait(0.3)
        check(engine.currentMarkers.count == 1 && desk.strip.moments.contains { $0.isMarked }, "D marks, and the flag is in the wave")
        item.type("m"); await wait(0.6)
        check(engine.isMicrophoneMuted && desk.model.face == .muted && desk.strip.moments.last?.isMuted == true, "M mutes, and your half is hollow")
        item.picture("muted")
        item.type("m"); await wait(0.3)
        check(!engine.isMicrophoneMuted, "and again brings it back")
        item.type("p"); await wait(0.5)
        check(engine.state == .paused && desk.model.face == .paused, "P pauses")
        item.picture("paused")
        item.type("p"); await wait(0.5)
        check(engine.state == .recording, "and goes on")
        check(desk.jot("Ask about the budget") && desk.jot("And the date"), "two notes are kept")
        if let id = engine.currentSession?.id { check(NoteBook.load(from: engine.store.directory(for: id)).notes.count == 2, "in the meeting's own file") }
        item.type("a"); await wait(0.3); desk.hand = nil
        await wait(0.6)
        let looksBefore = desk.looks
        let open = await load(6)
        check(desk.looks - looksBefore < 12, "the facts are looked at only when one changes: \(desk.looks - looksBefore) times in 6 s")
        item.type("\u{1B}"); _ = await until { !item.pane.isVisible }
        // In turns, because the words that come in meanwhile are drawn as well, and not evenly.
        var closed = 0.0, without = 0.0
        item.drew = 0; item.draws = 0
        for _ in 0..<4 {
            item.isPretendingToBeGone = false; closed += await load(1.6) / 4
            item.isPretendingToBeGone = true; without += await load(1.6) / 4
        }
        item.isPretendingToBeGone = false
        print(String(format: "        drawing the icon %.3f ms, %d times", item.drew / Double(max(1, item.draws)), item.draws))
        check(closed - without < 1, String(format: "with the pane closed it takes %.2f%% of a core, without an icon %.2f%%", closed, without))
        check(open - without < 6, String(format: "with the pane open %.2f%%", open))

        print("the end of a call")
        item.press(); _ = await until { desk.isOpen }
        engine.raiseSyntheticMeetingEndOffer()
        check(await until { desk.model.face == .ending }, "the icon says that it will stop")
        await wait(0.4); item.picture("ending")
        Stress.listen(); await wait(0.5)
        let (names, nameless) = Stress.spoken(in: item.pane)
        check(names.count >= 9 && nameless.isEmpty, "VoiceOver finds \(names.count) things, and every one has a name: \(names) \(nameless)")
        engine.declineMeetingEndOffer()
        check(await until { desk.model.face == .recording } && engine.state == .recording, "Keep Recording keeps recording")

        print("stopping")
        let id = engine.currentSession?.id
        desk.main()
        await wait(0.35); item.picture("folding")
        check(await until(20) { desk.model.face == .saved }, "it is saved")
        await wait(1.1); item.picture("saved")
        check(await until(20) { if case .fresh(let fresh)? = desk.model.card { fresh.id == id } else { false } }, "the meeting is offered")
        await wait(0.5); item.picture("fresh")
        if let id { desk.open(id) }
        check(await until { !windows().isEmpty }, "Open Meeting shows the window")
        check(NSApp.activationPolicy() == .regular, "and the app is in the Dock")
        check(!desk.isOpen, "and the pane is gone")
        check(engine.sessions.first { $0.id == id }?.markers?.count == 1, "the mark is in the meeting")
    }
}

extension StatusItem {
    var hasIcon: Bool { item.button?.image != nil && item.isVisible }
    var pane: PaneWindow { window }

    func openUnseen() {
        place.isUp = true
        window.setFrame(NSRect(origin: NSPoint(x: -4_000, y: 0), size: PanePlace.size), display: true)
        window.orderFrontRegardless()
        desk.isOpen = true
    }

    /// As a click does.
    func press() { item.button?.performClick(nil) }

    /// Clicks as the window server would send them, each way by itself.
    func hands() async {
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        guard let button = item.button, let under = button.window else { return print("no button") }
        func click(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) {
            let at = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            for type in type == .leftMouseDown ? [type, .leftMouseUp] : [type, .rightMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: under.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) { NSApp.postEvent(event, atStart: false) }
            }
        }
        print("the button", under.frame, under.className)
        button.performClick(nil); await wait(0.6)
        print("performClick: open \(desk.isOpen), by the system \(openedBySystem)"); close(); await wait(0.4); openedBySystem = false
        print("accessibility press: \(button.accessibilityPerformPress())"); await wait(0.6)
        print("   open \(desk.isOpen), by the system \(openedBySystem)"); close(); await wait(0.4); openedBySystem = false
        click(.leftMouseDown); await wait(0.8)
        print("mouse: open \(desk.isOpen), by the system \(openedBySystem)")
        click(.leftMouseDown); await wait(0.8)
        print("mouse again: open \(desk.isOpen)"); close(); await wait(0.4)
        click(.leftMouseDown, .option); await wait(1)
        print("Option-click: \(desk.engine.state), pane \(desk.isOpen)")
        click(.leftMouseDown, .option); await wait(1)
        print("Option-click again: \(desk.engine.state)")
        let timer = Timer(timeInterval: 0.8, repeats: false) { [weak self] _ in MainActor.assumeIsolated { print("menu:", self?.quick?.items.map { $0.isSeparatorItem ? "-" : $0.title + ($0.isEnabled ? "" : " (off)") } ?? []); self?.quick?.cancelTracking() } }
        RunLoop.main.add(timer, forMode: .common)
        click(.rightMouseDown); await wait(1.6)
        print("after the menu: pane \(desk.isOpen)")
    }

    func type(_ key: String) {
        let code: UInt16 = key == "\r" ? 36 : key == "\u{1B}" ? 53 : 0
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return }
        window.sendEvent(event)
    }

    func picture(_ name: String) {
        guard let index = CommandLine.arguments.firstIndex(of: "--pictures"), CommandLine.arguments.count > index + 1 else { return }
        let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Snapshot.save(window, to: folder.appendingPathComponent(name + ".png"))
    }
}
#endif
