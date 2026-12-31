// Probe.swift — what Vision and ScreenCaptureKit will actually do on this Mac.
//
// Five questions, none of which is safely answered from documentation:
//
//   1. Which languages can `VNRecognizeTextRequest` read at each recognition
//      level? The answer decides what the interface may promise, and it is a
//      property of the OS build rather than of the SDK.
//   2. Does an `SCStream` at a low frame interval stop delivering pixels when
//      the captured window is static? The entire cost argument for capturing
//      screen text rests on that.
//   3. How long does one accurate-level OCR pass take on a real window, and
//      how much text comes back?
//   4. Does a 64-bit difference hash separate "the slide changed" from "the
//      cursor blinked"?
//   5. Is the recognised text actually *correct*? Measured against a window
//      this process draws itself, so the expected string is known rather than
//      eyeballed.
//
// Two modes:
//   swift Probe.swift            — draw a slide deck of known text and check it
//   swift Probe.swift 20 Chrome  — capture a live window for 20 s
//
// Compile with Spikes/S5-ScreenText/build.sh.

import AVFoundation
import AppKit
import CoreImage
import Foundation
import ScreenCaptureKit
import Vision

setvbuf(stdout, nil, _IONBF, 0)

// MARK: - 1. Vision languages

func reportLanguages() {
    print("== Vision recognition languages ==")
    for level in [VNRequestTextRecognitionLevel.accurate, .fast] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        let name = level == .accurate ? "accurate" : "fast"
        do {
            let languages = try request.supportedRecognitionLanguages()
            print("  \(name) (revision \(request.revision)): \(languages.count) languages")
            print("    \(languages.joined(separator: ", "))")
            let wanted = ["en-US", "hi-IN", "ur-PK", "ur-IN", "ur", "ar-SA"]
            let verdicts = wanted.map { "\($0)=\(languages.contains($0) ? "yes" : "NO")" }
            print("    " + verdicts.joined(separator: "  "))
        } catch {
            print("  \(name): supportedRecognitionLanguages failed: \(error)")
        }
    }
    print("  supported revisions: \(VNRecognizeTextRequest.supportedRevisions.sorted()), "
          + "current \(VNRecognizeTextRequest.currentRevision)")
}

// MARK: - Perceptual hash

/// 64-bit difference hash over a 9x8 luminance reduction.
///
/// Cheap on purpose: this runs on every delivered frame and OCR does not, so
/// its cost *is* the cost of the unchanged case.
func differenceHash(_ pixelBuffer: CVPixelBuffer, context: CIContext) -> UInt64? {
    let image = CIImage(cvPixelBuffer: pixelBuffer)
    guard image.extent.width > 0, image.extent.height > 0 else { return nil }
    let width = 9, height = 8
    let resized = image
        .clampedToExtent()
        .applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: CGFloat(height) / image.extent.height,
            kCIInputAspectRatioKey: (CGFloat(width) / CGFloat(height))
                / (image.extent.width / image.extent.height),
        ])
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { raw in
        context.render(resized,
                       toBitmap: raw.baseAddress!,
                       rowBytes: width * 4,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
    }
    var luma = [Double](repeating: 0, count: width * height)
    for i in 0..<(width * height) {
        let r = Double(bytes[i * 4]), g = Double(bytes[i * 4 + 1]), b = Double(bytes[i * 4 + 2])
        luma[i] = 0.299 * r + 0.587 * g + 0.114 * b
    }
    var hash: UInt64 = 0
    var bit = 0
    for y in 0..<height {
        for x in 0..<(width - 1) {
            if luma[y * width + x] < luma[y * width + x + 1] { hash |= (1 << UInt64(bit)) }
            bit += 1
        }
    }
    return hash
}

func hamming(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

/// A private copy of a delivered frame.
///
/// ScreenCaptureKit's buffers come out of a pool with `queueDepth` slots and are
/// recycled the moment the handler returns, so anything that outlives the
/// handler — which OCR must, since it runs elsewhere — has to own its pixels.
func copyPixelBuffer(_ source: CVPixelBuffer) -> CVPixelBuffer? {
    let width = CVPixelBufferGetWidth(source)
    let height = CVPixelBufferGetHeight(source)
    var copy: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
    ]
    guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                              CVPixelBufferGetPixelFormatType(source),
                              attributes as CFDictionary, &copy) == kCVReturnSuccess,
          let copy else { return nil }
    CVPixelBufferLockBaseAddress(source, .readOnly)
    CVPixelBufferLockBaseAddress(copy, [])
    defer {
        CVPixelBufferUnlockBaseAddress(copy, [])
        CVPixelBufferUnlockBaseAddress(source, .readOnly)
    }
    guard let from = CVPixelBufferGetBaseAddress(source),
          let to = CVPixelBufferGetBaseAddress(copy) else { return nil }
    let sourceStride = CVPixelBufferGetBytesPerRow(source)
    let copyStride = CVPixelBufferGetBytesPerRow(copy)
    let rowBytes = min(sourceStride, copyStride)
    for row in 0..<height {
        memcpy(to.advanced(by: row * copyStride),
               from.advanced(by: row * sourceStride),
               rowBytes)
    }
    return copy
}

