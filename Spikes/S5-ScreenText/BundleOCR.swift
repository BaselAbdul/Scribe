// BundleOCR.swift — the OCR probe, built to run inside a signed .app bundle.
//
// Same three questions as OCROnly.swift, asked from a process that has a bundle
// identifier, an Info.plist and a code signature. See bundle-ocr-test.sh.

import AppKit
import Foundation
import Vision

let resultURL = URL(fileURLWithPath: "/tmp/scribe-ocr-bundle-result.txt")
var report: [String] = []

func say(_ line: String) { report.append(line) }

func flush() {
    try? report.joined(separator: "\n").appending("\n")
        .write(to: resultURL, atomically: true, encoding: .utf8)
}

func renderText(_ lines: [String], scale: CGFloat = 2) -> CGImage? {
    let width = 900, height = 400
    let pixelWidth = Int(CGFloat(width) * scale), pixelHeight = Int(CGFloat(height) * scale)
    guard let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight,
                                 bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                           | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
    context.scaleBy(x: scale, y: scale)
    let graphics = NSGraphicsContext(cgContext: context, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    NSAttributedString(string: lines.joined(separator: "\n"),
                       attributes: [.font: NSFont.systemFont(ofSize: 30, weight: .medium),
                                    .foregroundColor: NSColor.black])
        .draw(in: NSRect(x: 40, y: 20, width: CGFloat(width) - 80, height: CGFloat(height) - 40))
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()
}

let slide = ["Q3 Platform Review",
             "Owner: Basel",
             "Deadline: 14 November 2026",
             "तिमाही समीक्षा पूरी हुई"]

say("bundle identifier: \(Bundle.main.bundleIdentifier ?? "none")")
say("executable: \(Bundle.main.executableURL?.path ?? "?")")

guard let image = renderText(slide) else {
    say("render failed")
    flush()
    exit(1)
}
say("image: \(image.width)x\(image.height)")

func attempt(_ name: String, configure: (VNRecognizeTextRequest) -> Void) {
    let request = VNRecognizeTextRequest()
    configure(request)
    let began = Date()
    do {
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let elapsed = Date().timeIntervalSince(began)
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        say(String(format: "%-44@ OK    %.3f s  %d lines",
                   name as NSString, elapsed, lines.count))
        for line in lines { say("      | \(line)") }
    } catch {
        say("\(name.padding(toLength: 44, withPad: " ", startingAt: 0)) FAIL  \(error)")
    }
}

attempt("accurate, rev 3, [en-US, hi-IN], correction") {
    $0.revision = 3
    $0.recognitionLevel = .accurate
    $0.recognitionLanguages = ["en-US", "hi-IN"]
    $0.usesLanguageCorrection = true
}
attempt("accurate, rev 3, defaults") {
    $0.revision = 3
    $0.recognitionLevel = .accurate
}
attempt("fast, rev 3, [en-US]") {
    $0.revision = 3
    $0.recognitionLevel = .fast
    $0.recognitionLanguages = ["en-US"]
}

flush()
exit(0)
