// Headless screen text harness.
//
// Runs the real `ScreenTextRecorder` — not a copy of it — against a window that
// is already open, then takes what it read and pushes it through the two places
// the feature claims it ends up: the search index and the ChatGPT hand-off. The
// point is that those claims get checked rather than asserted, and that the cost
// figures quoted for this feature are measured on this machine rather than
// estimated.
//
// It is deliberately separate from ScribeVerify. That harness is driven by the
// file control channel and its script plays audio through the speakers; this one
// makes no sound at all and needs none, because reading a screen is silent.
//
// Usage:
//   ScribeScreenProbe [seconds] [window or app name]
//
//   ScribeScreenProbe                 # 20 seconds, largest window on screen
//   ScribeScreenProbe 60 Chrome       # a minute of Chrome
//
// Needs an NSApplication: ScreenCaptureKit reaches CoreGraphics window services,
// which assert CGS_REQUIRE_INIT in a process that has never connected to the
// window server. It uses the accessory activation policy and never activates, so
// nothing is stolen from whatever the user is doing.

import AppKit
import Foundation
import ScribeAudio
import ScribeCore
import Vision

setvbuf(stdout, nil, _IONBF, 0)

let arguments = Array(CommandLine.arguments.dropFirst())
let scriptsOnly = arguments.contains("--scripts")
let positional = arguments.filter { !$0.hasPrefix("--") }
let seconds = positional.first.flatMap(Double.init) ?? 20
let wanted = positional.count > 1 ? positional[1] : nil

