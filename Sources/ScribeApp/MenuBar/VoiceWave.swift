import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// The bars of the logo, as an instrument: you above the line, and the others below it.
///
/// At rest they are a row of dots that rise under the pointer like strings. While it records they
/// are the last four seconds. When it stops they run together and become a tick.
@MainActor
struct VoiceWave: View {
    let desk: MenuBarDesk
    @Environment(\.accessibilityReduceMotion) private var isStill

    static var height: CGFloat { PanePlace.grown(84) }

    private var isLive: Bool { desk.model.isLive }

    var body: some View {
        // Everything that changes how it looks is read here, so that it is told.
        Wave(desk: desk, isStill: isStill, face: desk.model.face, isLive: isLive, isOpen: desk.isOpen, isDeaf: desk.engine.trackNotice == .cannotHearOthers, hasOthers: desk.engine.settings.systemAudioEnabled)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .topLeading) { side("You", isShown: isLive).padding(.top, 2) }
            .overlay(alignment: .bottomLeading) { side("Others", isShown: isLive && desk.engine.settings.systemAudioEnabled).padding(.bottom, 2) }
            .accessibilityElement()
            .accessibilityHidden(!isLive)
            .accessibilityLabel(isLive ? spoken : "")
    }

    private func side(_ name: String, isShown: Bool) -> some View {
        Text(name).font(.sized(11, weight: .semibold)).foregroundStyle(Palette.quiet)
            .opacity(isShown ? 1 : 0).animation(isStill ? nil : .easeOut(duration: 0.3), value: isShown).accessibilityHidden(true).allowsHitTesting(false)
    }

    private var spoken: String {
        let _ = desk.seconds
        let heard = desk.strip.moments.suffix(20), you = heard.contains { $0.you > 0.17 }, others = heard.contains { $0.others > 0.17 }
        return switch (you, others) { case (true, true): "You and the others are being heard"; case (true, false): "You are being heard"; case (false, true): "The others are being heard"; default: "Nobody is speaking" }
    }

    /// Layers, and not a picture that is painted again and again. A moving view makes the whole
    /// pane draw itself with it, glass and all, and that took half a processor core. Here the
    /// bars are set ten times a second, and the system lets them glide in between.
    private struct Wave: NSViewRepresentable {
        let desk: MenuBarDesk
        var isStill: Bool, face: MenuBarModel.Face, isLive: Bool, isOpen: Bool, isDeaf: Bool, hasOthers: Bool

        func makeNSView(context: Context) -> WaveView { WaveView(desk) }
        func updateNSView(_ view: WaveView, context: Context) {
            view.isStill = isStill
            view.isDeaf = isDeaf
            view.hasOthers = hasOthers
            view.change(to: isLive ? (face == .paused ? .paused : .live) : face == .saving || face == .saved ? .ending : .strings, isOpen: isOpen)
        }
        static func dismantleNSView(_ view: WaveView, coordinator: ()) { view.rest() }
    }
}

@MainActor
final class WaveView: NSView {
    enum Mode { case strings, live, paused, ending }

    private static let fold = 0.7, tick = 0.32
    /// From one bar to the next, so that they fill the pane however wide it is.
    private var step: CGFloat { bounds.width / CGFloat(SoundStrip.count) }
    private var bar: CGFloat { (step * 3 / 7).rounded() }

    private let desk: MenuBarDesk
    var isStill = false, isDeaf = false, hasOthers = true
    private var mode = Mode.strings, isOpen = false
    private let strings = Strings()
    private var pointer: CGFloat?
    private var link: CADisplayLink?
    private var until = Date.distantPast

    /// What glides, and what hides its past.
    private let strip = CALayer(), fade = CAGradientLayer(), shown = CALayer()
    private let loud = CAShapeLayer(), pale = CAShapeLayer(), hollow = CAShapeLayer(), check = CAShapeLayer()

