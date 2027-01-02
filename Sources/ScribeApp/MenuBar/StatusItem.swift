import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// The icon in the menu bar, and the window of the pane that hangs from it.
///
/// Of its own and not the system's ready-made one, because that one cannot draw a moving icon,
/// grow smoothly, take a right-click, or be opened by a key. From macOS 27 on it is the system
/// that says when the pane comes and goes, so that the arrow keys work along the menu bar.
@MainActor
final class StatusItem: NSObject, NSMenuDelegate {
    let desk: MenuBarDesk
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let window: PaneWindow
    let place = PanePlace()
    private let spark = Spark()
    private let moving = Moving()
    private var clicks: [Any] = []
    private var look: MenuBarIcon.Look?
    private var system: AnyObject?
    private var beat: Timer?
    private var step = 0

    #if DEBUG
    /// To measure what the icon costs.
    var isPretendingToBeGone = false
    var openedBySystem = false
    /// How long drawing took so far, in milliseconds, and how often.
    var drew = 0.0, draws = 0
    #endif

    /// Remembered, because it is asked for ten times a second and the system takes its time to say.
    private var isStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var hasSeveral = NSScreen.screens.count > 1

    init(_ desk: MenuBarDesk) {
        self.desk = desk
        window = PaneWindow(AnyView(PaneFrame(desk: desk, place: place).toggleStyle(.ink).tint(Palette.ink)))
        super.init()
        item.autosaveName = "Scribe"
        desk.close = { [weak self] in self?.close() }
        desk.onChange = { [weak self] in self?.draw() }
        window.onKey = { [weak self] in self?.key($0) ?? false }
        window.onEscape = { [weak self] in self?.escape() }
        guard let button = item.button else { return }
        button.imagePosition = .imageLeading
        button.toolTip = "Scribe. Right-click for a menu, Option-click to start and stop"
        button.addSubview(moving)
        button.addSubview(spark)
        listen(to: button)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.isStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion; self?.draw() } }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.hasSeveral = NSScreen.screens.count > 1; self?.kept = nil; self?.draw() } }
        desk.start()
        draw()
    }

    // MARK: Clicks

    private func listen(to button: NSStatusBarButton) {
        // Before anybody else sees them: these two do not open the pane.
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak button] event in
            guard let self, let button, event.window === button.window else { return event }
            if event.type == .rightMouseDown || event.modifierFlags.contains(.control) { self.menu(); return nil }
            if event.modifierFlags.contains(.option) { self.close(); self.desk.main(); return nil }
            self.pressed()
            return nil
        }
        // For VoiceOver and the keyboard, which press without a mouse.
        button.target = self
        button.action = #selector(pressed)
        button.sendAction(on: [.leftMouseDown])
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            let session = PaneSession(self)
            system = session
            item.expandedInterfaceDelegate = session
        }
        #endif
    }

    /// A press can come as an event, as the action of the button, and from the system, and it is not
    /// written anywhere which of them it will be. The first one counts, and the others are the same press.
    private func isNew() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastPress = now }
        return now - lastPress > 0.25
    }
    private var lastPress = 0.0

    @objc private func pressed() { if isNew() { desk.isOpen ? close() : open() } }

    /// The system says that the pane is wanted.
    fileprivate func begin() {
        #if DEBUG
        openedBySystem = true
        #endif
        guard isNew() else { return }
        if NSEvent.pressedMouseButtons & 2 != 0 || NSEvent.modifierFlags.contains(.control) { endSession(); return menu() }
        if NSEvent.modifierFlags.contains(.option) { endSession(); return desk.main() }
        open()
    }

    private func endSession() {
        #if compiler(>=6.4)
        if #available(macOS 27, *) { item.expandedInterfaceSession?.cancel() }
        #endif
    }

    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "." { if desk.engine.state.canStop { desk.engine.stop() }; return true }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "," { desk.open(pane: "settings"); return true }
            return false
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "\u{1B}": escape()
        // Return starts, and does not stop: a second one by mistake would end a meeting.
        case "\r": guard desk.engine.state == .idle else { return false }; desk.record()
        case "m": desk.mute()
        case "p": guard desk.engine.state.isActive else { return false }; desk.pause()
        case "d": desk.mark()
        case "a": desk.hand = desk.hand == .ask ? nil : .ask
        default: return false
        }
        return true
    }

    /// The question first, and then the pane.
    private func escape() { if desk.hand != nil { desk.hand = nil; window.makeFirstResponder(nil) } else { close() } }

    // MARK: The pane

    func open() {
        guard !desk.isOpen, let button = item.button, let under = button.window else { return }
        let screen = under.screen ?? NSScreen.main
        place.put(window, under: under.convertToScreen(button.convert(button.bounds, to: nil)), on: screen?.visibleFrame ?? .zero)
        place.isUp = true
        window.orderFrontRegardless()
        window.makeKey()
        button.highlight(true)
        // In the next turn, or the pane would be there at once and not grow.
        DispatchQueue.main.async { self.desk.isOpen = true }
        clicks = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in MainActor.assumeIsolated { self?.close() } },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                if let self, let other = event.window, other !== self.window, other !== self.item.button?.window, other.level.rawValue < NSWindow.Level.popUpMenu.rawValue { self.close() }
                return event
            },
        ].compactMap { $0 }
    }

    func close() {
        guard desk.isOpen else { return }
        #if DEBUG
        if Drive.isRequested { print("closed by", Thread.callStackSymbols.dropFirst().prefix(7).map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ").prefix(110) }.joined(separator: " < ")) }
        #endif
        desk.isOpen = false
        clicks.forEach(NSEvent.removeMonitor)
        clicks = []
        item.button?.highlight(false)
        endSession()
        Task {
            try? await Task.sleep(for: .milliseconds(isStill ? 20 : 170))
            if !desk.isOpen { window.orderOut(nil); keepReady() }
        }
    }

    /// Put up beforehand, it is there at once when it is wanted. But not while it records.
    private func keepReady() {
        let wanted = desk.isOpen || !desk.model.isLive
        if place.isUp != wanted { place.isUp = wanted }
    }

    // MARK: The quick menu

    private(set) weak var quick: NSMenu?
    private func menu() {
        close()
        guard let button = item.button else { return }
        let menu = NSMenu(), engine = desk.engine
        quick = menu
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String?, key: String = "", modifiers: NSEvent.ModifierFlags = .command, isOn: Bool = false, isEnabled: Bool = true, _ action: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(Choice.choose), keyEquivalent: key), choice = Choice(action)
            item.keyEquivalentModifierMask = modifiers
            item.target = choice
            item.representedObject = choice
            item.isEnabled = isEnabled
            item.state = isOn ? .on : .off
            item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            menu.addItem(item)
        }
        if engine.state.isActive {
            add("Stop and Save", "stop.fill") { engine.stop() }
            add(engine.state == .paused ? "Resume" : "Pause", engine.state == .paused ? "play.fill" : "pause.fill") { [desk] in desk.pause() }
            add("Mark This Moment", "bookmark", key: "m", modifiers: [.option, .command]) { [desk] in desk.mark() }
            add(engine.isMicrophoneMuted ? "Unmute My Voice" : "Mute My Voice", engine.isMicrophoneMuted ? "mic" : "mic.slash", isEnabled: engine.settings.micEnabled) { [desk] in desk.mute() }
        } else { add(desk.model.button, "record.circle", isEnabled: engine.state == .idle) { [desk] in desk.record() } }
        menu.addItem(.separator())
        add("Always Listening", "ear", isOn: engine.alwaysListening.mode.isArmed) { engine.alwaysListening.mode.isArmed ? engine.alwaysListening.turnOff() : engine.alwaysListening.turnOn() }
        menu.addItem(.separator())
        add("Open Scribe", nil) { [desk] in desk.open(pane: engine.state.isActive ? "live" : "today") }
        add("Settings…", nil, key: ",") { [desk] in desk.open(pane: "settings") }
        menu.addItem(.separator())
        add("Quit Scribe", nil, key: "q") { NSApp.terminate(nil) }
        button.highlight(true)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 5 : -5), in: button)
        button.highlight(false)
    }

    private final class Choice: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func choose() { action() }
    }

    // MARK: The icon

    /// Called ten times a second while it records. What has not changed is not drawn.
    ///
    /// A new picture or a new title makes the system put the whole item together again, and copy
    /// it. Ten times a second that took 6% of a processor core, and once a second still 1.2%. So
    /// what moves are layers over it, which take a quarter of a percent.
    private func draw() {
        #if DEBUG
        if isPretendingToBeGone { return }
        let begun = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        defer { drew += Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - begun) / 1e6; draws += 1 }
        #endif
        guard let button = item.button else { return }
        let model = desk.model
        beat(while: model.face == .ear && !isStill)
        if !window.isVisible { keepReady() }
        var new = MenuBarIcon.look(model.face, bars: desk.strip.bars, left: desk.engine.meetingEndOffer.flatMap { offer in offer.deadline.flatMap { end in desk.endingIn.map { Double($0) / max(1, end.timeIntervalSince(offer.raisedAt)) } } }, beat: step, isStill: isStill)
        let levels = new.levels
        // On every other screen the menu bar has a copy of the item without its layers.
        if model.face == .recording { new.levels = hasSeveral ? MenuBarIcon.resting : [] }
        if new != look {
            if new.face == .call, look?.face != .call, !isStill { knock(button) }
            look = new
            button.image = MenuBarIcon.image(new)
        }
        let words = switch model.face {
        case .recording, .muted, .deaf, .paused, .earKeeping: formatDuration(TimeInterval(desk.seconds))
        case .ending: desk.endingIn.map { "Stopping \(formatDuration(TimeInterval($0)))" } ?? formatDuration(TimeInterval(desk.seconds))
        case .call: desk.engine.meetingOffer?.startsIn.map { "\($0)" } ?? ""
        default: ""
        }
        if hasSeveral {
            if button.title != " " + words { button.attributedTitle = NSAttributedString(string: words.isEmpty ? "" : " " + words, attributes: [.font: Moving.font]) }
            moving.show(nil, nil, in: button)
        } else {
            // The title only keeps the room, and changes when there is a digit more.
            let room = String(words.map { $0.isNumber ? "0" : $0 })
            if room != kept { kept = room; button.attributedTitle = NSAttributedString(string: room.isEmpty ? "" : " " + room, attributes: [.font: Moving.font, .foregroundColor: NSColor.clear]); button.layoutSubtreeIfNeeded() }
            moving.show(model.face == .recording ? levels : nil, words.isEmpty ? nil : words, in: button)
        }
        let spoken = model.spoken + (desk.hasNews ? ". A meeting was read, and its summary is ready" : "")
        if spoken != said { said = spoken; button.setAccessibilityLabel(spoken) }
        spark.show(desk.hasNews && !desk.isOpen, isStill: isStill)
        guard desk.hasNews else { return }
        let at = NSPoint(x: (button.bounds.width + 20) / 2 - 5, y: button.isFlipped ? 2 : button.bounds.height - 9)
        if spark.frame.origin != at { spark.setFrameOrigin(at) }
    }
    private var kept: String?, said = ""

    /// The slow breath of the ear: four times a second, and only as long as it listens.
    private func beat(while isOn: Bool) {
        guard isOn != (beat != nil) else { return }
        beat?.invalidate()
        beat = nil
        guard isOn else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step += 1; self?.draw() } }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        beat = timer
    }

    /// Twice, lightly, as somebody knocks at a door.
    private func knock(_ button: NSStatusBarButton) {
        button.wantsLayer = true
        let up = CAKeyframeAnimation(keyPath: "transform.translation.y")
        up.values = [0, 3, 0, 2, 0]
        up.keyTimes = [0, 0.2, 0.42, 0.6, 0.85]
        up.duration = 0.5
        button.layer?.add(up, forKey: "knock")
    }
}

