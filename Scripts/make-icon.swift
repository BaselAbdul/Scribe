// make-icon.swift — app icon packaging helper.
//
// Turns the master artwork (a rounded tile drawn on a white page) into the
// 1024x1024 RGBA master that the iconset is cut from. Three things happen here,
// and only these three — the artwork itself is never retouched:
//
//   1. The tile's bounds are measured. The tile is separated from the page by a
//      thin dark rim, so each scan walks inward and takes the 50% crossing of
//      the first luminance valley. That is far more reliable than thresholding,
//      because the soft drop shadow around the tile makes "lighter than the
//      background" true well outside the tile.
//   2. The page is replaced with transparency. Scaled naively, the white page
//      becomes an opaque white square in the Dock with a small icon floating in
//      it, which is the whole reason this step exists. The corner shape is
//      fitted to the artwork rather than assumed: it is a superellipse arc, not
//      a circular one, and using a circle leaves a visible sliver of page.
//   3. The result is re-padded onto the macOS icon grid. Measured from the
//      system icons in /System/Applications, the body occupies 206/256 of the
//      canvas; without this the icon renders noticeably larger than its Dock
//      neighbours.
//
// With --ios, steps 2 and 3 are replaced rather than skipped, because iOS wants
// the opposite of what macOS wants: a full-bleed opaque square with no alpha
// and no corners of its own. iOS masks the icon itself, so shipping a
// pre-masked or pre-padded image gets it masked twice — a smaller icon inset
// inside a white square. Step 1 is shared, and is the whole reason this lives
// here rather than in a second script.
//
// Build: swiftc -O -target arm64-apple-macos14.4 make-icon.swift -o make-icon
// Usage: make-icon <master.jpg> <out-1024.png> [--ios]

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// MARK: - image access

struct Bitmap {
    let w: Int, h: Int, px: [UInt8]
    init(_ path: String) {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            FileHandle.standardError.write("error: cannot read \(path)\n".data(using: .utf8)!)
            exit(1)
        }
        w = img.width; h = img.height
        var b = [UInt8](repeating: 0, count: w * h * 4)
        let (ww, hh) = (w, h)
        b.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: ww, height: hh, bitsPerComponent: 8,
                                bytesPerRow: ww * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: ww, height: hh))
        }
        px = b
    }
    // A bitmap context stores row 0 at the TOP of the image, so this is already
    // top-left indexed. Getting that backwards mirrors every measurement.
    @inline(__always) func lum(_ x: Int, _ y: Int) -> Double {
        guard x >= 0, x < w, y >= 0, y < h else { return .nan }
        let o = (y * w + x) * 4
        return 0.2126 * Double(px[o]) + 0.7152 * Double(px[o + 1]) + 0.0722 * Double(px[o + 2])
    }
}

func median(_ v: [Double]) -> Double { let s = v.sorted(); return s.isEmpty ? .nan : s[s.count / 2] }

// MARK: - tile measurement

/// Walks inward from `t0` and returns the 50% crossing into the first
/// sufficiently deep luminance valley, or nil if the ray never met the rim.
func boundary(from t0: Int, through t1: Int, _ L: (Int) -> Double) -> Double? {
    let step = t0 < t1 ? 1 : -1
    var t = t0 + step * 8
    while t != t1 {
        let v = L(t)
        if !v.isNaN {
            let outer = L(t - step * 3), inner = L(t + step * 3)
            if !outer.isNaN, !inner.isNaN, (outer - v) + (inner - v) > 40, v < outer, v < inner {
                let half = (median((4...9).map { L(t - step * $0) }) + v) / 2
                var p = t - step * 4
                while p != t {
                    let a = L(p), b = L(p + step)
                    if a > half, b <= half { return Double(p) + Double(step) * ((a - half) / (a - b)) }
                    p += step
                }
                return Double(t)
            }
        }
        t += step
    }
    return nil
}

struct Tile {
    var L = 0.0, R = 0.0, T = 0.0, B = 0.0
    var r = 0.0                    // corner arc size, px
    var n = 0.0                    // corner superellipse exponent (2 == circular)
    var rms = 0.0
    var cx: Double { (L + R) / 2 }
    var cy: Double { (T + B) / 2 }
    var a: Double { (R - L) / 2 }
    var b: Double { (B - T) / 2 }
}