// MARK: - The collector

final class Collector: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let context = CIContext(options: [.useSoftwareRenderer: false])
    var delivered = 0, idle = 0, blank = 0, complete = 0, started = 0
    var hashes: [UInt64] = []
    var hashSeconds: [Double] = []
    var changes = 0
    var lastHash: UInt64?
    var ocrRuns = 0
    var ocrSeconds: [Double] = []
    var texts: [String] = []
    var frameBytes = 0
    var hashThreshold = 6

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen else { return }
        delivered += 1
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return }
        switch status {
        case .idle: idle += 1; return
        case .blank: blank += 1; return
        case .started: started += 1
        case .complete: complete += 1
        case .suspended, .stopped: return
        @unknown default: return
        }
        guard let buffer = sampleBuffer.imageBuffer else { return }
        frameBytes = CVPixelBufferGetDataSize(buffer)
        let hashBegan = Date()
        guard let hash = differenceHash(buffer, context: context) else {
            print("  hash failed")
            return
        }
        hashSeconds.append(Date().timeIntervalSince(hashBegan))
        hashes.append(hash)
        let distance = lastHash.map { hamming($0, hash) } ?? 64
        guard distance >= hashThreshold else { return }
        changes += 1
        lastHash = hash
        // Deliberately *not* on this queue. The sample handler queue is the one
        // ScreenCaptureKit delivers on, and a multi-hundred-millisecond OCR pass
        // taken here blocks every subsequent frame — measured: it blocked them
        // all, and the run reported one frame in 22 seconds.
        guard let copy = copyPixelBuffer(buffer) else { return }
        ocrQueue.async { [weak self] in self?.runOCR(on: copy, distance: distance) }
    }

    let ocrQueue = DispatchQueue(label: "spike.screentext.ocr", qos: .utility)

    /// Set to `.fast` because `.accurate` does not work on this machine — see
    /// FINDINGS.md. Left as a variable rather than hardcoded so the probe can be
    /// pointed back at `.accurate` on an OS build where it works.
    var level: VNRequestTextRecognitionLevel = .fast

    func runOCR(on buffer: CVPixelBuffer, distance: Int) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.recognitionLanguages = level == .accurate ? ["en-US", "hi-IN"] : ["en-US"]
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, options: [:])
        let began = Date()
        print("  OCR starting (hash distance \(distance))…")
        do {
            try handler.perform([request])
        } catch {
            print("  OCR threw: \(error)")
            return
        }
        let elapsed = Date().timeIntervalSince(began)
        ocrRuns += 1
        ocrSeconds.append(elapsed)
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator: "\n")
        texts.append(text)
        print(String(format: "  OCR #%d (hash distance %d) in %.3f s: %d lines, %d chars",
                     ocrRuns, distance, elapsed, lines.count, text.count))
        for line in lines.prefix(6) { print("      | \(line)") }
        if lines.count > 6 { print("      | … \(lines.count - 6) more") }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("  stream stopped with error: \(error)")
    }
}

// MARK: - Cost sampling

func processCPU(pid: Int32) -> Double? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-o", "%cpu=", "-p", "\(pid)"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try? process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return Double(String(decoding: data, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines))
}

func residentMegabytes() -> Int {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return -1 }
    return Int(info.resident_size) / 1_000_000
}

// MARK: - The slide deck this process draws for itself

/// Known text, so recognition can be scored rather than admired.
let slides: [[String]] = [
    ["Q3 Platform Review",
     "Owner: Basel",
     "Deadline: 14 November 2026",
     "Migration is blocked on the auth rewrite"],
    ["Revenue by region",
     "EMEA 412,000",
     "APAC 268,500",
     "Americas 903,200",
     "Churn held at 2.1 percent"],
    ["Action items",
     "1. Ship the index migration by Friday",
     "2. Nadia to confirm the vendor quote",
     "3. Re-run the load test at 4x traffic"],
    ["तिमाही समीक्षा",
     "Devanagari renders and should be read",
     "लक्ष्य पूरा हुआ"],
]

