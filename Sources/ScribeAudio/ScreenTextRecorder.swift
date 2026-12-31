import Foundation
import OSLog
import ScribeCore

#if os(macOS)

import Accelerate
@preconcurrency import CoreMedia
import CoreVideo
import ScreenCaptureKit
import Vision

/// Reads the text off one window while a recording is running.
///
/// ## What it does, and what it deliberately does not
///
/// Captures a **single window or a single application**, never the desktop. That
/// is the whole privacy design and it is not a default that can be changed: a
/// desktop capture during a recorded meeting takes in notifications, a password
/// manager, unrelated tabs and whatever else is on screen, and no amount of
/// filtering afterwards puts that back. Scoping to the conferencing window is
/// also the quality answer, because that is where the text is.
///
/// Keeps **no pixels**. Frames are fingerprinted, recognised and dropped. What
/// survives is text with a media-clock timestamp, which is tens of kilobytes an
/// hour against gigabytes for video, and unlike video it can be searched and
/// handed to a model.
///
/// ## Never at the recording's expense
///
/// The rule this file is built around: **audio capture and transcription take
/// priority, always.** A slow recognition pass must not stall or drop the
/// recording, and that is not a hope, it is enforced by structure.
///
/// * Recognition never runs on the stream's delivery queue. It cannot: the spike
///   measured a recognition attempt taking 15.7 seconds on this OS build, and
///   with that on the delivery queue the stream reported **one frame in 22
///   seconds** because every subsequent delivery was stuck behind it.
/// * Frames are copied out of ScreenCaptureKit's pool before leaving the
///   handler, because the pool recycles them the instant it returns.
/// * There is exactly one recognition in flight. A frame arriving while one is
///   running is dropped rather than queued — a backlog of screenshots is memory
///   growing behind a recording, and the *next* frame is a better picture of the
///   screen than a stale one anyway.
/// * Everything runs at `.utility`, below the recording's own queues.
///
/// ## Why this is macOS-only
///
/// ScreenCaptureKit does not exist on iOS in this form. The phone equivalent is a
/// Broadcast Upload Extension with a ~50 MB memory ceiling, which is a different
/// piece of work and a different set of trade-offs. See the `#else` branch.
public final class ScreenTextRecorder: @unchecked Sendable {

    // MARK: Configuration

    public struct Configuration: Sendable {
        /// How often at most a frame is asked for.
        ///
        /// Two seconds rather than one. Slides do not change faster than that,
        /// and the per-frame fingerprint is the only cost that scales with this
        /// number, so halving the rate halves the idle cost of the feature.
        public var captureInterval: TimeInterval = 2
        /// Fingerprint distance past which a frame is worth recognising.
        public var changeThreshold: Int = FrameFingerprint.changeThreshold
        /// Recognition confidence below which a line is discarded.
        public var minimumConfidence: Double = ScreenText.minimumConfidence

        public init() {}
    }

    // MARK: State

    private let log = Logger(subsystem: "com.scribe.audio", category: "screen-text")
    private let configuration: Configuration

    /// Where recognition happens. Serial, `.utility`, and not the stream's queue.
    private let recognitionQueue = DispatchQueue(label: "com.scribe.screen-text.recognition",
                                                qos: .utility)
    /// Where frames are handed to us. Separate from recognition on purpose.
    private let deliveryQueue = DispatchQueue(label: "com.scribe.screen-text.delivery",
                                              qos: .utility)
    /// Guards everything below, which is touched from both queues.
    private let lock = NSLock()

    private var stream: SCStream?
    private var output: FrameCollector?
    private var entries: [ScreenTextEntry] = []
    private var cost = ScreenTextCost()
    private var lastFingerprint: FrameFingerprint?
    private var recognitionInFlight = false
    private var isSuspended = false
    private var availability: ScreenTextRecognitionAvailability = .unknown
    private var startedAt: Date?
    private var deduplicator = ScreenTextDeduplicator()
    private var capturedAppName: String?
    private var capturedWindowTitle: String?