#if compiler(>=6.4)
/// The system's own way for a pane that hangs from the menu bar.
@available(macOS 27, *)
@MainActor
private final class PaneSession: NSObject, @preconcurrency NSStatusItemExpandedInterfaceDelegate {
    private weak var item: StatusItem?
    init(_ item: StatusItem) { self.item = item }
    func statusItem(_ statusItem: NSStatusItem, didBegin expandedInterfaceSession: NSStatusItemExpandedInterfaceSession) { item?.begin() }
    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) { item?.close() }
}
#endif

/// What moves over the icon: the bars in the capsule, and the time.
private final class Moving: NSView {
    static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    private let bars = CAShapeLayer(), time = CATextLayer()
    private var levels: [Int]?, words: String?, isDark: Bool?
    private var room = -1

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        bars.fillRule = .evenOdd
        time.font = Self.font
        time.fontSize = Self.font.pointSize
        for one in [bars, time] as [CALayer] { one.actions = ["path": NSNull(), "contents": NSNull(), "hidden": NSNull(), "position": NSNull(), "bounds": NSNull(), "foregroundColor": NSNull(), "fillColor": NSNull()]; layer?.addSublayer(one) }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("not from a file") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { false }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); colour() }

    /// The menu bar gives a template its colour. A layer has to ask what that is.
    private func colour() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        guard isDark != self.isDark else { return }
        self.isDark = isDark
        let ink = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(isDark ? 1 : 0.85).cgColor
        bars.fillColor = ink
        time.foregroundColor = ink
    }

    func show(_ levels: [Int]?, _ words: String?, in button: NSStatusBarButton) {
        let hasMoved = frame != button.bounds
        if hasMoved { frame = button.bounds }
        if isDark == nil { colour() }
        if levels != self.levels {
            self.levels = levels
            bars.isHidden = levels == nil
            if let levels { bars.path = MenuBarIcon.capsule(levels) }
        }
        let room = words?.count ?? 0
        if words != self.words { self.words = words; time.isHidden = words == nil; time.string = words }
        // To ask the button where everything is takes longer than all the rest.
        guard hasMoved || room != self.room, levels != nil || words != nil, let cell = button.cell as? NSButtonCell else { return }
        self.room = room
        let scale = window?.backingScaleFactor ?? 2
        if time.contentsScale != scale { time.contentsScale = scale; bars.contentsScale = scale }
        // Where the system put the picture and the words that only keep the room.
        func turned(_ box: NSRect) -> NSRect { button.isFlipped ? NSRect(x: box.minX, y: button.bounds.height - box.maxY, width: box.width, height: box.height) : box }
        let image = turned(cell.imageRect(forBounds: button.bounds)), title = turned(cell.titleRect(forBounds: button.bounds))
        bars.frame = image
        let space = (" " as NSString).size(withAttributes: [.font: Self.font]).width
        time.frame = NSRect(x: title.minX + space, y: title.minY, width: title.width + 20, height: title.height)
    }
}

