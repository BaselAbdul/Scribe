import Foundation
import AVFoundation
import os

public enum MicCaptureError: LocalizedError {
    case permissionDenied
    case engineStartFailed(String)
    case converterUnavailable

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            #if os(macOS)
            return "Microphone access has not been granted "
                 + "(status: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)). "
                 + "Grant it in System Settings > Privacy & Security > Microphone."
            #else
            return "Microphone access has not been granted "
                 + "(status: \(AVAudioApplication.shared.recordPermission.rawValue)). "
                 + "Grant it in Settings > Privacy & Security > Microphone."
            #endif
        case .engineStartFailed(let m):
            return "Could not start the audio engine: \(m)"
        case .converterUnavailable:
            return "Could not build a converter for the microphone's format."
        }
    }
}

/// Microphone capture via `AVAudioEngine`.
///
/// There is no `AVAudioSession` on macOS, so permission goes through
/// `AVCaptureDevice.requestAccess(for: .audio)` and there is no session
/// category to configure. On iOS both are the other way round: the grant is
/// `AVAudioApplication`'s, and the session has to be configured and *active*
/// before the input node has a meaningful format.
public final class MicCapture: @unchecked Sendable {

    public typealias FrameHandler = (UnsafePointer<Float>, Int, Int) -> Void

    private let log = Logger(subsystem: "com.scribe.app", category: "MicCapture")
    private let engine = AVAudioEngine()
    private var outputFormat = AudioFormats.mono
    /// A `FrameHandler` is not `Sendable` — it closes over recorders and mixers
    /// that are each independently thread-safe rather than value types — so the
    /// lock cannot hold one directly. The unchecked conformance records where
    /// the safety actually comes from: the lock, not the type.
    private struct HandlerBox: @unchecked Sendable {
        let handler: FrameHandler?
    }

    /// Read on the audio thread and written by whoever redirects the capture, so
    /// it cannot be a plain `var`: swapping a closure reference is a retain and
    /// a release, and a tap reading it mid-swap would see a torn pointer. The
    /// lock is uncontended except for the single instant of a handover, and the
    /// cost of losing that race is a crash rather than a glitch.
    private let handlerLock = OSAllocatedUnfairLock(initialState: HandlerBox(handler: nil))
    private var running = false
    /// Start, stop and opening again come from different threads.
    private let lifecycle = NSLock()

    #if os(macOS)
    private var wantedDevice: String?
    private var observer: (any NSObjectProtocol)?
    private let reopening = DispatchQueue(label: "com.scribe.microphone-reopening", qos: .userInitiated)
    /// The microphone stopped by itself and could not be opened again at once. It goes on trying,
    /// until somebody stops this capture.
    public var onLost: (@Sendable () -> Void)?
    #endif

    public private(set) var channelCount: Int = 1
    public private(set) var callbackCount: Int = 0

    public init() {}

    deinit { stop() }

