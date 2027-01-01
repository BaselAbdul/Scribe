// make-dark-icon.swift: the app icon for the dark.
//
// The same logo, seen at night: the tile is the black that is seen with closed eyes, and the
// ribbon is silver. The satin of the ribbon is the one of the master artwork. Every pixel of it
// is made lighter by one curve that only rises, so what shone still shines and the light still
// comes from the upper right.
//
// Lifting a mark off a shaded page by its tones is guesswork. This cuts it out by its outline
// instead, which is known: it is the one in Sources/ScribeUI/Ribbon.swift, which was drawn over
// this very artwork. Keep the two the same.
//
// Build: swiftc -O -target arm64-apple-macos14.4 make-dark-icon.swift -o make-dark-icon
// Usage: make-dark-icon <master.jpg> <folder>
// Makes ribbon.png and wave.png, which are transparent, and dark.png, which has everything.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let side = 1_024, space = CGColorSpace(name: CGColorSpace.sRGB)!

func fail(_ why: String) -> Never { FileHandle.standardError.write(Data("error: \(why)\n".utf8)); exit(1) }
func grey(_ v: CGFloat, _ a: CGFloat = 1, blue: CGFloat = 0) -> CGColor { CGColor(colorSpace: space, components: [v, v, min(1, v + blue), a])! }
func canvas() -> CGContext {
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: 0, y: CGFloat(side)); context.scaleBy(x: 1, y: -1)
    context.interpolationQuality = .high
    return context
}
func write(_ image: CGImage, _ url: URL) {
    guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { fail("cannot write \(url.path)") }
    CGImageDestinationAddImage(file, image, nil)
    if !CGImageDestinationFinalize(file) { fail("cannot write \(url.path)") }
}

guard CommandLine.arguments.count == 3 else { fail("usage: make-dark-icon <master.jpg> <folder>") }
guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, nil), let master = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("cannot read the artwork") }
let folder = URL(fileURLWithPath: CommandLine.arguments[2])
try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

// The part of the artwork that the light icon shows, as `make-icon --ios` measures it.
let crop = CGRect(x: 125.1, y: 111.1, width: 770.6, height: 760.8)
let sx = CGFloat(side) / crop.width, sy = CGFloat(side) / crop.height
func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (x - crop.minX) * sx, y: (y - crop.minY) * sy) }

// MARK: The outline

/// The artwork as the light icon shows it.
let cropped: CGContext = {
    let context = canvas()
    // Images are drawn upside down in a turned canvas, so it is turned back for this.
    context.translateBy(x: 0, y: CGFloat(side)); context.scaleBy(x: 1, y: -1)
    context.draw(master, in: CGRect(x: -crop.minX * sx, y: CGFloat(side) - (CGFloat(master.height) - crop.minY) * sy, width: CGFloat(master.width) * sx, height: CGFloat(master.height) * sy))
    return context
}()
let pixels = cropped.data!.assumingMemoryBound(to: UInt8.self)
func light(_ i: Int) -> Double { (0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])) / 255 }
func light(at point: CGPoint) -> Double {
    let x = Int(point.x.rounded()), y = Int(point.y.rounded())
    return x < 0 || y < 0 || x >= side || y >= side ? 1 : light((y * side + x) * 4)
}

typealias Curve = (from: CGPoint, a: CGPoint, b: CGPoint, to: CGPoint)
func line(_ from: CGPoint, _ to: CGPoint) -> Curve { (from, CGPoint(x: from.x + (to.x - from.x) / 3, y: from.y + (to.y - from.y) / 3), CGPoint(x: from.x + (to.x - from.x) * 2 / 3, y: from.y + (to.y - from.y) * 2 / 3), to) }