func heading(_ text: String) {
    print("\n\u{001B}[1m== \(text) ==\u{001B}[0m")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// MARK: The production path, end to end
//
// Everything below drives `ScreenTextRecorder` directly, which is most of the
// feature but not the part that broke. The app crashed on the clock that
// `RecordingEngine` hands the recorder, and this harness used to supply its own
// — so it ran clean while every real recording with screen text on died on its
// first captured frame. A harness that substitutes the one thing under test is
// worse than no harness, because it is believed.
//
// This mode runs the real engine instead: real start, pause, resume and stop,
// real capture, real clock. It reads Scribe's own window, so there are always
// frames to read and nothing private is ever captured, and it keeps its
// settings and recordings in temporary locations so it touches nothing the user
// owns.
@MainActor
func runEngineRecording(seconds: Double,
                        target: (bundleIdentifier: String, name: String)) async {
    heading("Recording through RecordingEngine for \(Int(seconds))s")
    print("  reading: \(target.name)")

    let suiteName = "com.scribe.screenprobe.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        print("  could not open an isolated settings store")
        exit(1)
    }
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("scribe-screen-probe-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let settings = Settings(defaults: defaults)
    settings.screenTextEnabled = true
    settings.screenTextInterval = 2
    // Scribe's own window by default: reading it cannot expose anything the
    // user would mind having on disk. Overridable, because the window has to be
    // on screen for there to be anything to read.
    settings.screenTextSource = .application(bundleIdentifier: target.bundleIdentifier,
                                             name: target.name)
    settings.micEnabled = false
    settings.systemAudioEnabled = true
    settings.liveTranscriptionEnabled = false

    let engine = RecordingEngine(settings: settings, store: SessionStore(root: root))
    engine.start()

    // The third of the run spent paused is the point: media time has to stop
    // while wall time does not, and the clock that reports it is read on the
    // capture queue throughout.
    let leg = seconds / 3
    func wait(_ duration: Double) async {
        try? await Task.sleep(for: .seconds(duration))
    }

    await wait(2)
    print("  state: \(engine.state.rawValue), reading screen: \(engine.isReadingScreen)")
    if let problem = engine.screenTextProblem {
        print("  screen capture did not start: \(problem)")
    }
    print("  target: \(engine.screenTextTarget ?? "—")")

    await wait(leg)
    let beforePause = engine.liveScreenText.last?.mediaTime ?? 0
    print("  \(engine.liveScreenText.count) entries, last at "
          + TranscriptExporter.mediaTimestamp(beforePause) + " — pausing")

    engine.pause()
    await wait(leg)
    print("  paused for \(Int(leg))s, \(engine.liveScreenText.count) entries — resuming")

    engine.resume()
    await wait(leg)

    let entries = engine.liveScreenText
    let lastMedia = entries.last?.mediaTime ?? 0
    print("  \(entries.count) entries, last at "
          + TranscriptExporter.mediaTimestamp(lastMedia))

    engine.stop()
    await wait(6)

    heading("Result")
    let wall = seconds
    print("  wall time      \(TranscriptExporter.mediaTimestamp(wall))")
    print("  last media time \(TranscriptExporter.mediaTimestamp(lastMedia))")
    print("  entries         \(entries.count)")

    var failed = false
    if entries.isEmpty {
        print("\n  FAIL: nothing was read from the screen.")
        failed = true
    }
    // Media time must have stayed behind wall time by roughly the paused leg.
    // Without that the clock was reporting wall time and the screen text would
    // line up against the wrong moment in the transcript.
    if !entries.isEmpty && lastMedia >= wall - leg * 0.5 {
        print("\n  FAIL: media time did not stop while paused "
              + "(\(TranscriptExporter.mediaTimestamp(lastMedia)) of "
              + "\(TranscriptExporter.mediaTimestamp(wall))).")
        failed = true
    }
    if !failed {
        print("\n  The clock was read on the capture queue for the whole run "
              + "without trapping, and media time excluded the pause.")
    }

    try? FileManager.default.removeItem(at: root)
    UserDefaults.standard.removePersistentDomain(forName: suiteName)
    exit(failed ? 1 : 0)
}

if arguments.contains("--engine") {
    let target: (bundleIdentifier: String, name: String)
    switch wanted?.lowercased() {
    case nil, "scribe": target = ("com.scribe.app", "Scribe")
    case "finder": target = ("com.apple.finder", "Finder")
    case "notes": target = ("com.apple.Notes", "Notes")
    case "terminal": target = ("com.apple.Terminal", "Terminal")
    default:
        print("  Unknown target “\(wanted ?? "")”. Use Scribe, Finder, Notes or Terminal.")
        exit(1)
    }
    await runEngineRecording(seconds: seconds, target: target)
}

// MARK: Known text, so recognition can be scored rather than admired
//
// Screen capture proves the plumbing. It cannot prove correctness, because
// nobody knows what a live window says. These slides are known, in the two
// scripts that matter here, so the two-pass merge can be checked against the
// truth — including the case the whole mechanism exists for, where one language
// order reads Devanagari as confident Latin nonsense.

func renderSlide(_ lines: [String]) -> CGImage {
    let width = 1200, height = 520, scale: CGFloat = 2
    let context = CGContext(
        data: nil,
        width: Int(CGFloat(width) * scale), height: Int(CGFloat(height) * scale),
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                  | CGBitmapInfo.byteOrder32Little.rawValue)!
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0,
                        width: CGFloat(width) * scale, height: CGFloat(height) * scale))
    context.scaleBy(x: scale, y: scale)
    let graphics = NSGraphicsContext(cgContext: context, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 16
    NSAttributedString(string: lines.joined(separator: "\n"),
                       attributes: [.font: NSFont.systemFont(ofSize: 28),
                                    .foregroundColor: NSColor.black,
                                    .paragraphStyle: paragraph])
        .draw(in: NSRect(x: 30, y: 20,
                         width: CGFloat(width) - 60, height: CGFloat(height) - 40))
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}

func recognise(_ image: CGImage,
               level: ScreenTextRecognitionLevel,
               languages: [String]) -> [ScreenTextLine] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = level == .accurate ? .accurate : .fast
    request.recognitionLanguages = languages
    request.usesLanguageCorrection = true
    try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    return (request.results ?? []).compactMap { observation in
        guard let candidate = observation.topCandidates(1).first else { return nil }
        return ScreenTextLine(text: candidate.string,
                              confidence: Double(candidate.confidence),
                              region: observation.boundingBox)
    }
}

