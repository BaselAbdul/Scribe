// dmg-background.swift — draws the disk-image window background.
//
// Not run by make-dmg.sh unless the artwork is missing or this file is newer
// than it; background.png / background@2x.png / background.tiff are committed,
// exactly like Resources/Scribe.icns is committed rather than built every time.
//
// Four things here are deliberate:
//
//   1. The palette is sampled from Resources/AppIcon.master.jpg rather than
//      invented: #f4f2ef is the mean of the icon tile's off-white field and
//      #313337 the mean of its graphite ribbon. Nothing else is borrowed from
//      the artwork — the icon draws itself on top of this, and a second copy of
//      the S mark in the background would just compete with it.
//
//   2. Two sizes are written, and make-dmg.sh folds them into one TIFF with two
//      directories. A DMG background is a single file reference in the Finder
//      view options, so 1x and 2x cannot be separate files the way @2x image
//      assets normally are; the multi-representation TIFF is the only way to
//      hand Finder both and let it pick. A lone 1x PNG is visibly soft on a
//      Retina panel, and a lone 2x PNG is drawn at 2x size and crops.
//
//   3. Everything is positioned from the same LAYOUT constants that
//      make-dmg.sh reads back out of `--layout`, so the arrow cannot drift away
//      from the icons it points between. Two copies of these numbers, one here
//      and one in the shell script, is exactly how that drift happens.
//
//   4. The ink all sits inside a wide top and bottom margin. Finder gives the
//      window a title bar, and gives it a path bar too if the person opening it
//      has that switched on, and both eat into the area the background is drawn
//      in. When the drawing area ends up shorter than the image, Finder keeps
//      the bottom and clips the top — icons and background together, so the
//      layout stays square with itself and only empty margin is lost. Measured
//      on macOS 27: title bar 32pt, path bar 28pt.
//
// Build: swiftc -O -target arm64-apple-macos14.4 dmg-background.swift -o dmg-background
// Usage: dmg-background --layout
//        dmg-background <out-1x.png> <out-2x.png>

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// MARK: - layout

// The area Finder draws the background into, in points, and so also the 1x size
// of the artwork: it is drawn edge to edge, and any mismatch shifts or crops it.
let W = 680.0
let H = 480.0

// Chrome above and below that area. The window has to be asked for H + TITLEBAR
// so the drawing area itself comes out at H; PATHBAR is not added, because it is
// off by default and a window sized for it shows a bare strip when it is off.
// It is declared anyway so the margins below can be justified against it.
let TITLEBAR = 32.0
let PATHBAR = 28.0

let ICON_SIZE = 120.0        // Finder icon-view icon size
let TEXT_SIZE = 12.0         // Finder icon-view label size
let APP_X = 180.0            // `position` of Scribe.app
let ROW_Y = 196.0            // ... and of the /Applications symlink beside it
let APPS_X = 500.0
let README_X = 340.0         // `position` of the instructions file
let README_Y = 344.0

// Measured, not assumed: a Finder icon `position` is the centre of the icon
// glyph, in the same coordinate space as this image, with the filename drawn
// below it and outside it. So art meant to line up with an icon is drawn at the
// icon's own y, with no correction for the label.
let TOP_MARGIN = 46.0        // sacrificial: >= PATHBAR, so a path bar costs nothing
let BOTTOM_MARGIN = 22.0

/// Emitted for make-dmg.sh to eval, so the shell and the artwork cannot disagree.
func printLayout() {
    print("DMG_WIN_W=\(Int(W))")
    print("DMG_WIN_H=\(Int(H))")
    print("DMG_TITLEBAR=\(Int(TITLEBAR))")
    print("DMG_ICON_SIZE=\(Int(ICON_SIZE))")
    print("DMG_TEXT_SIZE=\(Int(TEXT_SIZE))")
    print("DMG_APP_X=\(Int(APP_X))")
    print("DMG_APP_Y=\(Int(ROW_Y))")
    print("DMG_APPS_X=\(Int(APPS_X))")
    print("DMG_APPS_Y=\(Int(ROW_Y))")
    print("DMG_README_X=\(Int(README_X))")
    print("DMG_README_Y=\(Int(README_Y))")
}

// MARK: - palette (sampled from Resources/AppIcon.master.jpg)

func srgb(_ hex: UInt32, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255, alpha: a)
}

let FIELD_TOP = srgb(0xfaf8f5)     // the tile's lit upper field
let FIELD_BOT = srgb(0xf0eeea)     // its shaded lower field
let GRAPHITE = srgb(0x2b2d31)      // the ribbon at its darkest
let INK_SOFT = srgb(0x6e6d71)      // the ribbon where it turns to the light
let INK_FAINT = srgb(0x8a888b)     // between the ribbon and the waveform bars
let WAVE = srgb(0x9c9895)          // the waveform bars

