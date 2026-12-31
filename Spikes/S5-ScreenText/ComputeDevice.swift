// ComputeDevice.swift — can the accurate recognition level be made to work?
//
// The accurate level fails on this machine at every revision with
//   e5rtError("e5rt_execution_stream_operation_create_precompiled_compute_
//              operation_with_options call failed", 13)
// which is the Apple Neural Engine runtime refusing to build its compute
// operation. The fast level works, because it does not use the ANE.
//
// Vision lets a request's compute device be chosen per processing stage
// (macOS 14+), so if this is an ANE problem rather than a Vision problem, then
// pinning the request to the GPU or the CPU should recover the accurate level
// and with it the 33 languages — including Hindi, which the fast level does not
// have. That is the difference between shipping this feature with Devanagari
// and shipping it English-only, so it is worth establishing rather than
// assuming.
//
// Also tries the newer Swift `RecognizeTextRequest`, which is a different code
// path into the same models.

import AppKit
import Foundation
import Vision

setvbuf(stdout, nil, _IONBF, 0)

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
guard let image = renderText(slide) else { fatalError("render failed") }
print("image \(image.width)x\(image.height)")

// MARK: What compute devices does Vision offer for this request?

let probe = VNRecognizeTextRequest()
probe.recognitionLevel = .accurate
print("\n-- supported compute stage devices for accurate text recognition --")
do {
    for (stage, devices) in try probe.supportedComputeStageDevices {
        print("  stage \(stage.rawValue):")
        for device in devices { print("    \(device)") }
    }
} catch {
    print("  supportedComputeStageDevices threw: \(error)")
}

// MARK: Pin each stage to one device class and try

func attempt(_ name: String,
             level: VNRequestTextRecognitionLevel,
             languages: [String],
             pick: ((VNRecognizeTextRequest) -> Void)? = nil) {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = level
    if !languages.isEmpty { request.recognitionLanguages = languages }
    request.usesLanguageCorrection = true
    pick?(request)
    let began = Date()
    do {
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let elapsed = Date().timeIntervalSince(began)
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        print(String(format: "  %-40@ OK   %.3f s  %d lines",
                     name as NSString, elapsed, lines.count))
        for line in lines { print("      | \(line)") }
    } catch {
        print("  \(name.padding(toLength: 40, withPad: " ", startingAt: 0)) FAIL \(error)")
    }
}

print("\n-- axis: compute device, accurate level --")
attempt("accurate, default device", level: .accurate, languages: ["en-US", "hi-IN"])

for (label, matches) in [("CPU", { (device: MLComputeDevice) -> Bool in
                             if case .cpu = device { return true } else { return false } }),
                         ("GPU", { device in
                             if case .gpu = device { return true } else { return false } }),
                         ("ANE", { device in
                             if case .neuralEngine = device { return true } else { return false } })] {
    attempt("accurate, pinned to \(label)", level: .accurate, languages: ["en-US", "hi-IN"]) { request in
        guard let stages = try? request.supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            guard let device = devices.first(where: matches) else { continue }
            request.setComputeDevice(device, for: stage)
        }
    }
}

print("\n-- axis: fast level for comparison --")
attempt("fast, en-US", level: .fast, languages: ["en-US"])

// MARK: The newer Swift API

print("\n-- axis: Vision's newer RecognizeTextRequest --")
if #available(macOS 15.0, *) {
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        for level in [RecognizeTextRequest.RecognitionLevel.accurate, .fast] {
            var request = RecognizeTextRequest()
            request.recognitionLevel = level
            request.recognitionLanguages = [Locale.Language(identifier: "en-US"),
                                            Locale.Language(identifier: "hi-IN")]
            request.usesLanguageCorrection = true
            let began = Date()
            do {
                let observations = try await request.perform(on: image)
                let elapsed = Date().timeIntervalSince(began)
                let lines = observations.map { $0.topCandidates(1).first?.string ?? "" }
                print(String(format: "  %-40@ OK   %.3f s  %d lines",
                             "\(level) via RecognizeTextRequest" as NSString,
                             elapsed, lines.count))
                for line in lines { print("      | \(line)") }
            } catch {
                print("  \(level) via RecognizeTextRequest FAIL \(error)")
            }
        }
        semaphore.signal()
    }
    semaphore.wait()
} else {
    print("  needs macOS 15")
}
