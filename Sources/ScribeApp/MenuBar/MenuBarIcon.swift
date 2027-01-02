import AppKit
import ScribeInsight

/// The face of Scribe in the menu bar: the five bars of the logo.
///
/// Full is on and empty is off. While it records it is a full capsule in which the bars are cut
/// out and move with the sound. It is drawn as a template, so that the menu bar gives it its
/// colour, on any desktop.
@MainActor
enum MenuBarIcon {
    /// The bars at rest, as in the logo.
    private static let shape: [CGFloat] = [0.42, 0.78, 1, 0.66, 0.36]
    private static let high: CGFloat = 16

    struct Look: Equatable {
        var face: MenuBarModel.Face
        /// From 0 to 1, for the five bars.
        var levels: [Int] = []
        /// How much of the time is left before it stops.
        var left: Int = 0
        /// Where a slow movement is, in steps, so that nothing is drawn twice.
        var beat = 0

        static let steps = 12
    }

    static let resting = [5, 8, 10, 7, 4]

    /// The full capsule, with the bars cut out of it.
    static func capsule(_ levels: [Int]) -> CGPath {
        let path = CGMutablePath(), box = CGRect(x: 0, y: 0, width: 30, height: 18)
        path.addRoundedRect(in: box.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6)
        for (i, height) in heights(levels).enumerated() { path.addRoundedRect(in: CGRect(x: box.midX - 8 + CGFloat(i) * 3.5, y: box.midY - height / 2, width: 2, height: height), cornerWidth: 1, cornerHeight: 1) }
        return path
    }

    private static func heights(_ levels: [Int]) -> [CGFloat] { zip(levels, shape).map { level, rest in 3 + 9.5 * CGFloat(level) / CGFloat(Look.steps) * (0.55 + 0.45 * rest) } }

    static func look(_ face: MenuBarModel.Face, bars: [Float], left: Double?, beat: Int, isStill: Bool) -> Look {
        var look = Look(face: face)
        switch face {
        case .recording: look.levels = isStill ? resting : bars.map { Int(($0 * Float(Look.steps)).rounded()) }
        case .ending: look.left = Int(((left ?? 1) * 30).rounded())
        case .ear: look.beat = isStill ? 3 : beat % 8
        default: break
        }
        return look
    }