func checkScripts(level: ScreenTextRecognitionLevel) {
    let cases: [(String, [String])] = [
        ("all English", ["Q3 Platform Review — Owner: Basel",
                         "Deadline: 14 November 2026, revenue 412,000",
                         "Churn held at 2.1 percent across the quarter"]),
        ("all Devanagari", ["तिमाही समीक्षा पूरी हुई",
                            "लक्ष्य पूरा हुआ",
                            "राजस्व चार लाख बारह हजार"]),
        ("code-switched", ["Q3 Platform Review",
                           "तिमाही समीक्षा पूरी हुई",
                           "Deadline: 14 November 2026",
                           "लक्ष्य पूरा हुआ"]),
        // The claim the interface makes about Urdu. Nothing should be invented
        // for it; empty is the correct and honest outcome.
        ("Urdu Nastaliq", ["یہ بہت اہم ہے",
                           "ڈیڈ لائن چودہ نومبر",
                           "اردو میں لکھا گیا"]),
    ]

    for (name, expected) in cases {
        let image = renderSlide(expected)
        let first = recognise(image, level: level, languages: level.requestedLanguages)
        print("\n  \(name)")
        print("    pass 1 (\(level.requestedLanguages.joined(separator: ", "))): "
              + "\(first.count) lines, second pass needed: "
              + "\(ScreenText.needsSecondPass(first))")
        for line in first {
            print(String(format: "        %.3f  %@", line.confidence, line.text))
        }

        var merged = first
        if ScreenText.needsSecondPass(first), let alternate = level.secondPassLanguages {
            let second = recognise(image, level: level, languages: alternate)
            print("    pass 2 (\(alternate.joined(separator: ", "))): \(second.count) lines")
            for line in second {
                print(String(format: "        %.3f  %@", line.confidence, line.text))
            }
            merged = ScreenText.merge(passes: [first, second])
        }

        let entry = ScreenText.entry(from: merged, mediaTime: 0, appName: "Keynote",
                                    windowTitle: nil, level: level)
        let got = entry?.lines ?? []
        print("    kept after merging and the confidence floor:")
        for line in got { print("        | \(line)") }
        if got.isEmpty { print("        (nothing — no text was invented)") }
        let exact = expected.filter { want in got.contains(want) }.count
        print("    \(exact)/\(expected.count) expected lines exactly right, "
              + "\(entry?.droppedLineCount ?? 0) dropped below the floor, "
              + "\(max(0, got.count - exact)) unrecognised extras")
    }
}

