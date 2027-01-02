#if DEBUG
import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeUI
import SwiftUI

/// The whole app, as it is, over a library that was invented.
///
///     Scribe --pretend <folder> [--microphone-from <sound> --call-from <sound>]
///     Scribe --panels <folder> [name …]      pictures of everything the menu bar can show
///
/// It has settings and a library of its own and touches nothing of the user's.
@MainActor
enum Pretend {
    private nonisolated static func folder(after flag: String) -> URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), arguments.count > index + 1 else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }
    nonisolated static var panels: URL? { folder(after: "--panels") }

    static var app: (RecordingEngine, Assistant)? { folder(after: "--pretend").map { make(in: $0, model: Snapshot.Quiet()) } }

    static func make(in root: URL, model: any ThinkingModel) -> (RecordingEngine, Assistant) {
        let name = "com.scribe.pretend", defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        // An answer to everything that would be asked on a first day.
        defaults.set("off", forKey: "meetingDetection")
        defaults.set("off", forKey: "improveAfterMeeting")
        let store = SessionStore(root: root.appendingPathComponent("Library"))
        if (try? FileManager.default.contentsOfDirectory(atPath: store.root.path))?.contains(where: { !$0.hasPrefix(".") }) != true { _ = try? Invented.fill(store) }
        LoginItem.shared.answered(false)
        UpdateWatch.shared.allowed = false
        let engine = RecordingEngine(settings: Settings(defaults: defaults), store: store, support: root.appendingPathComponent("Support"))
        return (engine, Assistant(engine: engine, model: model, folder: root.appendingPathComponent("Support")))
    }

    // MARK: Pictures

    static func draw(into folder: URL) -> Never {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { do { try await pictures(folder) } catch { print("panels failed: \(error)") }; exit(0) }
        NSApplication.shared.run()
        exit(0)
    }

    /// A desktop that is as loud as it gets, to see whether words can still be read on it.
    private struct Loud: View {
        var body: some View {
            ZStack {
                LinearGradient(colors: PrismLight.colours.map(Color.init(nsColor:)), startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 6) { ForEach(0..<14, id: \.self) { Text("Quarterly report, budget \($0 * 7919)").font(.system(size: 38, weight: .black)).foregroundStyle($0 % 2 == 0 ? .white : .black) } }.fixedSize()
            }
        }
    }

    private static func pictures(_ folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-panels-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (engine, assistant) = make(in: root, model: Snapshot.Quiet())
        engine.reloadSessions()
        for _ in 0..<100 where !engine.hasReadSessionsFolder { try await Task.sleep(for: .milliseconds(20)) }
        assistant.load()
        for _ in 0..<100 where assistant.promises.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        if let index = CommandLine.arguments.firstIndex(of: "--text"), let size = CommandLine.arguments.dropFirst(index + 1).first.flatMap(Double.init) { TextScale.shared.pretend(size) }
        let wanted = CommandLine.arguments.drop { $0 != "--panels" }.dropFirst(2).filter { !$0.hasPrefix("--") }

        let meeting = engine.sessions.first { assistant.insights[$0.id] != nil }!, insights = assistant.insights[meeting.id]!
        let today = TodayModel.make(promises: assistant.promises, hasInsights: true, unread: 0), mine = insights.insights.filter { $0.kind == .commitment && $0.ownerID == "you" }
        let soon = MenuBarModel.Soon(title: "Design review", people: ["Rishi Mehta", "Tara Khan"], start: Date().addingTimeInterval(350), before: assistant.before("Design review", ["Rishi Mehta", "Tara Khan"]))
        typealias Facts = MenuBarModel.Facts
        let scenes: [(String, (inout Facts) -> Void, MenuBarDesk.Hand?, String?)] = [
            ("rest", { _ in }, nil, nil),
            ("due", { $0.due = today.overdue + today.dueToday + assistant.promises.filter(\.isMine) }, nil, nil),
            ("soon", { $0.soon = soon }, nil, nil),
            ("call", { $0.call = .init(app: "Teams", title: "Design review") }, nil, nil),
            ("counting", { $0.call = .init(app: "Teams", title: "Design review", startsIn: 4) }, nil, nil),
            ("recording", { $0.state = .recording }, nil, nil),
            ("muted", { $0.state = .recording; $0.isMuted = true }, nil, nil),
            ("paused", { $0.state = .paused }, nil, nil),
            ("deaf", { $0.state = .recording; $0.troubles = [.sound(.cannotHearOthers)] }, nil, nil),
            ("ending", { $0.state = .recording; $0.ending = "Teams" }, nil, nil),
            ("saved", { $0.justSaved = 2_520 }, nil, nil),
            ("writing", { $0.fresh = .init(id: meeting.id, title: meeting.title, duration: 2_820, work: .writing("Listening again, carefully: 40%")) }, nil, nil),
            ("reading", { $0.fresh = .init(id: meeting.id, title: meeting.title, duration: 2_820, work: .reading(fraction: 0.5, label: "Reading part 2 of 4")) }, nil, nil),
            ("ready", { $0.fresh = .init(id: meeting.id, title: "Release moves to Monday", duration: 2_820, brief: insights.brief[0].text, promises: mine) }, nil, nil),
            ("short", { $0.fresh = .init(id: meeting.id, title: "2 January 2027, 14:02", duration: 34) }, nil, nil),
            ("full", { $0.troubles = [.disk(free: "2 GB", hours: 9, isCritical: true)] }, nil, nil),
            ("no-microphone", { $0.troubles = [.noMicrophone] }, nil, nil),
            ("message", { $0.troubles = [.message("System audio could not be rebuilt.")] }, nil, nil),
            ("first", { $0.needsSetUp = true }, nil, nil),
            ("ear-question", { _ in }, .ear, nil),
            ("ear", { $0.ear = .waiting; $0.due = today.overdue + today.dueToday }, nil, nil),
            ("ear-keeping", { $0.state = .recording; $0.ear = .keeping }, nil, nil),
            ("ask", { _ in }, .ask, nil),
            ("asked", { _ in }, .ask, "What did I promise this week?"),
        ]
        if wanted.isEmpty || wanted.contains("icons") { try icons(folder) }
        if wanted.contains("trio") {
            try await trio(scenes.filter { ["due", "recording", "ready"].contains($0.0) }.map { ($0.0, $0.1) }, engine, assistant, folder)
            if wanted.count == 1 { return }
        }
        let size = CGSize(width: PanePlace.size.width + 80, height: 720)
        for isLoud in CommandLine.arguments.contains("--loud") ? [true] : [false] {
            for look in [NSAppearance.Name.aqua, .darkAqua] {
                let back = NSWindow(contentRect: CGRect(x: 60, y: 60, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                back.isReleasedWhenClosed = false
                back.appearance = NSAppearance(named: look)
                back.contentView = NSHostingView(rootView: CommandLine.arguments.contains("--hard") ? AnyView(look == .darkAqua ? Color.white : Color.black) : isLoud ? AnyView(Loud()) : AnyView(Wash()))
                back.orderFrontRegardless()
                for (name, change, hand, question) in scenes where wanted.isEmpty || wanted.contains(name) {
                    var facts = Facts()
                    change(&facts)
                    let desk = MenuBarDesk(engine: engine, assistant: assistant), place = PanePlace()
                    place.isUp = true
                    desk.pretend(facts, hand: hand, seconds: 724, endingIn: 42)
                    if let question { desk.asking.ask(question) }
                    let window = PaneWindow(AnyView(PaneFrame(desk: desk, place: place).toggleStyle(.ink).tint(Palette.ink)))
                    window.appearance = NSAppearance(named: look)
                    window.setFrame(CGRect(x: back.frame.minX + 40, y: back.frame.maxY - PanePlace.size.height - 34, width: PanePlace.size.width, height: PanePlace.size.height), display: true)
                    let icon = NSImageView(image: MenuBarIcon.image(MenuBarIcon.look(desk.model.face, bars: desk.strip.bars, left: 0.7, beat: 3, isStill: false)))
                    icon.frame = CGRect(x: size.width / 2 - 15, y: size.height - 28, width: 30, height: 18)
                    back.contentView?.addSubview(icon)
                    window.orderFrontRegardless()
                    window.makeKey()
                    try await Task.sleep(for: .milliseconds(hand == nil && name != "ready" ? 420 : 900))
                    try save([window, back], to: folder.appendingPathComponent("\(name)-\(look == .aqua ? "light" : "dark")\(isLoud ? "-loud" : "").png"))
                    icon.removeFromSuperview()
                    window.orderOut(nil)
                }
                back.orderOut(nil)
            }
        }
    }

    /// Before, while and after, beside each other and each under its icon: for the project's page.
    private static func trio(_ scenes: [(String, (inout MenuBarModel.Facts) -> Void)], _ engine: RecordingEngine, _ assistant: Assistant, _ folder: URL) async throws {
        struct Back: View {
            var faces: [(NSImage, String, Bool)]
            var body: some View {
                ZStack(alignment: .top) {
                    Wash()
                    HStack(spacing: 0) {
                        ForEach(faces.indices, id: \.self) { i in
                            HStack(spacing: 5) {
                                Image(nsImage: faces[i].0).renderingMode(.template).foregroundStyle(Palette.ink)
                                    .overlay(alignment: .topTrailing) { if faces[i].2 { Circle().fill(AngularGradient(colors: PrismLight.colours.map(Color.init(nsColor:)) + [Color(nsColor: PrismLight.colours[0])], center: .center)).frame(width: 7, height: 7).offset(x: 4, y: -2) } }
                                if !faces[i].1.isEmpty { Text(faces[i].1).font(.system(size: 13, weight: .medium)).monospacedDigit() }
                            }
                            .frame(width: 390)
                        }
                    }
                    .frame(height: 34).frame(maxWidth: .infinity).background(Palette.page.opacity(0.5))
                }
            }
        }
        let size = CGSize(width: 390 * 3 + 20, height: 590)
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            var windows: [PaneWindow] = [], faces: [(NSImage, String, Bool)] = []
            let back = NSWindow(contentRect: CGRect(x: 40, y: 60, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
            back.isReleasedWhenClosed = false
            back.appearance = NSAppearance(named: look)
            for (i, (name, change)) in scenes.enumerated() {
                var facts = MenuBarModel.Facts()
                change(&facts)
                // One of them, so that all three are about as high.
                facts.fresh?.promises.removeLast()
                let desk = MenuBarDesk(engine: engine, assistant: assistant), place = PanePlace()
                place.isUp = true
                desk.pretend(facts, hand: nil, seconds: 724, endingIn: nil)
                let window = PaneWindow(AnyView(PaneFrame(desk: desk, place: place).toggleStyle(.ink).tint(Palette.ink)))
                window.appearance = NSAppearance(named: look)
                let left = back.frame.minX + 10 + 390 * CGFloat(i) + (390 - PanePlace.size.width) / 2
                window.setFrame(CGRect(x: left, y: back.frame.maxY - 36 - PanePlace.size.height, width: PanePlace.size.width, height: PanePlace.size.height), display: true)
                windows.append(window)
                faces.append((MenuBarIcon.image(MenuBarIcon.look(desk.model.face, bars: [0.4, 0.9, 0.7, 1, 0.5], left: nil, beat: 0, isStill: false)), name == "recording" ? "12:04" : "", name == "ready"))
            }
            back.contentView = NSHostingView(rootView: Back(faces: faces))
            back.orderFrontRegardless()
            windows.forEach { $0.orderFrontRegardless() }
            windows.last?.makeKey()
            try await Task.sleep(for: .milliseconds(2_200))
            try save(windows + [back], to: folder.appendingPathComponent("trio-\(look == .aqua ? "light" : "dark").png"))
            (windows + [back]).forEach { $0.orderOut(nil) }
        }
    }

    /// Every face of the icon, in its own size and eight times as large, on light and on dark.
    private static func icons(_ folder: URL) throws {
        let faces: [(MenuBarModel.Face, String)] = [(.rest, "rest"), (.soon, "soon, call"), (.recording, "recording"), (.muted, "muted"), (.deaf, "one side"), (.paused, "paused"), (.ending, "ending"), (.saving, "saving"), (.saved, "saved"), (.ear, "ear"), (.earKeeping, "ear keeps"), (.earPaused, "ear paused"), (.trouble, "trouble")]
        let cell = CGSize(width: 250, height: 190), picture = NSImage(size: CGSize(width: cell.width * 7, height: cell.height * 4), flipped: false) { _ in
            for dark in [false, true] {
                (dark ? NSColor(white: 0.1, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
                CGRect(x: 0, y: dark ? 0 : cell.height * 2, width: cell.width * 7, height: cell.height * 2).fill()
                for (i, (face, name)) in faces.enumerated() {
                    let image = MenuBarIcon.image(MenuBarIcon.look(face, bars: [0.3, 0.9, 0.7, 1, 0.4], left: 0.7, beat: 3, isStill: false)), at = CGPoint(x: CGFloat(i % 7) * cell.width, y: (dark ? 0 : cell.height * 2) + CGFloat(1 - i / 7) * cell.height)
                    let tinted = NSImage(size: image.size, flipped: false) { box in image.draw(in: box); (dark ? NSColor.white : .black).set(); box.fill(using: .sourceAtop); return true }
                    tinted.draw(in: CGRect(x: at.x + 20, y: at.y + 40, width: image.size.width * 6, height: image.size.height * 6))
                    tinted.draw(in: CGRect(x: at.x + 210, y: at.y + 85, width: image.size.width, height: image.size.height))
                    (name as NSString).draw(at: CGPoint(x: at.x + 20, y: at.y + 12), withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: dark ? NSColor.white : .black])
                }
            }
            return true
        }
        guard let data = picture.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) else { return }
        try data.write(to: folder.appendingPathComponent("icons.png"))
    }

    /// Our own windows, one over the other, as they are on the screen.
    private static func save(_ windows: [NSWindow], to url: URL) throws {
        typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        let numbers = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: windows.count)
        defer { numbers.deallocate() }
        for (i, window) in windows.enumerated() { numbers[i] = UnsafeRawPointer(bitPattern: window.windowNumber) }
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray"), let list = CFArrayCreate(nil, numbers, windows.count, nil), let back = windows.last, let screen = NSScreen.screens.first else { return }
        let box = CGRect(x: back.frame.minX, y: screen.frame.maxY - back.frame.maxY, width: back.frame.width, height: back.frame.height)
        guard let image = unsafeBitCast(symbol, to: Capture.self)(box, list, 1)?.takeRetainedValue(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return print("could not capture \(url.lastPathComponent)") }
        try data.write(to: url)
        print(url.lastPathComponent)
    }
}

extension MenuBarDesk {
    /// Shows what these facts would show, without any of it happening.
    func pretend(_ facts: MenuBarModel.Facts, hand: Hand?, seconds: Int, endingIn: Int?) {
        set(MenuBarModel.make(facts), seconds: seconds, endingIn: endingIn)
        for i in 0..<SoundStrip.count {
            let turn = sin(Double(i) / 6.5), syllable = Float(0.10 + 0.55 * abs(sin(Double(i) * 1.7) * sin(Double(i) * 0.63)))
            invent(you: turn > 0 ? syllable : 0.002, others: turn <= 0 ? syllable : 0.002, isMuted: facts.isMuted && i > 20, isMarked: i == 27)
        }
        say("Then we ship on Monday, and I tell the client.")
        self.hand = hand
        isOpen = true
    }
}
#endif