    /// Asked for the media time each frame should be stamped with.
    ///
    /// A closure rather than a `RecordingTimeline` copy because the timeline
    /// advances and pauses while this runs, and a snapshot taken at start would
    /// drift from the transcript the first time the user paused. Set by
    /// `RecordingEngine`, which owns the clock.
    private var mediaClock: (@Sendable () -> TimeInterval)?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    // MARK: What the interface asks

    /// Text read so far, safe to call from anywhere.
    public var currentEntries: [ScreenTextEntry] {
        lock.withLock { entries }
    }

    /// What it has cost so far.
    public var currentCost: ScreenTextCost {
        lock.withLock {
            var snapshot = cost
            if let startedAt { snapshot.captureSeconds = Date().timeIntervalSince(startedAt) }
            return snapshot
        }
    }

    /// Which recognition level is in use, and why, for the interface to state.
    public var recognitionAvailability: ScreenTextRecognitionAvailability {
        lock.withLock { availability }
    }

    /// Whether a stream is running.
    public var isCapturing: Bool { lock.withLock { stream != nil } }

    /// What is being captured, in the words the interface shows.
    public var captureDescription: String? {
        lock.withLock {
            guard stream != nil else { return nil }
            switch (capturedAppName, capturedWindowTitle) {
            case let (app?, title?) where !title.isEmpty && title != app: return "\(app) — \(title)"
            case let (app?, _): return app
            default: return "the screen"
            }
        }
    }

    // MARK: Starting

    public enum StartFailure: Error, LocalizedError, Equatable {
        /// The screen recording grant is missing. Distinguished from every other
        /// failure because it is the only one the user can do something about,
        /// and the only one that should send them to System Settings.
        case notPermitted
        /// Nothing on screen matched the chosen source.
        case noMatchingWindow(String)
        case streamFailed(String)

        public var errorDescription: String? {
            switch self {
            case .notPermitted:
                return "Scribe needs permission to record the screen before it can "
                     + "read text from your meeting window."
            case .noMatchingWindow(let what):
                return "Nothing matching \(what) is on screen, so there is no window "
                     + "to read text from."
            case .streamFailed(let reason):
                return "Screen capture could not start: \(reason)"
            }
        }
    }

    /// Starts reading text off whatever the source resolves to.
    ///
    /// `mediaClock` is called on the delivery queue for every frame worth
    /// recognising, and must return the recording's media elapsed time.
    public func start(source: ScreenTextSource,
                      meetingApps: [MeetingApp],
                      mediaClock: @escaping @Sendable () -> TimeInterval) async throws {
        guard !isCapturing else { return }

        let content: SCShareableContent
        do {
            // The call that fails when the grant is missing. There is no API to
            // ask about the screen recording grant, so this doubles as the probe
            // — the same reasoning as `Permissions.probeSystemAudio`.
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true)
        } catch {
            log.error("shareable content refused: \(error.localizedDescription, privacy: .public)")
            throw StartFailure.notPermitted
        }

        guard let target = Self.resolve(source: source, in: content, meetingApps: meetingApps) else {
            throw StartFailure.noMatchingWindow(source.displayName)
        }

        let filter: SCContentFilter
        switch target {
        case .window(let window):
            filter = SCContentFilter(desktopIndependentWindow: window)
        case .application(let application, let display):
            // Every window of one app, and nothing else on that display. Not
            // `including:` on the display without an app filter, which would be
            // the whole desktop.
            filter = SCContentFilter(display: display,
                                     including: [application],
                                     exceptingWindows: [])
        }

        let configuration = SCStreamConfiguration()
        configuration.width = max(2, Int(filter.contentRect.width
                                        * CGFloat(filter.pointPixelScale)))
        configuration.height = max(2, Int(filter.contentRect.height
                                         * CGFloat(filter.pointPixelScale)))
        configuration.minimumFrameInterval = CMTime(seconds: self.configuration.captureInterval,
                                                   preferredTimescale: 600)
        // Three, not one. One means a frame is only handed over once the previous
        // buffer is back in the pool, which couples delivery to whatever this
        // recorder is doing; three gives room without letting a backlog build.
        configuration.queueDepth = 3
        // The cursor is not text and it moves constantly, which would defeat the
        // whole change-detection design by itself.
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        // Nothing here touches audio. The recording owns the audio path and this
        // feature must not open a second one.
        configuration.capturesAudio = false