/// Corner arc as a superellipse quarter in an r-by-r box whose outer corner sits
/// at the bounding-box corner: ((r-inset)/r)^n + ((r-d)/r)^n = 1.
@inline(__always) func cornerInset(_ d: Double, _ r: Double, _ n: Double) -> Double {
    guard d < r else { return 0 }
    return r - r * pow(max(0, 1 - pow((r - d) / r, n)), 1 / n)
}

func measureTile(_ bm: Bitmap) -> Tile {
    var t = Tile()
    var leftE = [Int: Double](), rightE = [Int: Double](), topE = [Int: Double](), botE = [Int: Double]()
    let midX = bm.w / 2, midY = bm.h / 2
    for y in 0..<bm.h {
        if let v = boundary(from: bm.w / 17, through: midX, { bm.lum($0, y) }) { leftE[y] = v }
        if let v = boundary(from: bm.w - 1 - bm.w / 17, through: midX, { bm.lum($0, y) }) { rightE[y] = v }
    }
    for x in 0..<bm.w {
        if let v = boundary(from: bm.h / 20, through: midY, { bm.lum(x, $0) }) { topE[x] = v }
        if let v = boundary(from: bm.h - 1 - bm.h / 12, through: midY, { bm.lum(x, $0) }) { botE[x] = v }
    }
    // Straight runs, sampled well away from the corners.
    let rb = (bm.h * 3 / 10)...(bm.h * 7 / 10), cb = (bm.w * 3 / 10)...(bm.w * 7 / 10)
    t.L = median(rb.compactMap { leftE[$0] })
    t.R = median(rb.compactMap { rightE[$0] })
    t.T = median(cb.compactMap { topE[$0] })
    t.B = median(cb.compactMap { botE[$0] })
    guard t.L.isFinite, t.R.isFinite, t.T.isFinite, t.B.isFinite, t.R - t.L > 100, t.B - t.T > 100 else {
        FileHandle.standardError.write("error: could not locate the tile in the artwork\n".data(using: .utf8)!)
        exit(1)
    }

    // Fold all four corners together, keeping only rays that meet the boundary
    // nearer perpendicular than tangent — a near-tangent ray smears the rim over
    // many samples and biases the crossing outward by several pixels.
    var byD = [Int: [Double]]()
    func add(_ y: Double, _ inset: Double) {
        let d = y < t.cy ? y - t.T : t.B - y
        if d >= 0, inset > 1, inset < t.r0Limit { byD[Int(d.rounded()), default: []].append(inset) }
    }
    for (yi, x) in leftE {
        let y = Double(yi)
        if abs(x - t.cx) / t.a > abs(y - t.cy) / t.b { add(y, x - t.L) }
    }
    for (yi, x) in rightE {
        let y = Double(yi)
        if abs(x - t.cx) / t.a > abs(y - t.cy) / t.b { add(y, t.R - x) }
    }
    // Median per distance-from-edge, which discards the occasional ray that
    // latched onto the artwork instead of the rim.
    let profile = byD.compactMap { (d, v) -> (Double, Double)? in
        v.count >= 2 ? (Double(d), median(v)) : nil
    }.sorted { $0.0 < $1.0 }

    var best = (r: 0.0, n: 0.0, err: Double.infinity)
    var r = (t.R - t.L) * 0.10
    while r <= (t.R - t.L) * 0.40 {
        var n = 1.6
        while n <= 4.0 {
            var se = 0.0
            for (d, m) in profile { se += pow(m - cornerInset(d, r, n), 2) }
            if se < best.err { best = (r, n, se) }
            n += 0.02
        }
        r += 0.2
    }
    t.r = best.r; t.n = best.n
    t.rms = profile.isEmpty ? .nan : sqrt(best.err / Double(profile.count))
    return t
}
extension Tile { var r0Limit: Double { (R - L) * 0.40 } }

// MARK: - main

let args = CommandLine.arguments
let wantsIOS = args.contains("--ios")
let positional = args.dropFirst().filter { !$0.hasPrefix("--") }
guard positional.count == 2 else {
    print("usage: make-icon <master.jpg> <out-1024.png> [--ios]")
    exit(2)
}
let masterPath = positional[positional.startIndex]
let outPath = positional[positional.index(after: positional.startIndex)]
let bm = Bitmap(masterPath)
let tile = measureTile(bm)
print(String(format: "    tile bounds  L=%.2f R=%.2f T=%.2f B=%.2f  (%.2f x %.2f px)",
             tile.L, tile.R, tile.T, tile.B, tile.R - tile.L, tile.B - tile.T))
