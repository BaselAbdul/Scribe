// OCROnly.swift — Vision text recognition, on its own, on a static image.
//
// Exists because the full probe reported
//   e5rtError("e5rt_execution_stream_operation_create_precompiled_compute_
//              operation_with_options call failed", 13)
// which is the Espresso/ANE runtime refusing to build a compute operation. That
// could be Vision, the revision, the language list, the pixel format, the ANE
// itself, or the fact that the calling process is a command-line tool. This
// narrows it down by trying each axis separately.

import AppKit
import CoreImage
import Foundation
import Vision

setvbuf(stdout, nil, _IONBF, 0)

func renderText(_ lines: [String], scale: CGFloat = 2) -> CGImage? {
    let width = 900, height = 400
    let pixelWidth = Int(CGFloat(width) * scale), pixelHeight = Int(CGFloat(height) * scale)
    guard let context = CGContext(data: nil,
                                 width: pixelWidth,
                                 height: pixelHeight,
                                 bitsPerComponent: 8,
                                 bytesPerRow: 0,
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
             "Deadline: 14 November 2026"]

guard let image = renderText(slide) else { fatalError("could not render") }
print("rendered \(image.width)x\(image.height)")

// Keep a copy on disk, so the input can be looked at if recognition disagrees.
if let destination = CGImageDestinationCreateWithURL(
    URL(fileURLWithPath: "/tmp/scribe-ocr-input.png") as CFURL,
    "public.png" as CFString, 1, nil) {
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    print("wrote /tmp/scribe-ocr-input.png")
}

func attempt(_ name: String, configure: (VNRecognizeTextRequest) -> Void) {
    let request = VNRecognizeTextRequest()
    configure(request)
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    let began = Date()
    do {
        try handler.perform([request])
        let elapsed = Date().timeIntervalSince(began)
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        print(String(format: "%-46@ OK  %.3f s  %d lines: %@",
                     name as NSString, elapsed, lines.count,
                     lines.joined(separator: " | ") as NSString))
    } catch {
        print("\(name.padding(toLength: 46, withPad: " ", startingAt: 0)) FAILED  \(error)")
    }
}

print("\n-- axis: recognition level --")
attempt("accurate, rev 3, [en-US, hi-IN], correction") {
    $0.revision = 3
    $0.recognitionLevel = .accurate
    $0.recognitionLanguages = ["en-US", "hi-IN"]
    $0.usesLanguageCorrection = true
}
attempt("fast, rev 3, [en-US]") {
    $0.revision = 3
    $0.recognitionLevel = .fast
    $0.recognitionLanguages = ["en-US"]
}

print("\n-- axis: revision --")
for revision in VNRecognizeTextRequest.supportedRevisions.sorted() {
    attempt("accurate, rev \(revision), default languages") {
        $0.revision = revision
        $0.recognitionLevel = .accurate
    }
}

print("\n-- axis: language list --")
attempt("accurate, rev 3, no languages set") {
    $0.revision = 3
    $0.recognitionLevel = .accurate
}
attempt("accurate, rev 3, [en-US] only") {
    $0.revision = 3
    $0.recognitionLevel = .accurate
    $0.recognitionLanguages = ["en-US"]
}
attempt("accurate, rev 3, [en-US], no correction") {
    $0.revision = 3
    $0.recognitionLevel = .accurate
    $0.recognitionLanguages = ["en-US"]
    $0.usesLanguageCorrection = false
}
attempt("accurate, rev 3, [hi-IN] only") {
    $0.revision = 3
    $0.recognitionLevel = .accurate
    $0.recognitionLanguages = ["hi-IN"]
}

print("\n-- axis: a second pass, same configuration --")
attempt("accurate, rev 3, [en-US, hi-IN] again") {
    $0.revision = 3
    $0.recognitionLevel = .accurate
    $0.recognitionLanguages = ["en-US", "hi-IN"]
    $0.usesLanguageCorrection = true
}

print("\n-- axis: VNDetectTextRectanglesRequest (detection, no recognition) --")
do {
    let request = VNDetectTextRectanglesRequest()
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    print("detected \(request.results?.count ?? 0) text regions")
} catch {
    print("detection failed: \(error)")
}