        let collector = FrameCollector(recorder: self)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: collector)
        do {
            try stream.addStreamOutput(collector, type: .screen,
                                       sampleHandlerQueue: deliveryQueue)
            try await stream.startCapture()
        } catch {
            throw StartFailure.streamFailed(error.localizedDescription)
        }

        lock.withLock {
            self.stream = stream
            self.output = collector
            self.entries = []
            self.cost = ScreenTextCost()
            self.lastFingerprint = nil
            self.startedAt = Date()
            self.mediaClock = mediaClock
            switch target {
            case .window(let window):
                self.capturedAppName = window.owningApplication?.applicationName
                self.capturedWindowTitle = window.title
            case .application(let application, _):
                self.capturedAppName = application.applicationName
                self.capturedWindowTitle = nil
            }
        }
        log.info("""
            reading screen text from \(self.captureDescription ?? "?", privacy: .public) \
            at \(self.configuration.captureInterval, format: .fixed(precision: 1))s intervals
            """)

        probeRecognitionLevel()
    }

    /// Establishes which recognition level works, off the capture path.
    ///
    /// Separate and asynchronous because on this OS build the answer costs
    /// **15.7 seconds** to obtain: the accurate model fails to load with an Apple
    /// Neural Engine runtime error and takes that long to say so. Doing this
    /// inline would delay the first capture by sixteen seconds; doing it per
    /// frame would delay every one.
    ///
    /// Until it returns, capture proceeds at the fast level, which works. Entries
    /// record which level read them, so a recording that starts fast and switches
    /// to accurate is accounted for honestly rather than averaged.
    private func probeRecognitionLevel() {
        recognitionQueue.async { [weak self] in
            guard let self else { return }
            let verdict = Self.probeAccurateLevel()
            self.lock.withLock { self.availability = verdict }
            switch verdict {
            case .accurateAvailable:
                self.log.info("accurate text recognition is available; using it")
            case .fastOnly(let reason):
                self.log.notice("""
                    accurate text recognition unavailable, falling back to fast \
                    (\(reason, privacy: .public)); Devanagari on screen will not be read
                    """)
            case .unknown:
                break
            }
        }
    }

    /// Tries the accurate level once and reports what happened.
    ///
    /// Public so the headless harness can report the verdict without starting a
    /// capture, which is how the timings quoted for this feature are obtained
    /// repeatably.
    public static func probeAccurateLevel() -> ScreenTextRecognitionAvailability {
        // Sized like a real capture rather than as small as possible.
        //
        // What this probe is really waiting for is a one-time, machine-wide build
        // of the accurate model. Until that completes, every attempt fails with an
        // Apple Neural Engine runtime error after **15 to 30 seconds** — which
        // looked exactly like a permanently broken model until enough attempts had
        // been made for it to finish, after which recognition works everywhere in
        // about 130 ms. That is the whole reason this is probed off the capture
        // path instead of inline.
        //
        // Probing at a realistic size costs nothing extra and removes a variable,
        // and the verdict is treated as an indication rather than a guarantee:
        // `recognise(_:mediaTime:)` downgrades itself if a real frame fails.
        let width = 1600, height = 1000
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        // A few dark bands, so a working recogniser has something to look at
        // rather than returning empty and being indistinguishable from a failure.
        for row in stride(from: height / 4, to: height / 2, by: 40) {
            for band in 0..<24 {
                for column in stride(from: width / 8, to: width * 3 / 4, by: 7) {
                    let offset = ((row + band) * width + column) * 4
                    pixels[offset] = 0; pixels[offset + 1] = 0; pixels[offset + 2] = 0
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height,
                                  bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(
                                    rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                            | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent)
        else { return .fastOnly(reason: "could not build a probe image") }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ScreenTextRecognitionLevel.accurate.requestedLanguages
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return .accurateAvailable
        } catch {
            // Reported verbatim rather than paraphrased. When this eventually
            // starts working on a newer OS build, the exact string is what makes
            // it possible to tell that it changed.
            return .fastOnly(reason: "\(error)")
        }
    }

    // MARK: Stopping

    /// Stops capture and hands back everything that was read.
    ///
    /// Drains the recognition queue first, so a pass that was in flight when the
    /// user pressed stop still lands. That wait is bounded by one recognition —
    /// tens of milliseconds — and it happens after the audio is already safe.
    @discardableResult
    public func stop() async -> (entries: [ScreenTextEntry], cost: ScreenTextCost) {
        let running = lock.withLock { () -> SCStream? in
            let current = stream
            stream = nil
            return current
        }
        if let running {
            do { try await running.stopCapture() }
            catch {
                log.debug("stopping the screen stream: \(error.localizedDescription, privacy: .public)")
            }
        }
        // Barrier rather than a sleep: returns exactly when the queue is empty.
        await withCheckedContinuation { continuation in
            recognitionQueue.async { continuation.resume() }
        }
        return lock.withLock {
            if let startedAt { cost.captureSeconds = Date().timeIntervalSince(startedAt) }
            startedAt = nil
            output = nil
            mediaClock = nil
            let result = (entries, cost)
            log.info("screen text capture finished: \(self.cost.summary, privacy: .public)")
            return result
        }
    }

    // MARK: The frame path

    /// Called on the delivery queue for every sample buffer.
    ///
    /// Everything here has to be quick. This is the queue ScreenCaptureKit
    /// delivers on, and time spent here is delivery that does not happen.
    /// Stops reading while the recording is paused, without tearing the stream
    /// down.
    ///
    /// A paused recording must not be reading the screen: the user has stopped
    /// the record, and whatever they do next — check their bank, read a private
    /// message — is the reason they paused. `SCStream` has no pause of its own,
    /// and stopping and restarting it for every pause would mean a fresh
    /// permission-shaped stall and a lost fingerprint each time, so frames keep
    /// arriving and are discarded here instead. They cost a delivery each and
    /// nothing more: nothing is fingerprinted, recognised or stored.
    public func setSuspended(_ suspended: Bool) {
        lock.withLock {
            guard isSuspended != suspended else { return }
            isSuspended = suspended
            // The screen almost certainly changed while the recording was
            // paused, and a stale fingerprint would either suppress the first
            // real frame after resuming or pass it through for the wrong reason.
            if !suspended { lastFingerprint = nil }
        }
    }

    fileprivate func handle(sampleBuffer: CMSampleBuffer) {
        let suspended = lock.withLock { () -> Bool in
            cost.framesDelivered += 1
            return isSuspended
        }
        guard !suspended else { return }

        // ScreenCaptureKit says whether the window changed before we look at any
        // pixels, and for a static meeting screen the answer is almost always
        // "no" — measured, 20 of 21 frames. Believing it is free; ignoring it
        // would mean fingerprinting a screen that is known not to have moved.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer,
                                                                    createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: raw) {
            switch status {
            case .complete:
                break
            case .idle, .blank, .suspended, .started, .stopped:
                lock.withLock { cost.framesIdle += 1 }
                return
            @unknown default:
                return
            }
        }

        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let fingerprintBegan = Date()
        guard let fingerprint = Self.fingerprint(of: buffer) else { return }
        let fingerprintCost = Date().timeIntervalSince(fingerprintBegan)

        let shouldRecognise = lock.withLock { () -> Bool in
            cost.framesHashed += 1
            cost.fingerprintSeconds += fingerprintCost
            defer { lastFingerprint = fingerprint }
            guard let previous = lastFingerprint else { return true }
            guard fingerprint.isMeaningfullyDifferent(from: previous,
                                                      threshold: configuration.changeThreshold)
            else { return false }
            cost.framesChanged += 1
            // One at a time. A frame arriving while recognition is running is
            // dropped, not queued: a queue of screenshots is unbounded memory
            // sitting behind a live recording, and the next frame is a better
            // picture of the screen than a stale one would have been.
            guard !recognitionInFlight else { return false }
            recognitionInFlight = true
            return true
        }
        guard shouldRecognise else { return }

        // Copied before leaving this handler. The stream's buffers come out of a
        // pool `queueDepth` deep and go back into it the moment this returns, so
        // anything outliving the handler has to own its pixels.
        guard let copy = Self.copy(buffer) else {
            lock.withLock { recognitionInFlight = false }
            return
        }
        let mediaTime = lock.withLock { mediaClock }?() ?? 0

        // Boxed because a CVPixelBuffer is not Sendable and there is no way to
        // make one so. The claim being made is narrow and true: this buffer was
        // created by `copy(_:)` a few lines up, nothing else has ever seen it,
        // and it is read on exactly one queue from here on.
        let frame = FrameBox(copy)
        recognitionQueue.async { [weak self] in
            self?.recognise(frame.buffer, mediaTime: mediaTime)
        }
    }

    fileprivate func handle(streamStopped error: any Error) {
        // A stream that stops on its own — the window closed, the user revoked
        // the grant mid-meeting — must not look like a recording problem. The
        // recording carries on; this feature simply has nothing more to read.
        log.notice("""
            screen capture stopped on its own: \(error.localizedDescription, privacy: .public). \
            The recording is unaffected.
            """)
        lock.withLock { stream = nil }
    }

    /// A recognition request configured for one level.
    static func request(for level: ScreenTextRecognitionLevel,
                        languages: [String]? = nil) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level == .accurate ? .accurate : .fast
        request.recognitionLanguages = languages ?? level.requestedLanguages
        // On, and worth being deliberate about: correction is what turns "dead1ine"
        // into "deadline", and slide text is exactly the short, capitalised,
        // proper-noun-heavy material where OCR needs the help.
        request.usesLanguageCorrection = true
        return request
    }

    /// The best candidate for each observation, with where it came from.
    static func lines(from request: VNRecognizeTextRequest) -> [ScreenTextLine] {
        (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return ScreenTextLine(text: candidate.string,
                                  confidence: Double(candidate.confidence),
                                  region: observation.boundingBox)
        }
    }

    /// Recognition, on the recognition queue, never on the delivery queue.
    private func recognise(_ buffer: CVPixelBuffer, mediaTime: TimeInterval) {
        defer { lock.withLock { recognitionInFlight = false } }

        var level = lock.withLock { availability.level }

        let began = Date()
        var request = Self.request(for: level)
        do {
            try VNImageRequestHandler(cvPixelBuffer: buffer, options: [:]).perform([request])
        } catch where level == .accurate {
            // The accurate model would not load for a frame this size. Downgrade
            // and read this frame at the fast level rather than losing it.
            //
            // This is here rather than left to the probe because the probe cannot
            // be trusted: Vision selects a model variant by input size, so an
            // accurate level that works on a probe image can still fail on a real
            // capture. Without this the failure would be total and silent — Vision
            // caches the failure per process, so every later frame would fail in
            // 0.01 s and the recording would end with no screen text and no
            // explanation. Recovering from the real thing is the only reliable
            // signal there is.
            log.notice("""
                accurate recognition failed on a \
                \(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer)) frame \
                (\(error.localizedDescription, privacy: .public)); \
                dropping to the fast level for the rest of this recording
                """)
            lock.withLock { availability = .fastOnly(reason: "\(error)") }
            level = .fast
            request = Self.request(for: level)
            do {
                try VNImageRequestHandler(cvPixelBuffer: buffer, options: [:]).perform([request])
            } catch {
                log.error("""
                    text recognition failed at both levels: \
                    \(error.localizedDescription, privacy: .public)
                    """)
                return
            }
        } catch {
            log.error("text recognition failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        var lines = Self.lines(from: request)

        // A second pass with the language order reversed, when the first produced
        // anything doubtful.
        //
        // Vision lets the first requested language dominate, and the effect is not
        // subtle: with English first, a screenful of Devanagari comes back as
        // confident Latin nonsense; with Hindi first, English comes back mangled.
        // Neither order is safe alone, and the nonsense clears the confidence
        // floor, so this is the difference between reading Hindi off a screen and
        // putting invented text in the transcript.
        //
        // Unconditional, having tried to make it conditional. A confident first
        // pass turned out to say nothing about whether anything was missed — see
        // `ScreenText.needsSecondPass` for the measurement.
        if let alternate = level.secondPassLanguages, ScreenText.needsSecondPass(lines) {
            let second = Self.request(for: level, languages: alternate)
            if (try? VNImageRequestHandler(cvPixelBuffer: buffer, options: [:])
                    .perform([second])) != nil {
                lines = ScreenText.merge(passes: [lines, Self.lines(from: second)])
            }
        }
        let elapsed = Date().timeIntervalSince(began)

        let (app, title) = lock.withLock { (capturedAppName, capturedWindowTitle) }
        let entry = ScreenText.entry(from: lines,
                                     mediaTime: mediaTime,
                                     appName: app,
                                     windowTitle: title,
                                     level: level,
                                     minimumConfidence: configuration.minimumConfidence)

        lock.withLock {
            cost.recognitionPasses += 1
            cost.recognitionSeconds += elapsed
            cost.slowestRecognitionSeconds = max(cost.slowestRecognitionSeconds, elapsed)
            guard let entry else {
                // Not an error. A slide of pure Nastaliq recognises as nothing at
                // all, and so does a call with nobody sharing their screen.
                cost.linesDropped += lines.count
                return
            }
            cost.linesDropped += entry.droppedLineCount
            switch deduplicator.offer(entry, to: &entries) {
            case .added:
                cost.entriesStored += 1
                cost.charactersStored += entry.text.utf8.count
            case .folded:
                cost.entriesFolded += 1
            case .discarded:
                break
            }
        }
    }

    // MARK: Resolving what to capture

    fileprivate enum Target {
        case window(SCWindow)
        case application(SCRunningApplication, SCDisplay)
    }

    /// Picks the window or application to capture, or nothing.
    ///
    /// Reuses the meeting app list rather than keeping a second one, so a user who
    /// has curated which apps count as meetings does not have to do it twice, and
    /// so helper processes are matched the same way — `MeetingDetection.match`
    /// exists because Chrome's audio comes from `com.google.Chrome.helper`, and
    /// the same prefix rule identifies its windows here.
    fileprivate static func resolve(source: ScreenTextSource,
                                    in content: SCShareableContent,
                                    meetingApps: [MeetingApp]) -> Target? {
        // Windows worth considering at all: on screen, titled, and big enough to
        // hold text. The size floor drops the menu bar extras, notification
        // banners and tooltips that would otherwise win on being frontmost.
        let candidates = content.windows
            .filter { $0.isOnScreen }
            .filter { ($0.title?.isEmpty == false) }
            .filter { $0.frame.width >= 400 && $0.frame.height >= 300 }
            // Largest first: of a conferencing app's several windows, the shared
            // content is in the big one, and the small ones are chat and controls.
            .sorted { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }

        switch source {
        case .meetingApp:
            guard let window = candidates.first(where: { window in
                guard let bundleIdentifier = window.owningApplication?.bundleIdentifier
                else { return false }
                // The same matcher meeting detection uses, so a helper process
                // window — `com.google.Chrome.helper` and its kin — is recognised
                // as belonging to its parent rather than missed.
                return MeetingDetection.match(bundleIdentifier, in: meetingApps) != nil
            }) else { return nil }
            return .window(window)

        case .application(let bundleIdentifier, _):
            if let window = candidates.first(where: {
                $0.owningApplication?.bundleIdentifier == bundleIdentifier
                || ($0.owningApplication?.bundleIdentifier.hasPrefix(bundleIdentifier) ?? false)
            }) {
                return .window(window)
            }
            // No window on screen but the app is running: capture the app on the
            // main display, so a window opening later is picked up without
            // restarting the stream.
            guard let application = content.applications.first(where: {
                      $0.bundleIdentifier == bundleIdentifier
                  }),
                  let display = content.displays.first else { return nil }
            return .application(application, display)
        }
    }

    /// Windows the user could sensibly be offered, for the settings screen.
    ///
    /// Deliberately returns applications rather than windows. A window identifier
    /// does not survive the app relaunching, let alone Scribe relaunching, so a
    /// persisted window choice would silently stop matching; an application does
    /// survive, and the window is resolved fresh at capture time.
    public static func capturableApplications() async -> [(bundleIdentifier: String,
                                                           name: String,
                                                           windowTitle: String?)] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true) else { return [] }
        var seen = Set<String>()
        var result: [(String, String, String?)] = []
        for window in content.windows
            .filter({ $0.isOnScreen && ($0.title?.isEmpty == false) })
            .filter({ $0.frame.width >= 400 && $0.frame.height >= 300 })
            .sorted(by: { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }) {
            guard let application = window.owningApplication,
                  !application.bundleIdentifier.isEmpty,
                  application.bundleIdentifier != Bundle.main.bundleIdentifier,
                  seen.insert(application.bundleIdentifier).inserted else { continue }
            result.append((application.bundleIdentifier,
                           application.applicationName,
                           window.title))
        }
        return result.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    /// Whether the screen recording grant is in place.
    ///
    /// Probed rather than queried, because there is no API to query it — the same
    /// approach and the same reasoning as `Permissions.probeSystemAudio`. Asking
    /// for shareable content is exactly what capture does, so the answer is
    /// authoritative rather than inferred.
    public static func screenRecordingStatus() async -> PermissionStatus {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true)
            return .granted
        } catch {
            // ScreenCaptureKit does not distinguish "denied" from "not yet asked"
            // in a way worth acting on differently: both mean the user has to
            // visit the pane, and the first call is also what prompts.
            return .denied
        }
    }

    // MARK: Pixels

    /// A 64-bit difference hash of one frame.
    ///
    /// vImage rather than CoreImage. The spike measured CoreImage's Lanczos scale
    /// at **33 ms** on a 2560×1600 frame, which is the single largest per-frame
    /// cost in the whole feature and it lands on the delivery queue. vImage does
    /// the same reduction on the CPU without a GPU round trip.
    static func fingerprint(of buffer: CVPixelBuffer) -> FrameFingerprint? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return nil }

        var source = vImage_Buffer(data: base,
                                   height: vImagePixelCount(height),
                                   width: vImagePixelCount(width),
                                   rowBytes: CVPixelBufferGetBytesPerRow(buffer))

        let gridWidth = FrameFingerprint.gridWidth
        let gridHeight = FrameFingerprint.gridHeight
        var small = [UInt8](repeating: 0, count: gridWidth * gridHeight * 4)
        var scaled = small.withUnsafeMutableBytes {
            vImage_Buffer(data: $0.baseAddress,
                          height: vImagePixelCount(gridHeight),
                          width: vImagePixelCount(gridWidth),
                          rowBytes: gridWidth * 4)
        }
        // A box average over the whole frame, not a subsample. Sampling 72 pixels
        // out of four million would be cheaper and would miss a slide change that
        // happened not to land on one of them.
        guard vImageScale_ARGB8888(&source, &scaled, nil,
                                   vImage_Flags(kvImageHighQualityResampling)) == kvImageNoError
        else { return nil }

        // BGRA, so index 0 is blue and 2 is red. Rec. 601 luma, which is what
        // perceptual hashing conventionally uses.
        var luminance = [Double](repeating: 0, count: gridWidth * gridHeight)
        for pixel in 0..<(gridWidth * gridHeight) {
            let offset = pixel * 4
            luminance[pixel] = 0.114 * Double(small[offset])
                             + 0.587 * Double(small[offset + 1])
                             + 0.299 * Double(small[offset + 2])
        }
        return FrameFingerprint(luminance: luminance)
    }

    /// An independent copy of a frame, so it can outlive the delivery handler.
    static func copy(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        var copy: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  CVPixelBufferGetPixelFormatType(buffer),
                                  [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
                                    as CFDictionary,
                                  &copy) == kCVReturnSuccess,
              let copy else { return nil }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        CVPixelBufferLockBaseAddress(copy, [])
        defer {
            CVPixelBufferUnlockBaseAddress(copy, [])
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        guard let source = CVPixelBufferGetBaseAddress(buffer),
              let destination = CVPixelBufferGetBaseAddress(copy) else { return nil }
        let sourceStride = CVPixelBufferGetBytesPerRow(buffer)
        let destinationStride = CVPixelBufferGetBytesPerRow(copy)
        // Row by row rather than one memcpy: the two strides are not necessarily
        // equal, because IOSurface pads rows to its own alignment.
        let bytes = min(sourceStride, destinationStride)
        for row in 0..<height {
            memcpy(destination.advanced(by: row * destinationStride),
                   source.advanced(by: row * sourceStride),
                   bytes)
        }
        return copy
    }
}