print(String(format: "    corner arc   r=%.1f px (%.2f%% of width)  superellipse n=%.2f  fit rms=%.2f px",
             tile.r, tile.r / (tile.R - tile.L) * 100, tile.n, tile.rms))

// MARK: - iOS: full bleed, opaque, unmasked
//
// Everything below the macOS path exists to produce transparent corners on a
// 206/256 grid. iOS wants neither. Its icons are edge-to-edge and the system
// applies its own mask, so the file must be a plain opaque square: alpha in an
// iOS app icon is rejected outright at submission, and padding it to the macOS
// grid would render visibly smaller than every neighbour on the home screen.
//
// Whether the tile's own rounding needs hiding is a measurement, not a guess.
// iOS's mask is a superellipse of radius 0.2237 of the width; if the artwork's
// own corner arc is tighter than that, the mask removes strictly more than the
// artwork rounds off and the page never shows. The numbers are printed so the
// claim can be checked rather than believed, and an overscan is applied only if
// the comparison comes out the other way.
if wantsIOS {
    let out = 1024
    let tileWidth = tile.R - tile.L, tileHeight = tile.B - tile.T
    let tileCornerFraction = tile.r / tileWidth
    let systemMaskFraction = 0.2237

    // Fraction of the tile trimmed from each edge before scaling to the canvas.
    // Zero in the expected case.
    var overscan = 0.0
    if tileCornerFraction > systemMaskFraction {
        // Trim until what is left rounds no harder than the system mask does.
        overscan = (tileCornerFraction - systemMaskFraction) / 2
    }
    print(String(format: "    ios corners  artwork %.4f vs system mask %.4f of width -> overscan %.4f",
                 tileCornerFraction, systemMaskFraction, overscan))

    let cropL = tile.L + tileWidth * overscan
    let cropT = tile.T + tileHeight * overscan
    let cropW = tileWidth * (1 - 2 * overscan)
    let cropH = tileHeight * (1 - 2 * overscan)

    var pixels = [UInt8](repeating: 0, count: out * out * 4)
    pixels.withUnsafeMutableBytes { raw in
        // noneSkipLast, not premultipliedLast: the result must carry no alpha
        // channel at all.
        let ctx = CGContext(data: raw.baseAddress, width: out, height: out,
                            bitsPerComponent: 8, bytesPerRow: out * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: masterPath) as CFURL, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let sx = Double(out) / cropW, sy = Double(out) / cropH
        let fullW = Double(bm.w) * sx, fullH = Double(bm.h) * sy
        // Bitmap rows run top-down but CGContext draws bottom-up, so the top
        // offset has to be flipped into the context's coordinate space.
        let dx = -cropL * sx
        let dyTop = -cropT * sy
        ctx.draw(img, in: CGRect(x: dx, y: Double(out) - (dyTop + fullH),
                                 width: fullW, height: fullH))
    }
    let ctx = CGContext(data: &pixels, width: out, height: out, bitsPerComponent: 8,
                        bytesPerRow: out * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    guard let cg = ctx.makeImage(),
          let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL,
                                                    UTType.png.identifier as CFString, 1, nil) else {
        FileHandle.standardError.write("error: cannot write \(outPath)\n".data(using: .utf8)!)
        exit(1)
    }
    CGImageDestinationAddImage(dst, cg, nil)
    guard CGImageDestinationFinalize(dst) else {
        FileHandle.standardError.write("error: cannot finalize \(outPath)\n".data(using: .utf8)!)
        exit(1)
    }
    print("    ios icon     \(out)x\(out) full bleed, opaque, unmasked")
    exit(0)
}

let CANVAS = 1024.0
let BODY = CANVAS * 206.0 / 256.0        // the macOS grid, measured from system icons
let SS = 4                               // supersampling for the mask and colour
let N = Int(CANVAS) * SS
// Bias the silhouette a hair inside the artwork's own rim. Clipping a sliver of
// a dark rim is invisible; keeping a sliver of white page is not.
let INSET = 1.0