    static func image(_ look: Look) -> NSImage {
        let size = NSSize(width: isWide(look.face) ? 30 : 20, height: 18)
        let image = NSImage(size: size, flipped: false) { box in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(.black)
            context.setStrokeColor(.black)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            draw(look, in: box, context)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func isWide(_ face: MenuBarModel.Face) -> Bool { switch face { case .recording, .muted, .deaf, .paused, .earKeeping: true; default: false } }

    private static func draw(_ look: Look, in box: CGRect, _ c: CGContext) {
        let middle = CGPoint(x: box.midX, y: box.midY)
        func capsule(full: Bool) {
            let path = CGPath(roundedRect: box.insetBy(dx: full ? 0.5 : 1.25, dy: full ? 0.5 : 1.25), cornerWidth: 6, cornerHeight: 6, transform: nil)
            c.addPath(path)
            if full { c.fillPath(); c.setBlendMode(.clear) } else { c.setLineWidth(1.5); c.strokePath() }
        }
        func bars(_ heights: [CGFloat], width: CGFloat = 2, gap: CGFloat = 1.5) {
            var x = middle.x - (CGFloat(heights.count) * (width + gap) - gap) / 2
            for height in heights {
                c.addPath(CGPath(roundedRect: CGRect(x: x, y: middle.y - height / 2, width: width, height: height), cornerWidth: width / 2, cornerHeight: min(height / 2, width / 2), transform: nil))
                x += width + gap
            }
            c.fillPath()
        }
        /// Two curves of sound beside something.
        func waves(_ strength: CGFloat) {
            c.setAlpha(strength)
            c.setLineWidth(1.4)
            for (from, to) in [(-0.55, 0.55), (.pi - 0.55, .pi + 0.55)] as [(CGFloat, CGFloat)] { c.addArc(center: middle, radius: 8.6, startAngle: from, endAngle: to, clockwise: false); c.strokePath() }
            c.setAlpha(1)
        }
        func symbol(_ name: String, points: CGFloat, weight: NSFont.Weight = .medium, isCut: Bool = false) {
            guard let picture = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: points, weight: weight)) else { return }
            let size = picture.size
            picture.draw(in: CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height), from: .zero, operation: isCut ? .destinationOut : .sourceOver, fraction: 1)
        }
        switch look.face {
        case .rest: bars(shape.map { $0 * (high - 2) })
        case .soon, .call:
            bars(shape.map { $0 * (high - 2) })
            // A notch around it, so that it is a dot of its own and not a part of a bar.
            let dot = CGRect(x: box.maxX - 6, y: box.maxY - 6.5, width: 5, height: 5)
            c.setBlendMode(.clear); c.fillEllipse(in: dot.insetBy(dx: -1.5, dy: -1.5)); c.setBlendMode(.normal); c.fillEllipse(in: dot)
        // Empty, it only keeps the room for the layers that move.
        case .recording: if !look.levels.isEmpty { c.addPath(Self.capsule(look.levels)); c.fillPath(using: .evenOdd) }
        case .deaf: capsule(full: true); c.setBlendMode(.normal); symbol("exclamationmark", points: 11, weight: .bold, isCut: true)
        case .muted:
            capsule(full: true)
            bars(shape.map { $0 * 9 })
            c.setBlendMode(.normal); c.setLineWidth(4); c.move(to: CGPoint(x: 6, y: box.maxY - 2.5)); c.addLine(to: CGPoint(x: box.maxX - 6, y: 2.5)); c.strokePath()
            c.setBlendMode(.clear); c.setLineWidth(1.6); c.move(to: CGPoint(x: 6.5, y: box.maxY - 3)); c.addLine(to: CGPoint(x: box.maxX - 6.5, y: 3)); c.strokePath()
        case .paused: capsule(full: false); bars([8, 8], width: 2.6, gap: 3.2)
        case .earKeeping: capsule(full: true); c.setBlendMode(.normal); symbol("ear.fill", points: 11, weight: .semibold, isCut: true)
        case .ending:
            c.setLineWidth(1.8); c.setAlpha(0.3); c.strokeEllipse(in: CGRect(x: middle.x - 7.6, y: middle.y - 7.6, width: 15.2, height: 15.2)); c.setAlpha(1)
            c.addArc(center: middle, radius: 7.6, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi * CGFloat(look.left) / 30, clockwise: true); c.strokePath()
            c.addPath(CGPath(roundedRect: CGRect(x: middle.x - 2.8, y: middle.y - 2.8, width: 5.6, height: 5.6), cornerWidth: 1.4, cornerHeight: 1.4, transform: nil)); c.fillPath()
        case .saving: bars([3, 3, 3, 3, 3])
        case .saved: c.setLineWidth(2.1); c.move(to: CGPoint(x: middle.x - 6, y: middle.y - 0.5)); c.addLine(to: CGPoint(x: middle.x - 2, y: middle.y - 4.5)); c.addLine(to: CGPoint(x: middle.x + 6, y: middle.y + 5)); c.strokePath()
        case .ear: symbol("ear.fill", points: 11.5); waves(0.35 + 0.65 * abs(sin(CGFloat(look.beat) / 8 * .pi)))
        case .earPaused: symbol("ear", points: 12.5); c.setLineWidth(1.5); c.move(to: CGPoint(x: middle.x - 6, y: middle.y + 7)); c.addLine(to: CGPoint(x: middle.x + 6, y: middle.y - 7)); c.strokePath()
        case .trouble: symbol("exclamationmark.triangle.fill", points: 13)
        }
    }
}