/// A pixel buffer with sole ownership, so it can cross a queue boundary.
private struct FrameBox: @unchecked Sendable {
    let buffer: CVPixelBuffer
    init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
}

/// The stream's output and delegate, kept off the recorder itself.
///
/// Separate so that `ScreenTextRecorder` does not have to be an `NSObject`, and
/// so the strong reference ScreenCaptureKit holds onto its output does not become
/// a strong reference to the recorder.
private final class FrameCollector: NSObject, SCStreamOutput, SCStreamDelegate {
    private weak var recorder: ScreenTextRecorder?

    init(recorder: ScreenTextRecorder) {
        self.recorder = recorder
        super.init()
    }

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen else { return }
        recorder?.handle(sampleBuffer: sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        recorder?.handle(streamStopped: error)
    }
}

#else

/// The same shape, doing nothing, everywhere that is not macOS.
///
/// Not a stub waiting to be filled in with the same design. ScreenCaptureKit as
/// used above does not exist on iOS: reading another app's screen there means a
/// Broadcast Upload Extension, which the user starts from Control Centre rather
/// than from Scribe, runs in a separate process under a **~50 MB** memory ceiling,
/// and would need a third app slot in a free Apple ID that already spends its
/// three on Scribe and the Watch app. That is a different feature with different
/// trade-offs, and pretending otherwise here would only hide the fact.
///
/// This exists so `RecordingEngine` stays one type on both platforms rather than
/// two with a seam down the middle, which is the same reason `MeetingMonitor` has
/// a no-op half.
public final class ScreenTextRecorder: @unchecked Sendable {