let x0 = (CANVAS - BODY) / 2, y0 = (CANVAS - BODY) / 2
let x1 = x0 + BODY, y1 = y0 + BODY
let rr = tile.r / (tile.R - tile.L) * BODY

/// Signed distance to the padded rounded box, in final pixels, negative inside.
@inline(__always) func sdf(_ x: Double, _ y: Double) -> Double {
    let ax0 = x0 + INSET, ay0 = y0 + INSET, ax1 = x1 - INSET, ay1 = y1 - INSET
    let qx = max(ax0 + rr - x, x - (ax1 - rr), 0)
    let qy = max(ay0 + rr - y, y - (ay1 - rr), 0)
    if qx > 0 && qy > 0 {
        return rr * pow(pow(qx / rr, tile.n) + pow(qy / rr, tile.n), 1 / tile.n) - rr
    }
    return max(max(ax0 - x, x - ax1), max(ay0 - y, y - ay1))
}

// Colour: draw the measured tile region into the body rect at SS resolution.
let sx = (BODY * Double(SS)) / (tile.R - tile.L)
let sy = (BODY * Double(SS)) / (tile.B - tile.T)
var rgbaSS = [UInt8](repeating: 0, count: N * N * 4)
rgbaSS.withUnsafeMutableBytes { raw in
    let ctx = CGContext(data: raw.baseAddress, width: N, height: N, bitsPerComponent: 8,
                        bytesPerRow: N * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: masterPath) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let fullW = Double(bm.w) * sx, fullH = Double(bm.h) * sy
    let dx = x0 * Double(SS) - tile.L * sx
    let dyTop = y0 * Double(SS) - tile.T * sy
    ctx.draw(img, in: CGRect(x: dx, y: Double(N) - (dyTop + fullH), width: fullW, height: fullH))
}

// Box-downsample SS->1 in premultiplied space, applying the mask per subpixel.
// Masking before the downsample is what keeps the page out of the anti-aliased
// edge; masking afterwards leaves a bright fringe on every corner.
let out = Int(CANVAS)
var final = [UInt8](repeating: 0, count: out * out * 4)
let inv = 1.0 / Double(SS * SS)
for oy in 0..<out {
    for ox in 0..<out {
        var cr = 0.0, cg = 0.0, cb = 0.0, ca = 0.0
        for j in 0..<SS {
            let syy = oy * SS + j
            let fy = (Double(syy) + 0.5) / Double(SS)
            for i in 0..<SS {
                let sxx = ox * SS + i
                let fx = (Double(sxx) + 0.5) / Double(SS)
                // One-subpixel ramp; the box filter below does the real
                // anti-aliasing, this only removes subpixel stair-stepping.
                let cov = min(max(0.5 - sdf(fx, fy) * Double(SS), 0), 1)
                if cov <= 0 { continue }
                let o = (syy * N + sxx) * 4
                cr += Double(rgbaSS[o]) * cov
                cg += Double(rgbaSS[o + 1]) * cov
                cb += Double(rgbaSS[o + 2]) * cov
                ca += cov
            }
        }
        guard ca > 0 else { continue }
        let o = (oy * out + ox) * 4
        final[o]     = UInt8(min(255, (cr * inv).rounded()))
        final[o + 1] = UInt8(min(255, (cg * inv).rounded()))
        final[o + 2] = UInt8(min(255, (cb * inv).rounded()))
        final[o + 3] = UInt8(min(255, (ca * inv * 255).rounded()))
    }
}

let ctx = CGContext(data: &final, width: out, height: out, bitsPerComponent: 8,
                    bytesPerRow: out * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
guard let cg = ctx.makeImage(),
      let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL,
                                                UTType.png.identifier as CFString, 1, nil) else {
    FileHandle.standardError.write("error: cannot write \(outPath)\n".data(using: .utf8)!)
    exit(1)
}
CGImageDestinationAddImage(dst, cg, nil)
guard CGImageDestinationFinalize(dst) else {
    FileHandle.standardError.write("error: cannot finalize \(outPath)\n".data(using: .utf8)!)
    exit(1)
}
print(String(format: "    body %.0fx%.0f in %.0fx%.0f canvas, corner r=%.1f, mask inset %.1f px",
             BODY, BODY, CANVAS, CANVAS, rr, INSET))
