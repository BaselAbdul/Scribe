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
    private var converter: AVAudioConverter?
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

    public static var isAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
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

    public func start(deviceUID: String? = nil, handler: @escaping FrameHandler) throws {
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

        let input = engine.inputNode

        #if os(macOS)
        // Selecting the input device must happen before the format is read,
        // because the format follows the device. Note this is the *input* node
        // of a plain engine; it works. The documented trap is different — you
        // cannot point this at a tap-bearing aggregate device, because the
        // property set returns noErr while the engine keeps reading the
        // default input. That is why system audio has its own IOProc path.
        //
        // macOS only: `kAudioOutputUnitProperty_CurrentDevice` is a HAL
        // property and there is no iOS equivalent. Route selection there is
        // the user's, through Control Centre and `AVAudioSession`, and an app
        // that tried to override it would be fighting the OS.
        if let deviceUID, let deviceID = AudioDevices.device(withUID: deviceUID),
           let unit = input.audioUnit {
            var id = deviceID
            let status = AudioUnitSetProperty(unit,
                                              kAudioOutputUnitProperty_CurrentDevice,
                                              kAudioUnitScope_Global, 0,
                                              &id,
                                              UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr {
                log.error("could not select input device \(deviceUID): \(status)")
            } else {
                log.info("input device set to \(deviceUID)")
            }
        }
        #else
        _ = deviceUID
        #endif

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

        if needsConversion {
            guard let c = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                throw MicCaptureError.converterUnavailable
            }
            converter = c
        } else {
            converter = nil
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw MicCaptureError.engineStartFailed(error.localizedDescription)
        }
        running = true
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

    private func process(_ buffer: AVAudioPCMBuffer) {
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
        guard running else { return }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        let cleared = HandlerBox(handler: nil)
        handlerLock.withLock { $0 = cleared }
    }
}