    public struct Configuration: Sendable {
        public var captureInterval: TimeInterval = 2
        public var changeThreshold: Int = FrameFingerprint.changeThreshold
        public var minimumConfidence: Double = ScreenText.minimumConfidence
        public init() {}
    }

    public enum StartFailure: Error, LocalizedError, Equatable {
        case notPermitted
        case noMatchingWindow(String)
        case streamFailed(String)

        public var errorDescription: String? {
            "Reading text from the screen is a Mac feature."
        }
    }

    public init(configuration: Configuration = Configuration()) {}

    public var currentEntries: [ScreenTextEntry] { [] }
    public var currentCost: ScreenTextCost { ScreenTextCost() }
    public var recognitionAvailability: ScreenTextRecognitionAvailability { .unknown }
    public var isCapturing: Bool { false }
    public var captureDescription: String? { nil }

    /// Accepts the arguments and reads nothing.
    public func start(source: ScreenTextSource,
                      meetingApps: [MeetingApp],
                      mediaClock: @escaping @Sendable () -> TimeInterval) async throws {
        Logger(subsystem: "com.scribe.audio", category: "screen-text")
            .debug("screen text capture is macOS-only; nothing started")
    }

    /// Nothing is running, so there is nothing to suspend.
    ///
    /// Present rather than omitted because `RecordingEngine.pause()` calls it
    /// unconditionally, and the whole point of this half of the file is that the
    /// engine is one type on both platforms. Leaving it out is how the iOS build
    /// breaks while the Mac build stays green.
    public func setSuspended(_ suspended: Bool) {}

    @discardableResult
    public func stop() async -> (entries: [ScreenTextEntry], cost: ScreenTextCost) {
        ([], ScreenTextCost())
    }

    /// Always empty, so the settings screen has nothing to offer and says so.
    public static func capturableApplications() async -> [(bundleIdentifier: String,
                                                           name: String,
                                                           windowTitle: String?)] { [] }

    /// There is no screen recording grant to hold on this platform.
    public static func screenRecordingStatus() async -> PermissionStatus { .denied }
}

#endif