    #if os(macOS)
    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    public static var isAuthorized: Bool { PlayedSound.microphone != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    #else
    /// `requestRecordPermission(completionHandler:)` is the only form iOS
    /// offers; there is no async overload, so it is bridged here rather than
    /// at every call site.
    public static func requestAccess() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined:
            return await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default: return false
        }
    }

    public static var isAuthorized: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }
    #endif

    #if os(macOS)
    /// What takes the place of the system's own microphone, in the recording tests that run with
    /// nobody there. A test that lost its microphone must not go on with the real one in the room.
    static let standIn = PlayedSound.launchArgument("--stand-in-microphone")

    /// The device to open: the one that was chosen while it is there, and the system's otherwise.
    private func deviceToOpen() throws -> AudioObjectID? {
        if let wantedDevice, Self.standIn == nil || wantedDevice.hasPrefix("com.scribe.test."),
           let device = AudioDevices.device(withUID: wantedDevice) { return device }
        guard let standIn = Self.standIn else { return nil }
        guard let device = AudioDevices.device(withUID: standIn) else { throw MicCaptureError.engineStartFailed("the stand-in microphone is gone") }
        return device
    }
    #endif

    public func start(deviceUID: String? = nil, handler: @escaping FrameHandler) throws {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        guard !running else { return }
        guard Self.isAuthorized else { throw MicCaptureError.permissionDenied }

        let box = HandlerBox(handler: handler)
        handlerLock.withLock { $0 = box }

        #if os(iOS)
        // Order is load-bearing. Before the session is configured and active,
        // `inputNode.outputFormat(forBus: 0)` reports whatever the last route
        // left behind — commonly 0 Hz / 0 channels, which the guard below
        // rejects, and occasionally a plausible-looking format that does not
        // match the hardware, which would silently install a tap at the wrong
        // sample rate. Activating first makes the reported format the real one.
        do {
            try AudioSessionController.activateForRecording()
        } catch {
            throw MicCaptureError.engineStartFailed(
                "the audio session would not activate: \(error.localizedDescription)")
        }
        #endif

        #if os(macOS) || targetEnvironment(simulator)
        if let played = PlayedSound.microphone {
            played.start { [weak self] in self?.process($0, nil) }
            running = true
            return
        }
        #endif

        #if os(macOS)
        wantedDevice = deviceUID
        if let device = try deviceToOpen() { try select(device) }
        #else
        _ = deviceUID
        #endif

        #if os(macOS)
        // The system stops the engine by itself when the device under it changes its shape: a
        // headset going into call mode, or a microphone that was chosen by hand, some hundredths
        // of a second after the start. Nobody who did not listen for this would ever know. The
        // recording went on, with nothing of the microphone in it.
        //
        // Listening begins before the start, because the notice may come during it. It then waits
        // for the lock.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.reopening.async { [weak self] in self?.reopen(attempt: 0) }
        }
        #endif

        do {
            try open()
        } catch {
            stopListening()
            throw error
        }
        running = true
    }

    private func stopListening() {
        #if os(macOS)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        #endif
    }

    #if os(macOS)
    /// Points the engine at one device.
    ///
    /// This must happen before the format is read, because the format follows the device. Note
    /// this is the *input* node of a plain engine; it works. The documented trap is different: you
    /// cannot point this at a tap-bearing aggregate device, because the property set returns
    /// noErr while the engine keeps reading the default input. That is why system audio has its
    /// own IOProc path.
    ///
    /// macOS only: `kAudioOutputUnitProperty_CurrentDevice` is a HAL property and there is no iOS
    /// equivalent. Route selection there is the user's, through Control Centre and
    /// `AVAudioSession`, and an app that tried to override it would be fighting the OS.
    private func select(_ device: AudioObjectID) throws {
        guard let unit = engine.inputNode.audioUnit else { return }
        var id = device
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        let name = AudioDevices.uid(of: device) ?? "\(device)"
        guard status == noErr, Self.standIn == nil || currentDevice == device else {
            log.error("could not select input device \(name): \(status)")
            // With the real thing, whatever the engine has is better than no recording.
            if Self.standIn != nil { throw MicCaptureError.engineStartFailed("the stand-in microphone did not open") }
            return
        }
        log.info("input device set to \(name)")
    }

    private var currentDevice: AudioObjectID? {
        guard let unit = engine.inputNode.audioUnit else { return nil }
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size) == noErr else { return nil }
        return id
    }

    /// Opens the microphone again after the system stopped the engine.
    private func reopen(attempt: Int) {
        lifecycle.lock()
        // Stopped by us in the meantime, or still running: a notice that changed nothing.
        guard running, !engine.isRunning else { return lifecycle.unlock() }
        var failure: String?
        do {
            engine.inputNode.removeTap(onBus: 0)
            // The chosen one may have been unplugged. Another microphone is better than none.
            if let device = try deviceToOpen() ?? AudioDevices.defaultInputDeviceID(), device != currentDevice { try select(device) }
            try open()
            log.notice("the microphone was opened again after the system had stopped it")
        } catch {
            failure = error.localizedDescription
        }
        lifecycle.unlock()

        guard let failure else { return }
        log.error("could not open the microphone again: \(failure, privacy: .public)")
        // A device needs a moment to settle, so the first failures mean nothing yet.
        if attempt == 2 { onLost?() }
        reopening.asyncAfter(deadline: .now() + min(5, 0.25 * pow(2, Double(attempt)))) { [weak self] in
            self?.reopen(attempt: attempt + 1)
        }
    }
    #endif

    /// Reads the shape the device has now, and starts.
    private func open() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw MicCaptureError.engineStartFailed(
                "input device reported an empty format (\(inputFormat))")
        }
        log.info("mic input format: \(inputFormat.sampleRate) Hz, \(inputFormat.channelCount) ch")

        // Collapse to mono at the canonical rate. Meeting microphones are mono
        // in practice and it halves the bytes written for the mic track.
        outputFormat = AudioFormats.mono
        channelCount = 1

        let needsConversion = inputFormat.sampleRate != outputFormat.sampleRate
            || inputFormat.channelCount != outputFormat.channelCount
            || inputFormat.commonFormat != outputFormat.commonFormat

        let converter: AVAudioConverter?
        if needsConversion {
            guard let c = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                throw MicCaptureError.converterUnavailable
            }
            // Kept by the tap and not by this object. Opening again makes a new one, and a last
            // buffer may still be on its way through the old.
            converter = c
        } else {
            converter = nil
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.process(buffer, converter)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw MicCaptureError.engineStartFailed(error.localizedDescription)
        }
    }

    /// Re-points a *running* capture at a different handler, without touching
    /// the audio session, the engine or the tap.
    ///
    /// This is what makes armed standby work on iOS. Beginning a recording
    /// normally means activating a session and starting an engine, and iOS
    /// refuses both to a backgrounded app — verified on device, not assumed. A
    /// capture that is already running has already cleared that gate, so a
    /// recording started from the wrist becomes a handler swap rather than an
    /// activation, and nothing about the app's state can make a swap fail.
    ///
    /// Returns false if the capture is not running, in which case the caller
    /// still has to start one and must not report success.
    @discardableResult
    public func redirect(to handler: @escaping FrameHandler) -> Bool {
        guard running else { return false }
        let box = HandlerBox(handler: handler)
        handlerLock.withLock { $0 = box }
        return true
    }

    private func process(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter?) {
        callbackCount &+= 1
        guard let handler = handlerLock.withLock({ $0 }).handler else { return }

        let outBuffer: AVAudioPCMBuffer
        if let converter {
            let ratio = outputFormat.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
            guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
            // The input block is typed `@Sendable`, but the converter pulls
            // from it synchronously on this thread and does not retain it, so
            // nothing here escapes the call. Opting out beats a lock on a
            // realtime callback that must not block.
            nonisolated(unsafe) let source = buffer
            nonisolated(unsafe) var supplied = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return source
            }
            if error != nil || out.frameLength == 0 { return }
            outBuffer = out
        } else {
            outBuffer = buffer
        }

        guard let channelData = outBuffer.floatChannelData else { return }
        let frames = Int(outBuffer.frameLength)
        // Mono output, so channel 0 is already the interleaved representation.
        handler(channelData[0], frames, 1)
    }

    public func stop() {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        guard running else { return }
        running = false
        stopListening()
        #if os(macOS) || targetEnvironment(simulator)
        if let played = PlayedSound.microphone { return played.stop() }
        #endif
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let cleared = HandlerBox(handler: nil)
        handlerLock.withLock { $0 = cleared }
    }
}