/// The one coloured thing in the menu bar: the AI has something for you.
private final class Spark: NSView {
    private let light = CAGradientLayer()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
        wantsLayer = true
        light.type = .conic
        light.startPoint = CGPoint(x: 0.5, y: 0.5)
        light.endPoint = CGPoint(x: 0.5, y: 0)
        light.colors = (PrismLight.colours + PrismLight.colours.prefix(1)).map(\.cgColor)
        light.frame = bounds
        light.cornerRadius = 3.5
        light.transform = CATransform3DMakeScale(0, 0, 1)
        layer?.addSublayer(light)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("not from a file") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var isShown = false
    func show(_ wanted: Bool, isStill: Bool) {
        guard wanted != isShown else { return }
        isShown = wanted
        CATransaction.begin()
        CATransaction.setDisableActions(isStill)
        CATransaction.setAnimationDuration(0.3)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.3, 1.6, 0.5, 1))
        light.transform = wanted ? CATransform3DIdentity : CATransform3DMakeScale(0, 0, 1)
        CATransaction.commit()
    }
}

/// A clear window, a little larger than the pane, so that the pane can grow and throw a shadow
/// without the window ever changing its size.
final class PaneWindow: NSPanel {
    var onKey: (NSEvent) -> Bool = { _ in false }
    var onEscape: () -> Void = {}