    init(_ desk: MenuBarDesk) {
        self.desk = desk
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        for one in [loud, pale, hollow, check] { one.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "position": NSNull(), "bounds": NSNull(), "transform": NSNull()] }
        for one in [strip, fade, shown] as [CALayer] { one.actions = ["position": NSNull(), "bounds": NSNull(), "sublayerTransform": NSNull(), "opacity": NSNull()] }
        hollow.fillColor = nil
        hollow.lineWidth = 1
        check.fillColor = nil
        check.lineWidth = 3.5
        check.lineCap = .round
        check.lineJoin = .round
        for one in [pale, hollow, loud] { strip.addSublayer(one) }
        shown.addSublayer(strip)
        fade.colors = [CGColor.clear, CGColor.clear, CGColor.black, CGColor.black]
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(shown)
        layer?.addSublayer(check)
        desk.onMove = { [weak self] in self?.moved() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("not from a file") }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        for one in [shown, strip, loud, pale, hollow, check, fade] as [CALayer] { one.frame = bounds }
        fade.locations = [0, NSNumber(value: Double(step * 4 / max(1, bounds.width))), NSNumber(value: Double(step * 12 / max(1, bounds.width))), 1]
        draw()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); colour() }
    private func colour() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink = NSColor(Palette.ink).cgColor, silver = NSColor(Palette.silver).cgColor
            loud.fillColor = ink; pale.fillColor = silver; hollow.strokeColor = silver; check.strokeColor = ink
        }
    }

    // MARK: What it is

    func change(to new: Mode, isOpen: Bool) {
        let opens = isOpen && !self.isOpen, changes = new != mode
        self.isOpen = isOpen
        mode = new
        colour()
        shown.mask = new == .live || new == .paused ? fade : nil
        strip.removeAnimation(forKey: "breath")
        if changes { strip.removeAnimation(forKey: "glide"); strings.rest() }
        switch new {
        case .strings: if opens, !isStill { strings.ripple(); play(1.6) }
        case .ending: if changes || opens { play(2.6) }
        case .paused:
            guard !isStill, isOpen else { break }
            let breath = CABasicAnimation(keyPath: "transform.scale.y")
            breath.fromValue = 1; breath.toValue = 0.84
            breath.duration = 1.9; breath.autoreverses = true; breath.repeatCount = .infinity
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            strip.add(breath, forKey: "breath")
        case .live: break
        }
        draw()
    }

    func rest() { link?.invalidate(); link = nil }

    /// Ten times a second, while it records.
    private func moved() {
        guard mode == .live, isOpen else { return }
        draw()
        guard !isStill else { return }
        let glide = CABasicAnimation(keyPath: "transform.translation.x")
        glide.fromValue = 0; glide.toValue = -step
        // A little longer than it takes, so that it never stands still when the next one is late.
        glide.duration = SoundStrip.step * 1.04
        glide.fillMode = .forwards
        glide.isRemovedOnCompletion = false
        strip.add(glide, forKey: "glide")
    }

    /// Draws it for every picture on the screen, for a while: for the strings, and for the end.
    private func play(_ seconds: Double) {
        until = max(until, Date().addingTimeInterval(isStill ? 0 : seconds))
        // Where no pictures come, in a window that is covered or before there is one, what was in
        // the air would stay there.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.1) { [weak self] in self?.settle() }
        guard link == nil, !isStill, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(picture))
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    @objc private func picture() {
        draw()
        settle()
    }

    private func settle() {
        guard Date() > until, pointer == nil || mode != .strings else { return }
        if mode == .strings { strings.rest() }
        rest()
        draw()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let left = until.timeIntervalSinceNow
        if window == nil { rest() } else if left > 0 { play(left) }
    }

    // MARK: Hands

    override func mouseMoved(with event: NSEvent) { point(event) }
    override func mouseEntered(with event: NSEvent) { point(event) }
    override func mouseExited(with event: NSEvent) { pointer = nil; if mode == .strings { play(1.6) } }
    private func point(_ event: NSEvent) {
        guard mode == .strings else { return }
        pointer = convert(event.locationInWindow, from: nil).x
        play(1.6)
        if isStill { draw() }
    }
    override func mouseDown(with event: NSEvent) {
        guard mode == .strings, !isStill else { return }
        strings.pluck(at: convert(event.locationInWindow, from: nil).x / step)
        play(2)
    }

    // MARK: Drawing

    private func draw() {
        guard bounds.width > 0 else { return }
        let now = Date(), middle = bounds.height / 2, ink = CGMutablePath(), silver = CGMutablePath(), empty = CGMutablePath()
        func pill(_ path: CGMutablePath, _ x: CGFloat, _ y: CGFloat, _ height: CGFloat) { path.addRoundedRect(in: CGRect(x: x, y: y, width: bar, height: height), cornerWidth: min(bar, height) / 2, cornerHeight: min(bar, height) / 2) }
        func ease(_ x: Double) -> CGFloat { CGFloat(1 - pow(1 - min(1, max(0, x)), 3)) }
        var done: CGFloat = 0
        defer {
            loud.path = ink; pale.path = silver; hollow.path = empty
            check.path = done > 0 ? Self.tick(in: bounds) : nil
            check.strokeEnd = done
        }

        switch mode {
        case .strings:
            let at = pointer.map { $0 / step }
            if !isStill { strings.move(towards: at, at: now) }
            for i in 0..<SoundStrip.count {
                let rise = max(0, isStill ? Strings.pull(at, i) : strings.height[i])
                pill(rise > 2 ? ink : silver, CGFloat(i) * step, middle - bar / 2 - rise / 2, bar + rise)
            }
        case .live, .paused, .ending:
            if mode == .ending, let ticked = desk.tickedAt, now >= ticked || isStill { done = isStill ? 1 : max(0.01, ease(now.timeIntervalSince(ticked) / Self.tick)); return }
            let fold = mode == .ending ? desk.foldedAt.map { isStill ? 1 : ease(now.timeIntervalSince($0) / Self.fold) } ?? 0 : 0, tall = middle - 4, gap = 1 - fold
            let paint = mode == .paused ? silver : ink
            for (i, moment) in desk.strip.moments.enumerated() {
                var x = CGFloat(i) * step
                x += (bounds.width / 2 - bar / 2 - x) * fold
                let up = max(1.5, CGFloat(moment.you) * tall * gap), down = max(1.5, CGFloat(moment.others) * tall * gap)
                if moment.isMuted { empty.addRoundedRect(in: CGRect(x: x + 0.3, y: middle - 8, width: 2.4, height: 6.6), cornerWidth: 1.2, cornerHeight: 1.2) } else { pill(paint, x, middle - gap - up, up) }
                if isDeaf, moment.others < 0.02 { if i % 2 == 1 { pill(silver, x, middle + 2, 1.5) } } else if hasOthers { pill(paint, x, middle + gap, down) }
                if moment.isMarked, fold == 0 {
                    ink.addRect(CGRect(x: x + 1, y: 3, width: 1.2, height: bounds.height - 6))
                    ink.addLines(between: [CGPoint(x: x + 1, y: 2), CGPoint(x: x + 11, y: 6.5), CGPoint(x: x + 1, y: 11)])
                    ink.closeSubpath()
                }
            }
        }
    }

    private static func tick(in box: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: box.midX - 13, y: box.midY + 1), CGPoint(x: box.midX - 4, y: box.midY + 10), CGPoint(x: box.midX + 14, y: box.midY - 10)])
        return path
    }

    /// Strings that are pulled, and ring out.
    private final class Strings {
        private(set) var height = [CGFloat](repeating: 0, count: SoundStrip.count)
        private var speed = [CGFloat](repeating: 0, count: SoundStrip.count)
        /// Knocks that are still to come, and when.
        private var knocks: [(string: Int, at: Date, force: CGFloat)] = []
        private var last = Date.distantPast

        static func pull(_ pointer: CGFloat?, _ string: Int) -> CGFloat {
            guard let pointer else { return 0 }
            let away = abs(CGFloat(string) + 0.2 - pointer)
            return away < 6.5 ? cos(away / 6.5 * .pi / 2) * 24 : 0
        }
        func rest() { height = height.map { _ in 0 }; speed = height; knocks = [] }
        func pluck(at pointer: CGFloat) { for i in height.indices { knocks.append((i, Date().addingTimeInterval(Double(abs(CGFloat(i) - pointer)) * 0.014), 11)) } }
        func ripple() { for i in height.indices { knocks.append((i, Date().addingTimeInterval(0.06 + Double(i) * 0.009), 4.5)) } }

        func move(towards pointer: CGFloat?, at now: Date) {
            // In steps of a sixtieth, whatever the screen does, or it would swing faster on a faster one.
            let passed = now.timeIntervalSince(last) * 60
            guard passed >= 0.9 else { return }
            last = now
            for knock in knocks where knock.at <= now { speed[knock.string] += knock.force }
            knocks.removeAll { $0.at <= now }
            for _ in 0..<min(6, max(1, Int(passed.rounded()))) {
                for i in height.indices {
                    speed[i] = (speed[i] + (Self.pull(pointer, i) - height[i]) * 0.16) * 0.78
                    height[i] += speed[i]
                }
            }
        }
    }
}