Task { @MainActor in
    heading("Which recognition level works here")
    let began = Date()
    let availability = ScreenTextRecorder.probeAccurateLevel()
    print(String(format: "  probed in %.2f s", Date().timeIntervalSince(began)))
    switch availability {
    case .accurateAvailable:
        print("  accurate: available — 33 languages including Hindi")
    case .fastOnly(let reason):
        print("  accurate: UNAVAILABLE — \(reason)")
        print("  falling back to fast: 6 Latin-script languages, no Devanagari")
    case .unknown:
        print("  inconclusive")
    }
    print("  using: \(availability.level.displayName)")
    print("  \(availability.level.limitation)")

    heading("Recognition against known text, in both scripts")
    checkScripts(level: availability.level)
    if scriptsOnly {
        print("\nDone. No audio was played and no audio device was touched.")
        exit(0)
    }

    heading("Screen recording permission")
    let permission = await ScreenTextRecorder.screenRecordingStatus()
    print("  \(permission)")
    guard permission == .granted else {
        print("""
              \n  Nothing further can be measured without it. Grant Screen \
              Recording to whatever launched this process in System Settings > \
              Privacy & Security.
              """)
        exit(1)
    }

    heading("What could be captured")
    let applications = await ScreenTextRecorder.capturableApplications()
    for application in applications.prefix(12) {
        print("  \(application.name)  —  \(application.windowTitle ?? "")")
    }

    // A named app if one was asked for, otherwise whatever is biggest. Never the
    // desktop: there is no code path here that could capture it.
    let source: ScreenTextSource
    if let wanted {
        guard let match = applications.first(where: {
            $0.name.localizedCaseInsensitiveContains(wanted)
            || ($0.windowTitle ?? "").localizedCaseInsensitiveContains(wanted)
        }) else {
            print("\n  Nothing on screen matches “\(wanted)”.")
            exit(1)
        }
        source = .application(bundleIdentifier: match.bundleIdentifier, name: match.name)
    } else {
        guard let first = applications.first else {
            print("\n  No window on screen is big enough to hold text.")
            exit(1)
        }
        source = .application(bundleIdentifier: first.bundleIdentifier, name: first.name)
    }

    heading("Reading the screen for \(Int(seconds))s")
    print("  target: \(source.displayName)")
    print("  \(source.explanation)")

    var configuration = ScreenTextRecorder.Configuration()
    configuration.captureInterval = 2
    let recorder = ScreenTextRecorder(configuration: configuration)

    // Stands in for the recording's media clock. Real elapsed time, starting at
    // zero, which is exactly what `RecordingTimeline.mediaElapsed()` gives an
    // unpaused recording.
    let startedAt = Date()
    let clock: @Sendable () -> TimeInterval = { Date().timeIntervalSince(startedAt) }

    do {
        try await recorder.start(source: source,
                                 meetingApps: MeetingDetection.defaultApps,
                                 mediaClock: clock)
    } catch {
        print("  could not start: \(error.localizedDescription)")
        exit(1)
    }
    print("  capturing: \(recorder.captureDescription ?? "?")")

    var lastReported = 0
    while Date().timeIntervalSince(startedAt) < seconds {
        try? await Task.sleep(for: .seconds(1))
        let entries = recorder.currentEntries
        if entries.count > lastReported {
            for entry in entries[lastReported...] {
                let stamp = TranscriptExporter.mediaTimestamp(entry.mediaTime)
                print("  [\(stamp)] \(entry.lines.count) lines, "
                      + "\(entry.text.count) chars"
                      + (entry.droppedLineCount > 0
                         ? ", \(entry.droppedLineCount) dropped" : ""))
                for line in entry.lines.prefix(3) {
                    print("      | \(line)")
                }
                if entry.lines.count > 3 { print("      | … \(entry.lines.count - 3) more") }
            }
            lastReported = entries.count
        }
    }

    let (entries, cost) = await recorder.stop()

    heading("What it cost")
    print("  \(cost.summary)")
    print("""
          \n  frames delivered \(cost.framesDelivered), idle \(cost.framesIdle), \
          fingerprinted \(cost.framesHashed), changed \(cost.framesChanged)
          """)
    print(String(format: "  fingerprint: mean %.1f ms over %d frames",
                 cost.meanFingerprintSeconds * 1000, cost.framesHashed))
    print(String(format: "  recognition: %d passes, mean %.0f ms, worst %.0f ms",
                 cost.recognitionPasses,
                 cost.meanRecognitionSeconds * 1000,
                 cost.slowestRecognitionSeconds * 1000))
    print(String(format: "  suppression: %.1f%% of delivered frames never recognised",
                 cost.suppressionRate * 100))
    print(String(format: "  CPU: %.2f%% of one core", cost.cpuCoreFraction * 100))
    print("  stored: \(cost.entriesStored) entries, \(cost.entriesFolded) folded, "
          + "\(cost.charactersStored) characters")
    print("  extrapolated: "
          + ByteCountFormatter.string(fromByteCount: Int64(cost.bytesPerHour),
                                      countStyle: .file)
          + " of text per hour of meeting")
    print("  resident memory: \(residentMegabytes()) MB")

    guard !entries.isEmpty else {
        print("""
              \n  Nothing readable was on that window, so the integration below \
              cannot be checked. Point this at a window with text in it.
              """)
        exit(1)
    }

    // MARK: Does it actually reach the places it is supposed to?

    // A session that looks like a real one: a couple of spoken segments around
    // the times the screen text landed, so the interleaving and the timestamps
    // can be seen doing their job.
    var session = Session(title: "Screen text probe")
    session.duration = seconds
    session.transcript = [
        TranscriptSegment(text: "let me share my screen for a moment",
                          startMediaTime: 1, endMediaTime: 4,
                          localeIdentifier: "en-US"),
        TranscriptSegment(text: "so that is the part I wanted to walk through",
                          startMediaTime: max(6, seconds - 4),
                          endMediaTime: max(8, seconds - 1),
                          localeIdentifier: "en-US"),
    ]
    session.screenText = entries
    session.screenTextCost = cost

    heading("In the transcript, interleaved")
    for row in ScreenText.timeline(segments: session.transcript, screenText: entries).prefix(8) {
        switch row {
        case .speech(let segment):
            print("  [\(TranscriptExporter.mediaTimestamp(segment.startMediaTime))] "
                  + "spoken: \(segment.text)")
        case .screen(let entry):
            print("  [\(TranscriptExporter.mediaTimestamp(entry.mediaTime))] "
                  + "on screen: \(entry.lines.first ?? "")")
        }
    }

    heading("In the search index")
    var index = TranscriptIndex()
    index.update(session)
    print("  \(index.lineCount) indexed lines across \(index.sessionCount) session(s), "
          + "format version \(TranscriptIndex.formatVersion)")
    // Search for a word that only ever existed on the screen, so a hit proves the
    // screen text is in there rather than the transcript.
    let candidates = entries
        .flatMap { $0.lines }
        .flatMap { $0.split(whereSeparator: { !$0.isLetter }) }
        .map(String.init)
        .filter { $0.count >= 6 }
    if let term = candidates.first(where: { word in
        !session.transcript.contains { $0.text.localizedCaseInsensitiveContains(word) }
    }) {
        let hits = index.search(term)
        print("  searching “\(term)” — a word only ever on the screen:")
        for hit in hits.prefix(3) {
            print("    \(hit.kind.displayName) at "
                  + TranscriptExporter.mediaTimestamp(hit.mediaTime)
                  + ": \(hit.context.prefix(80))")
        }
        if hits.isEmpty { print("    NO HITS — screen text is not reaching the index") }
    } else {
        print("  no distinctive word to search for")
    }

    heading("In the ChatGPT hand-off")
    let handoff = ChatGPTHandoff()
    let plan = handoff.plan(prompt: HandoffPrompt(.combined),
                            session: session,
                            segments: session.transcript,
                            destination: .desktopApp)
    let message: String
    switch plan.route {
    case .open(let url):
        message = url.absoluteString.removingPercentEncoding ?? ""
        print("  travels in the URL, \(plan.payloadLength) characters")
    case .clipboardThenOpen(_, let clipboard, _):
        message = clipboard
        print("  too long for a URL; \(clipboard.count) characters go on the clipboard")
    case .shareText(let text):
        message = text
    case .shareFile(_, _, let contents):
        message = contents
    }
    print("  screen text fence present: \(message.contains(ScreenText.promptOpenFence))")
    print("  transcript fence present: \(message.contains(ChatGPTHandoff.transcriptOpenFence))")
    print("  whole transcript carried: \(plan.carriesWholeTranscript)")
    if let first = entries.first?.lines.first {
        print("  first captured line is in the message: \(message.contains(first))")
    }
    if let briefingStart = message.range(of: "A second block below") {
        let end = message.index(briefingStart.lowerBound,
                                offsetBy: 240,
                                limitedBy: message.endIndex) ?? message.endIndex
        print("  briefing: \(message[briefingStart.lowerBound..<end])…")
    } else {
        print("  BRIEFING MISSING — the model would not be told what the block is")
    }

    print("\nDone. No audio was played and no audio device was touched.")
    exit(0)
}

/// Resident size of this process, for the memory figure above.
func residentMegabytes() -> Int {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size
                                       / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return Int(info.resident_size / 1_048_576)
}

app.run()