/// Once around the ribbon, as it is in Ribbon.swift, from corner to corner.
let sides: [[Curve]] = [
    [line(at(652, 195), at(478, 262)), (at(478, 262), at(436, 279), at(411, 293), at(393, 311)), (at(393, 311), at(300, 397), at(330, 520), at(485, 590))],
    [(at(485, 590), at(380, 635), at(326, 660), at(326, 735)), line(at(326, 735), at(326, 823))],
    [line(at(326, 823), at(545, 738)), (at(545, 738), at(558, 733), at(570, 728), at(580, 722)), (at(580, 722), at(672, 675), at(668, 548), at(560, 487)), line(at(560, 487), at(458, 430))],
    [(at(458, 430), at(490, 410), at(525, 398), at(560, 386)), (at(560, 386), at(625, 362), at(652, 335), at(652, 280)), line(at(652, 280), at(652, 195))],
]

/// Drawn by hand, the outline is a few pixels off here and there, which at night is a white
/// sliver of page. Each of its points is moved to where the artwork really changes.
func snapped(_ side: [Curve]) -> [CGPoint] {
    var points: [CGPoint] = []
    for curve in side {
        for step in 0..<160 {
            let t = CGFloat(step) / 160, u = 1 - t
            func mix(_ k: KeyPath<CGPoint, CGFloat>) -> CGFloat { u * u * u * curve.from[keyPath: k] + 3 * u * u * t * curve.a[keyPath: k] + 3 * u * t * t * curve.b[keyPath: k] + t * t * t * curve.to[keyPath: k] }
            points.append(CGPoint(x: mix(\.x), y: mix(\.y)))
        }
    }
    points.append(side.last!.to)
    func normal(_ i: Int) -> CGVector {
        let a = points[max(0, i - 3)], b = points[min(points.count - 1, i + 3)], long = max(0.001, hypot(b.x - a.x, b.y - a.y))
        return CGVector(dx: (b.y - a.y) / long, dy: -(b.x - a.x) / long)
    }
    // To the right of the way round is the page, and to the left is the ribbon.
    let moves: [Double?] = points.indices.map { i in
        let n = normal(i)
        func tone(_ d: Double) -> Double { light(at: CGPoint(x: points[i].x + n.dx * d, y: points[i].y + n.dy * d)) }
        var best = (move: 0.0, change: 0.0)
        for d in stride(from: -11.0, through: 11.0, by: 0.5) {
            let change = abs(tone(d + 1.5) - tone(d - 1.5)) * (1 - abs(d) / 30)
            if change > best.change { best = (d, change) }
        }
        return best.change > 0.10 ? best.move : nil
    }
    let smooth: [Double] = moves.indices.map { i in
        let near = moves[max(0, i - 14)...min(moves.count - 1, i + 14)].compactMap(\.self).sorted()
        return near.count < 6 ? 0 : near[near.count / 2]
    }
    return points.indices.map { i in
        let near = smooth[max(0, i - 10)...min(smooth.count - 1, i + 10)], move = near.reduce(0, +) / Double(near.count), n = normal(i)
        return CGPoint(x: points[i].x + n.dx * move, y: points[i].y + n.dy * move)
    }
}

let ribbon: CGPath = {
    // Close to a corner the edge of the other side is in the way, so both sides are followed
    // from a little before it to where they would meet.
    let path = CGMutablePath(), skip = 14, rounds = sides.map { Array(snapped($0).dropFirst(skip).dropLast(skip)) }
    func corner(_ before: [CGPoint], _ after: [CGPoint]) -> CGPoint {
        let p = before[before.count - 1], q = before[before.count - 16], r = after[0], t = after[15]
        let d = CGVector(dx: p.x - q.x, dy: p.y - q.y), e = CGVector(dx: r.x - t.x, dy: r.y - t.y), cross = d.dx * e.dy - d.dy * e.dx
        guard abs(cross) > 0.001 else { return p }
        let k = ((r.x - p.x) * e.dy - (r.y - p.y) * e.dx) / cross
        return CGPoint(x: p.x + d.dx * k, y: p.y + d.dy * k)
    }
    path.move(to: corner(rounds[rounds.count - 1], rounds[0]))
    for (index, round) in rounds.enumerated() {
        for point in round { path.addLine(to: point) }
        path.addLine(to: corner(round, rounds[(index + 1) % rounds.count]))
    }
    path.closeSubpath()
    return path
}()

