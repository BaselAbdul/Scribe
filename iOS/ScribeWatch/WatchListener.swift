import AVFoundation
import Foundation
import Observation
import UserNotifications
import WatchKit
import WidgetKit
import os

/// Records with the watch's own microphone.
///
/// The watch used to be a remote control for the phone, and could not do the one
/// thing it was wanted for: iOS does not let an app in the background switch on the
/// phone's microphone. A watch app that is open may switch on its own, and goes on
/// recording after the wrist is lowered. So it needs no phone, and nobody has to take
/// one out.
@MainActor
@Observable
final class WatchListener {

    static let shared = WatchListener()

    enum State: Equatable {
        case idle
        /// The microphone is on and no sound has come yet.
        case starting
        case listening
        case paused
        /// Something else took the microphone. It is taken back when it is free.
        case interrupted
    }

    private(set) var state = State.idle
    private(set) var clock: ListenClock?
    private(set) var level: Float = 0
    private(set) var marks: [TimeInterval] = []
    /// What went wrong, in words, until it is put away.
    private(set) var problem: String?
    /// What just ended, so that the screen can say so.
    private(set) var lastEnding: ListenNote?

    var limit: ListenLimit {
        didSet { UserDefaults.standard.set(limit.rawValue, forKey: "listen.limit") }
    }

    var isActive: Bool { state != .idle }

    @ObservationIgnored let outbox: Outbox
    @ObservationIgnored private let log = Logger(subsystem: "com.scribe.mobile.watchkitapp", category: "Listen")
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var writer: PartWriter?
    @ObservationIgnored private var recording: UUID?
    @ObservationIgnored private var gaps: [ListenNote.Gap] = []
    @ObservationIgnored private var interruptedAt: Date?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var hasWarned = false
    @ObservationIgnored private var sound = SoundWatch()

    /// Refuses to start below the first and stops cleanly below the second, so that
    /// what was heard is always written.
    private static let roomToStart: Int64 = 150_000_000, roomToGoOn: Int64 = 60_000_000
    private static let batteryToGoOn: Float = 0.04
    private static let proof: Duration = .seconds(4)

    private init() {
        limit = ListenLimit(rawValue: UserDefaults.standard.integer(forKey: "listen.limit")) ?? .untilStopped
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Listen", isDirectory: true)
        outbox = Outbox(folder: folder)
        outbox.rescue(active: nil)
        observe()
        // If the app was ended while it listened, the watch face still says that it does.
        publish()
    }

    // MARK: What the buttons do

    func start(_ limit: ListenLimit? = nil) async {
        guard state == .idle else { return }
        problem = nil
        lastEnding = nil
        if let limit { self.limit = limit }
        guard await AVAudioApplication.requestRecordPermission() else {
            return fail("Scribe may not use the microphone. Allow it on this watch in Settings, Privacy & Security, Microphone.")
        }
        guard room >= Self.roomToStart else { return fail("There is not enough room left on this watch to record.") }

        let id = UUID(), now = Date()
        do {
            try outbox.prepare(id)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, policy: .default, options: [])
            // Off unless asked for, and then no tap on the wrist is felt while recording.
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try session.setActive(true)
            recording = id
            clock = ListenClock(startedAt: now, limit: self.limit.seconds)
            marks = []
            gaps = []
            hasWarned = false
            state = .starting
            try openMicrophone(id, startedAt: now, after: nil)
        } catch {
            log.error("could not start: \(error.localizedDescription, privacy: .public)")
            tidyUp()
            return fail("The microphone could not be switched on. If another app or a call is using it, end that and try again.")
        }

        // The screen says it is listening only when sound has really come. A recorder
        // that thinks it is running and hears nothing is the worst kind.
        let deadline = ContinuousClock.now + Self.proof
        while ContinuousClock.now < deadline, writer?.hasSound != true { try? await Task.sleep(for: .milliseconds(50)) }
        guard recording == id else { return }
        // A call came in the middle of this. What there is stays, and it goes on after.
        if state == .interrupted, writer?.seconds ?? 0 > 0 { tick(); return publish() }
        guard state == .starting, writer?.hasSound == true else {
            tidyUp()
            outbox.rescue(active: nil)
            return fail("The microphone is on and no sound is coming from it. Try again.")
        }
        // A new clock, so that the time shown is the time that was recorded.
        clock = ListenClock(startedAt: Date(), limit: self.limit.seconds)
        state = .listening
        // Felt and not heard. This is meant for rooms where a sound would be noticed.
        WKInterfaceDevice.current().play(.start)
        tick()
        publish()
        // Asked once it is listening, so that the question never stands in its way.
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func stop() { end(.stopped) }

