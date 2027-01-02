import AppKit
import ScribeUI
import SwiftUI

/// A time in which only the digit that changes rolls.
///
/// SwiftUI can do this too, and draws the whole pane for every picture of it. That took 15% of a
/// processor core for one small movement a second. Here the system rolls the digit by itself.
@MainActor
struct RollingTime: NSViewRepresentable {
    var words: String
    var size: CGFloat
    var weight: NSFont.Weight
    var isRounded = false
    /// Time that is left runs the other way.
    var isBackwards = false
    @Environment(\.accessibilityReduceMotion) private var isStill

    private var font: NSFont {
        let plain = NSFont.monospacedDigitSystemFont(ofSize: TextSize.points(size), weight: weight)
        return isRounded ? plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: plain.pointSize) } ?? plain : plain
    }

    func makeNSView(context: Context) -> Digits { Digits() }
    func updateNSView(_ view: Digits, context: Context) { view.show(words, font, rolls: !isStill, isBackwards: isBackwards) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Digits, context: Context) -> CGSize? { Digits.size(words, font) }

    final class Digits: NSView {
        private var layers: [CATextLayer] = [], words: [Character] = [], font: NSFont?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError("not from a file") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); colour() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); let scale = window?.backingScaleFactor ?? 2; layers.forEach { $0.contentsScale = scale } }

        private static func width(_ one: Character, _ font: NSFont) -> CGFloat { (String(one) as NSString).size(withAttributes: [.font: font]).width }
        static func size(_ words: String, _ font: NSFont) -> CGSize { CGSize(width: words.reduce(0) { $0 + width($1, font) }.rounded(.up) + 1, height: (font.ascender - font.descender).rounded(.up)) }

        private func colour() { effectiveAppearance.performAsCurrentDrawingAppearance { let ink = NSColor(Palette.ink).cgColor; layers.forEach { $0.foregroundColor = ink } } }

        func show(_ text: String, _ font: NSFont, rolls: Bool, isBackwards: Bool) {
            let new = Array(text)
            guard new != words || font != self.font else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if new.count != words.count || font != self.font {
                layers.forEach { $0.removeFromSuperlayer() }
                layers = new.map { _ in
                    let one = CATextLayer()
                    one.font = font
                    one.fontSize = font.pointSize
                    one.contentsScale = window?.backingScaleFactor ?? 2
                    one.masksToBounds = true
                    layer?.addSublayer(one)
                    return one
                }
                colour()
                words = []
                self.font = font
            }
            var x: CGFloat = 0
            let height = Self.size(text, font).height
            for (i, one) in new.enumerated() {
                let width = Self.width(one, font)
                layers[i].frame = CGRect(x: x, y: 0, width: width + 1, height: height)
                x += width
                guard words.isEmpty || words[i] != one else { continue }
                if rolls, !words.isEmpty {
                    let roll = CATransition()
                    roll.type = .push
                    roll.subtype = isBackwards ? .fromTop : .fromBottom
                    roll.duration = 0.18
                    roll.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    layers[i].add(roll, forKey: "roll")
                }
                layers[i].string = String(one)
            }
            words = new
        }
    }
}