/// Renders a slide to a pixel buffer without ever putting a window on screen.
///
/// Deliberately offscreen. Driving a real window would prove one extra link in
/// the chain — that ScreenCaptureKit sees AppKit's redraw — and it costs
/// stealing the user's focus every four seconds, which is not a trade worth
/// making on a machine somebody is working on. Frame delivery is measured
/// separately against a window that is already open.
func renderSlide(_ lines: [String], scale: CGFloat = 2) -> CVPixelBuffer? {
    let width = 900, height = 560
    let pixelWidth = Int(CGFloat(width) * scale), pixelHeight = Int(CGFloat(height) * scale)
    var buffer: CVPixelBuffer?
    guard CVPixelBufferCreate(kCFAllocatorDefault, pixelWidth, pixelHeight,
                              kCVPixelFormatType_32BGRA,
                              [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                               kCVPixelBufferCGImageCompatibilityKey: true,
                               kCVPixelBufferCGBitmapContextCompatibilityKey: true]
                                as CFDictionary,
                              &buffer) == kCVReturnSuccess,
          let buffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer),
          let context = CGContext(data: base,
                                  width: pixelWidth,
                                  height: pixelHeight,
                                  bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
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
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 30, weight: .medium),
        .foregroundColor: NSColor.black,
    ]
    let text = NSAttributedString(string: lines.joined(separator: "\n"), attributes: attributes)
    text.draw(in: NSRect(x: 40, y: 20, width: CGFloat(width) - 80, height: CGFloat(height) - 40))
    NSGraphicsContext.restoreGraphicsState()
    return buffer
}

/// Longest common subsequence ratio, as a rough recognition score.
func similarity(_ a: String, _ b: String) -> Double {
    let x = Array(a.lowercased().filter { !$0.isWhitespace })
    let y = Array(b.lowercased().filter { !$0.isWhitespace })
    guard !x.isEmpty, !y.isEmpty else { return 0 }
    var row = [Int](repeating: 0, count: y.count + 1)
    for i in 1...x.count {
        var previous = 0
        for j in 1...y.count {
            let temporary = row[j]
            row[j] = x[i - 1] == y[j - 1] ? previous + 1 : max(row[j], row[j - 1])
            previous = temporary
        }
    }
    return Double(row[y.count]) / Double(max(x.count, y.count))
}

// MARK: - Capture

func capture(window: SCWindow, seconds: Double) async -> Collector {
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    // Point size times the backing scale. OCR accuracy is very sensitive to
    // this: capturing a Retina window at point size halves the glyph height.
    config.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
    config.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
    config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    config.queueDepth = 3
    config.showsCursor = false
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.capturesAudio = false
    print("  capturing \(window.owningApplication?.applicationName ?? "?") — "
          + "\(window.title ?? "") at \(config.width)x\(config.height), "
          + "scale \(filter.pointPixelScale), 1 fps")

    let collector = Collector()
    let stream = SCStream(filter: filter, configuration: config, delegate: collector)
    let queue = DispatchQueue(label: "spike.screentext", qos: .utility)
    do {
        try stream.addStreamOutput(collector, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
    } catch {
        print("  startCapture failed: \(error)")
        return collector
    }

    let began = Date()
    var cpuSamples: [Double] = []
    let pid = ProcessInfo.processInfo.processIdentifier
    while Date().timeIntervalSince(began) < seconds {
        try? await Task.sleep(for: .seconds(1))
        if let cpu = processCPU(pid: pid) { cpuSamples.append(cpu) }
    }
    try? await stream.stopCapture()
    // Let any OCR still in flight land before the summary is printed.
    collector.ocrQueue.sync {}

    let wall = Date().timeIntervalSince(began)
    print(String(format: "\n  %.1f s of capture", wall))
    print("  frames delivered: \(collector.delivered) (complete \(collector.complete), "
          + "started \(collector.started), idle \(collector.idle), blank \(collector.blank))")
    print("  pixel buffer: \(collector.frameBytes) bytes per frame")
    print("  frames past the hash threshold: \(collector.changes) → \(collector.ocrRuns) OCR runs")
    if !collector.hashSeconds.isEmpty {
        let mean = collector.hashSeconds.reduce(0, +) / Double(collector.hashSeconds.count)
        print(String(format: "  hash cost: mean %.4f s over %d frames",
                     mean, collector.hashSeconds.count))
    }
    if !collector.ocrSeconds.isEmpty {
        let mean = collector.ocrSeconds.reduce(0, +) / Double(collector.ocrSeconds.count)
        print(String(format: "  OCR latency: mean %.3f s, min %.3f, max %.3f",
                     mean, collector.ocrSeconds.min()!, collector.ocrSeconds.max()!))
        let chars = collector.texts.map(\.count)
        print("  characters recognised per pass: \(chars)")
    }
    if !cpuSamples.isEmpty {
        let mean = cpuSamples.reduce(0, +) / Double(cpuSamples.count)
        print(String(format: "  process CPU: mean %.1f%%, max %.1f%%", mean, cpuSamples.max()!))
    }
    print("  resident memory: \(residentMegabytes()) MB")
    if collector.hashes.count > 1 {
        let distances = (1..<collector.hashes.count)
            .map { hamming(collector.hashes[$0 - 1], collector.hashes[$0]) }
        print("  consecutive hash distances: \(distances)")
    }
    return collector
}

func shareableWindows() async -> [SCWindow] {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(
            true, onScreenWindowsOnly: true)
        print("  displays \(content.displays.count), applications \(content.applications.count), "
              + "on-screen windows \(content.windows.count)")
        return content.windows
    } catch {
        print("  SCShareableContent failed: \(error)")
        print("  (this is exactly what a missing Screen Recording grant looks like)")
        return []
    }
}