// MARK: The ribbon

/// The same, made lighter.
let silver: CGImage = {
    for i in stride(from: 0, to: side * side * 4, by: 4) {
        // Only ever rises. The dark folds stay the darker ones, and are still seen on black.
        let now = 0.25 + 0.74 * pow(light(i), 0.64)
        pixels[i] = UInt8(min(255, now * 248)); pixels[i + 1] = UInt8(min(255, now * 250)); pixels[i + 2] = UInt8(min(255, now * 255))
    }
    return cropped.makeImage()!
}()

func drawRibbon(_ context: CGContext) {
    context.saveGState()
    context.addPath(ribbon); context.clip()
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.saveGState()
    context.translateBy(x: 0, y: CGFloat(side)); context.scaleBy(x: 1, y: -1)
    context.draw(silver, in: CGRect(x: 0, y: 0, width: side, height: side))
    context.restoreGState()
    // A hair of the edge is taken away, and with it the last of the page.
    context.setBlendMode(.destinationOut); context.setLineWidth(3); context.addPath(ribbon); context.strokePath()
    context.endTransparencyLayer()
    context.restoreGState()
}

// MARK: The voice beside it

func drawWave(_ context: CGContext) {
    for (x, height) in [(584.0, 33.0), (628.0, 81.0), (673.0, 166.0), (717.5, 94.0), (762.0, 42.0)] as [(CGFloat, CGFloat)] {
        let top = at(x - 10.5, 461.5 - height / 2), box = CGRect(x: top.x, y: top.y, width: 21 * sx, height: height * sy)
        context.saveGState()
        context.addPath(CGPath(roundedRect: box, cornerWidth: box.width / 2, cornerHeight: box.width / 2, transform: nil)); context.clip()
        let shade = CGGradient(colorsSpace: space, colors: [grey(0.80, blue: 0.015), grey(0.58, blue: 0.02)] as CFArray, locations: [0, 1])!
        context.drawLinearGradient(shade, start: box.origin, end: CGPoint(x: box.minX, y: box.maxY), options: [])
        context.restoreGState()
    }
}

// MARK: The three pictures

let ribbonOnly = canvas(); drawRibbon(ribbonOnly); write(ribbonOnly.makeImage()!, folder.appendingPathComponent("ribbon.png"))
let waveOnly = canvas(); drawWave(waveOnly); write(waveOnly.makeImage()!, folder.appendingPathComponent("wave.png"))

let whole = canvas()
let night = CGGradient(colorsSpace: space, colors: [CGColor(colorSpace: space, components: [44 / 255, 44 / 255, 54 / 255, 1])!, CGColor(colorSpace: space, components: [22 / 255, 22 / 255, 29 / 255, 1])!, CGColor(colorSpace: space, components: [14 / 255, 14 / 255, 19 / 255, 1])!] as CFArray, locations: [0, 0.55, 1])!
whole.drawLinearGradient(night, start: .zero, end: CGPoint(x: CGFloat(side) * 0.35, y: CGFloat(side)), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
whole.saveGState()
whole.setShadow(offset: CGSize(width: 0, height: -18), blur: 44, color: grey(0, 0.55))
whole.beginTransparencyLayer(auxiliaryInfo: nil); drawRibbon(whole); drawWave(whole); whole.endTransparencyLayer()
whole.restoreGState()
// An icon may not have an alpha channel, even one that is full.
let flat = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
flat.draw(whole.makeImage()!, in: CGRect(x: 0, y: 0, width: side, height: side))
write(flat.makeImage()!, folder.appendingPathComponent("dark.png"))
print("    made ribbon.png, wave.png and dark.png")