// MARK: - drawing

func text(_ s: String, size: Double, weight: NSFont.Weight, color: CGColor,
          topY: Double, tracking: Double = 0) {
    let para = NSMutableParagraphStyle()
    para.alignment = .center
    let attr = NSAttributedString(string: s, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: NSColor(cgColor: color)!,
        .kern: tracking,
        .paragraphStyle: para,
    ])
    // Full window width with a centred paragraph, so the string is centred on
    // the window rather than on any one icon.
    attr.draw(in: CGRect(x: 0, y: topY, width: W, height: size * 2))
}

/// The cue between the two icons: a hairline shaft that fades in from the app
/// side into a solid head, so it reads as direction rather than as a rule.
func drawArrow(_ ctx: CGContext) {
    let y = ROW_Y
    let x0 = APP_X + ICON_SIZE / 2 + 30      // clear of the app icon
    let x1 = APPS_X - ICON_SIZE / 2 - 30     // clear of the Applications icon
    let headLen = 14.0, headHalf = 7.5, shaft = 2.0

    let path = CGMutablePath()
    path.addPath(CGPath(roundedRect: CGRect(x: x0, y: y - shaft / 2,
                                            width: x1 - headLen - x0 + shaft / 2, height: shaft),
                        cornerWidth: shaft / 2, cornerHeight: shaft / 2, transform: nil))
    path.move(to: CGPoint(x: x1, y: y))
    path.addLine(to: CGPoint(x: x1 - headLen, y: y - headHalf))
    path.addLine(to: CGPoint(x: x1 - headLen, y: y + headHalf))
    path.closeSubpath()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [srgb(0x2b2d31, 0.16), srgb(0x2b2d31, 0.60)] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: x0, y: y), end: CGPoint(x: x1, y: y),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

/// The icon's waveform bars, restated once at low contrast. This sits in the
/// gap between the two filename labels, which is the only part of the window
/// that is dead space in every state.
func drawWaveform(_ ctx: CGContext) {
    let heights = [10.0, 19.0, 30.0, 36.0, 30.0, 19.0, 10.0]
    let bar = 3.0, pitch = 9.0
    let total = bar + Double(heights.count - 1) * pitch
    // Below the icon row but above its filenames, in the one band of the window
    // that no icon and no label ever occupies.
    let cy = ROW_Y + 52
    ctx.saveGState()
    ctx.setFillColor(WAVE.copy(alpha: 0.34)!)
    for (i, h) in heights.enumerated() {
        let x = README_X - total / 2 + Double(i) * pitch
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: cy - h / 2, width: bar, height: h),
                           cornerWidth: bar / 2, cornerHeight: bar / 2, transform: nil))
    }
    ctx.fillPath()
    ctx.restoreGState()
}

func render(scale: Double, to path: String) {
    let pxW = Int(W * scale), pxH = Int(H * scale)
    guard let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        FileHandle.standardError.write("error: cannot create \(pxW)x\(pxH) context\n".data(using: .utf8)!)
        exit(1)
    }
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: scale, y: scale)
    // Flip to a top-left origin so these coordinates and Finder's agree; AppKit
    // is told about the flip so text is not drawn upside down.
    ctx.translateBy(x: 0, y: H)
    ctx.scaleBy(x: 1, y: -1)

    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [FIELD_TOP, FIELD_BOT] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: H), options: [])

    drawArrow(ctx)
    drawWaveform(ctx)

    let prev = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    text("Scribe", size: 30, weight: .semibold, color: GRAPHITE, topY: TOP_MARGIN, tracking: 0.4)
    text("Drag Scribe into the Applications folder",
         size: 13, weight: .regular, color: INK_SOFT, topY: TOP_MARGIN + 44)
    text("First launch needs one extra step. INSTALL.txt explains it.",
         size: 11.5, weight: .regular, color: INK_FAINT, topY: H - BOTTOM_MARGIN - 18)
    NSGraphicsContext.current = prev

    guard let img = ctx.makeImage(),
          let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                    UTType.png.identifier as CFString, 1, nil) else {
        FileHandle.standardError.write("error: cannot write \(path)\n".data(using: .utf8)!)
        exit(1)
    }
    CGImageDestinationAddImage(dst, img, nil)
    guard CGImageDestinationFinalize(dst) else {
        FileHandle.standardError.write("error: cannot finalize \(path)\n".data(using: .utf8)!)
        exit(1)
    }
    print("    \(pxW)x\(pxH)  \(path)")
}

// MARK: - main

let args = CommandLine.arguments
if args.count == 2, args[1] == "--layout" {
    printLayout()
    exit(0)
}
guard args.count == 3 else {
    print("usage: dmg-background --layout")
    print("       dmg-background <out-1x.png> <out-2x.png>")
    exit(2)
}
render(scale: 1, to: args[1])
render(scale: 2, to: args[2])