// MARK: - main

let arguments = CommandLine.arguments
let duration = arguments.count > 1 ? (Double(arguments[1]) ?? 20) : 20
let match = arguments.count > 2 ? arguments[2] : nil

// ScreenCaptureKit reaches CoreGraphics window services, which assert
// CGS_REQUIRE_INIT in a process that has never connected to the window server.
// A bare command-line tool has not, so the app object is created and the run
// loop entered even in the live-window mode that draws nothing of its own.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

Task { @MainActor in
    reportLanguages()

    // MARK: Accuracy and latency, offscreen
    //
    // No window, no focus change, no sound. This is the half that says whether
    // the recognised text is *right*, which is the only part that needs known
    // input.
    print("\n== OCR against known text, rendered offscreen ==")
    let scorer = Collector()
    var hashes: [UInt64] = []
    for (index, lines) in slides.enumerated() {
        guard let buffer = renderSlide(lines) else { print("  render failed"); continue }
        if let hash = differenceHash(buffer, context: scorer.context) { hashes.append(hash) }
        scorer.runOCR(on: buffer, distance: 64)
        let wanted = lines.joined(separator: "\n")
        let got = scorer.texts.last ?? ""
        print(String(format: "  slide %d: similarity %.3f", index + 1, similarity(wanted, got)))
        if similarity(wanted, got) < 0.95 {
            print("    expected: \(wanted.replacingOccurrences(of: "\n", with: " ⏎ "))")
            print("    got:      \(got.replacingOccurrences(of: "\n", with: " ⏎ "))")
        }
    }
    if !scorer.ocrSeconds.isEmpty {
        let mean = scorer.ocrSeconds.reduce(0, +) / Double(scorer.ocrSeconds.count)
        print(String(format: "  OCR latency on 1800x1120: mean %.3f s, min %.3f, max %.3f",
                     mean, scorer.ocrSeconds.min()!, scorer.ocrSeconds.max()!))
    }
    if hashes.count > 1 {
        let distances = (1..<hashes.count).map { hamming(hashes[$0 - 1], hashes[$0]) }
        print("  hash distance between different slides: \(distances)")
        // The same slide twice must be zero, or the change detector will OCR
        // static content forever.
        if let again = renderSlide(slides[0]),
           let hash = differenceHash(again, context: scorer.context) {
            print("  hash distance for the same slide re-rendered: \(hamming(hashes[0], hash))")
        }
    }

    // MARK: Frame delivery from a real window
    print("\n== ScreenCaptureKit frame delivery ==")
    let windows = await shareableWindows()
        .filter { ($0.title?.isEmpty == false) && $0.frame.width > 300 }
        .sorted { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }
    let target = match.flatMap { needle in
        windows.first {
            ($0.title ?? "").localizedCaseInsensitiveContains(needle)
            || ($0.owningApplication?.applicationName ?? "")
                .localizedCaseInsensitiveContains(needle)
        }
    } ?? windows.first
    guard let target else { print("  no window available to capture"); exit(1) }
    _ = await capture(window: target, seconds: duration)
    exit(0)
}

app.run()