    func pause() {
        guard state == .listening else { return }
        engine.pause()
        #if targetEnvironment(simulator)
        MadeUpSound.isPaused = true
        #endif
        clock?.pause(at: Date())
        state = .paused
        level = 0
        WKInterfaceDevice.current().play(.click)
        publish()
    }

    func resume() {
        guard state == .paused || state == .interrupted else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            // Always opened again. After a call the microphone may have another format,
            // and the old part may be closed, and then nothing would be written.
            guard let id = recording, let clock else { return }
            _ = writer?.close()
            try openMicrophone(id, startedAt: clock.startedAt, after: writer)
            if let interruptedAt {
                gaps.append(ListenNote.Gap(at: writer?.seconds ?? 0, seconds: Date().timeIntervalSince(interruptedAt), reason: "The watch needed the microphone for something else"))
                self.interruptedAt = nil
            }
            self.clock?.resume(at: Date())
            state = .listening
            problem = nil
            WKInterfaceDevice.current().play(.start)
        } catch {
            log.error("could not resume: \(error.localizedDescription, privacy: .public)")
            if state == .paused { problem = "The microphone is in use by something else. Try again in a moment." }
        }
        publish()
    }

    func mark() {
        guard isActive, let time = writer?.seconds else { return }
        marks.append(time)
        WKInterfaceDevice.current().play(.click)
    }

    func addTime() {
        clock?.extend(by: 900)
        hasWarned = false
        WKInterfaceDevice.current().play(.click)
        publish()
    }

    func dismissProblem() { problem = nil }
    func dismissEnding() { lastEnding = nil }

    // MARK: Ending

    private func end(_ ending: ListenNote.Ending) {
        guard let id = recording, let clock else { return }
        let duration = clock.elapsed(at: Date()), written = writer?.close() ?? 0
        guard written > 0 else {
            tidyUp()
            outbox.discardIfEmpty(id)
            return publish()
        }
        let note = ListenNote(id: id, startedAt: clock.startedAt, parts: written, duration: writer?.seconds ?? duration, marks: marks, gaps: gaps, ending: ending)
        tidyUp()
        do { try outbox.finish(note) } catch { problem = "The recording is on this watch, but its details could not be written. It will still reach your iPhone." }
        // A part whose card could not be written is found again now.
        outbox.rescue(active: nil)
        lastEnding = note
        if ending != .stopped, ending != .timer { tell("Scribe stopped listening", ending.words + ". What it heard is safe.") }
        WKInterfaceDevice.current().play(ending == .stopped || ending == .timer ? .stop : .notification)
        log.notice("ended: \(ending.rawValue, privacy: .public), \(written) parts, \(Int(note.duration))s")
        publish()
        WatchDelivery.shared.pump()
    }

    private func tidyUp() {
        ticker?.cancel()
        #if targetEnvironment(simulator)
        MadeUpSound.stop()
        #else
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        #endif
        _ = writer?.close()
        writer = nil
        recording = nil
        clock = nil
        level = 0
        interruptedAt = nil
        sound.reset()
        state = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func fail(_ words: String) {
        problem = words
        WKInterfaceDevice.current().play(.failure)
        publish()
    }

    // MARK: Sound

    /// - Parameter old: the part writer it carries on from, closed. It stays in place if
    ///   this fails, so that the next try carries on from it too.
    private func openMicrophone(_ id: UUID, startedAt: Date, after old: PartWriter?) throws {
        sound.reset()
        #if targetEnvironment(simulator)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        #else
        engine.stop()
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        #endif
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.featureUnsupported) }
        let outbox = outbox
        let writer = PartWriter(format: format, after: old, place: { outbox.openFile(recording: id, index: $0) }, finished: { url, index, start, duration in
            do { try outbox.add(url, recording: id, startedAt: startedAt, index: index, start: start, duration: duration) } catch {
                Logger(subsystem: "com.scribe.mobile.watchkitapp", category: "Listen").error("part \(index) stays open: \(error.localizedDescription, privacy: .public)")
            }
            // Sent as it goes, so that by the end there is little left to wait for.
            Task { @MainActor in WatchDelivery.shared.pump() }
        })
        #if targetEnvironment(simulator)
        // A simulator's microphone is the room its Mac is in, and nobody in that room
        // agreed to be recorded for a test.
        MadeUpSound.play(into: writer, format: format)
        #else
        // Nonisolated on purpose. The tap is called on the audio thread, and a closure
        // that belongs to the main actor would stop the app there.
        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { @Sendable buffer, _ in writer.write(buffer) }
        engine.prepare()
        try engine.start()
        #endif
        self.writer = writer
    }

    private func tick() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            var turns = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, let clock = self.clock else { return }
                self.level = self.state == .listening ? self.writer?.level ?? 0 : 0
                if clock.isOver(at: Date()) { self.end(.timer); return }
                // Never "listening" while nothing is heard, whatever the reason.
                if self.state == .listening, self.sound.hasStopped(written: self.writer?.seconds ?? 0, at: Date()) { self.interrupted(.began) }
                // One tap on the wrist a minute before the end, with time to add more.
                if !self.hasWarned, let left = clock.remaining(at: Date()), left <= 60, clock.limit ?? 0 > 120 {
                    self.hasWarned = true
                    WKInterfaceDevice.current().play(.notification)
                }
                turns += 1
                if turns % 50 == 0, let ending = self.mustEnd() { self.end(ending); return }
                if self.state == .interrupted, turns % 10 == 0 { self.resume() }
            }
        }
    }

    private func mustEnd() -> ListenNote.Ending? {
        if room < Self.roomToGoOn { return .space }
        let device = WKInterfaceDevice.current()
        device.isBatteryMonitoringEnabled = true
        if device.batteryState == .unplugged, device.batteryLevel >= 0, device.batteryLevel <= Self.batteryToGoOn { return .battery }
        return writer?.hasFailed == true ? .space : nil
    }

    private var room: Int64 {
        let folder = URL(fileURLWithPath: NSHomeDirectory())
        return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init) ?? .max
    }

    // MARK: When the system wants the microphone

    private func observe() {
        let centre = NotificationCenter.default
        centre.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            MainActor.assumeIsolated { WatchListener.shared.interrupted(type) }
        }
        centre.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            MainActor.assumeIsolated { WatchListener.shared.routeChanged() }
        }
    }

    private func interrupted(_ type: AVAudioSession.InterruptionType?) {
        switch type {
        case .began where state == .listening || state == .starting:
            clock?.pause(at: Date())
            interruptedAt = Date()
            state = .interrupted
            level = 0
            WKInterfaceDevice.current().play(.notification)
            // With the wrist down the microphone cannot be taken back, and a tap is not
            // felt either. A notification is.
            tell("Scribe stopped hearing", "Something else took the microphone. Open Scribe to go on listening.")
            publish()
        case .ended where state == .interrupted: resume()
        default: break
        }
    }

    /// Headphones came or went. The microphone may have a new format, so the part is
    /// closed and another begun with what is there now.
    private func routeChanged() {
        // Paused or interrupted, it is opened again when it goes on.
        guard state == .listening || state == .starting, let id = recording, let clock else { return }
        _ = writer?.close()
        do { try openMicrophone(id, startedAt: clock.startedAt, after: writer) } catch {
            interruptedAt = Date()
            self.clock?.pause(at: Date())
            state = .interrupted
        }
    }

    private func tell(_ title: String, _ words: String) {
        guard WKApplication.shared().applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        (content.title, content.body, content.sound) = (title, words, .default)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "listen", content: content, trigger: nil))
    }

    // MARK: The watch face

    func publish() {
        ListenFace.write(ListenFace(isListening: state == .listening, isPaused: state == .paused || state == .interrupted,
                                    countsFrom: clock?.countsFrom(at: Date()), endsAt: clock?.remaining(at: Date()).map { Date().addingTimeInterval($0) }, writtenAt: Date()))
        WidgetCenter.shared.reloadAllTimelines()
    }
}

#if targetEnvironment(simulator)
/// Something that rises and falls like a voice, for the simulator.
enum MadeUpSound {
    nonisolated(unsafe) static var isPaused = false
    nonisolated(unsafe) private static var timer: DispatchSourceTimer?

    static func play(into writer: PartWriter, format: AVAudioFormat) {
        stop()
        isPaused = false
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "made-up-sound")), buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        nonisolated(unsafe) var time = 0.0
        nonisolated(unsafe) let sound = buffer
        timer.schedule(deadline: .now() + 0.3, repeating: 0.1)
        timer.setEventHandler {
            guard !isPaused else { return }
            sound.frameLength = 4_800
            for i in 0..<4_800 {
                let t = time + Double(i) / 48_000, swell = max(0, sin(t * 2.1)) * (0.6 + 0.4 * sin(t * 7.3))
                sound.floatChannelData![0][i] = Float(0.16 * swell * (sin(t * 880) + 0.5 * sin(t * 1_760)))
            }
            time += 0.1
            writer.write(sound)
        }
        timer.resume()
        self.timer = timer
    }

    static func stop() { timer?.cancel(); timer = nil }
}
#endif