    init(_ view: AnyView) {
        super.init(contentRect: NSRect(origin: .zero, size: PanePlace.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        autorecalculatesKeyViewLoop = true
        setAccessibilityTitle("Scribe")
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        contentView = host
    }
    override var canBecomeKey: Bool { true }
    /// Escape, when a field has the keys.
    override func cancelOperation(_ sender: Any?) { onEscape() }
    override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
}

/// Where the pane hangs.
@MainActor
@Observable
final class PanePlace {
    static let margin: CGFloat = 46, gap: CGFloat = 7
    static var width: CGFloat { grown(344) }
    static var size: NSSize { NSSize(width: width + 2 * margin, height: 860) }
    /// A measure that grows with the size that was chosen for text, and more slowly than the text.
    static func grown(_ size: CGFloat) -> CGFloat { (size * (1 + (TextScale.shared.factor - 1) * 0.65)).rounded() }
    /// Where the icon is above the pane, from 0 to 1.
    private(set) var icon = 0.5
    /// Whether the pane is put up in its window. Hidden is not enough: views that nobody sees go
    /// on drawing themselves, and while it recorded that took 40% of a processor core.
    var isUp = false

    func put(_ window: NSWindow, under icon: NSRect, on screen: NSRect) {
        let edge: CGFloat = 8
        let left = min(max(icon.midX - Self.width / 2, screen.minX + edge), screen.maxX - Self.width - edge)
        self.icon = min(1, max(0, (icon.midX - left) / Self.width))
        window.setFrame(NSRect(x: left - Self.margin, y: icon.minY - Self.size.height, width: Self.size.width, height: Self.size.height), display: false)
    }
}
