// macOS only, in full. A process tap is a Core Audio HAL object, and iOS has
// no HAL: no AudioHardwareCreateProcessTap, no aggregate devices, no
// AudioObjectID. This is not a gap in the port, it is the sandbox — no iOS
// app of any kind can record another app's audio. The iOS build records the
// microphone only and says so in the interface rather than shipping a control
// that can never work.
#if os(macOS)

import Foundation
import CoreAudio
import AVFoundation
import os

public enum SystemAudioTapError: LocalizedError {
    case noDefaultOutputDevice
    case tapCreationFailed(OSStatus)
    case tapUIDUnavailable(OSStatus)
    case tapFormatUnavailable(OSStatus)
    case aggregateCreationFailed(OSStatus)
    case ioProcCreationFailed(OSStatus)
    case deviceStartFailed(OSStatus)
    case unsupportedTapFormat(AudioStreamBasicDescription)
    case unsupportedRate(Double)

    public var errorDescription: String? {
        switch self {
        case .noDefaultOutputDevice:
            return "No default audio output device was found."
        case .tapCreationFailed(let s):
            return "Could not create the system audio tap (OSStatus \(s)). "
                 + "If this is -4 or the callback never fires, the app most likely lacks "
                 + "System Audio Recording permission, or was launched directly instead of via LaunchServices."
        case .tapUIDUnavailable(let s):
            return "Could not read the tap's UID (OSStatus \(s))."
        case .tapFormatUnavailable(let s):
            return "Could not read the tap's stream format (OSStatus \(s))."
        case .aggregateCreationFailed(let s):
            return "Could not create the private aggregate device (OSStatus \(s))."
        case .ioProcCreationFailed(let s):
            return "Could not install the IOProc on the aggregate device (OSStatus \(s))."
        case .deviceStartFailed(let s):
            return "Could not start the aggregate device (OSStatus \(s))."
        case .unsupportedRate(let rate):
            return "Could not convert the call's audio from \(Int(rate)) Hz."
        case .unsupportedTapFormat(let f):
            return "The tap delivered an unsupported format (\(f.mFormatID), \(f.mBitsPerChannel) bits)."
        }
    }
}

/// Captures everything the system is playing, using a Core Audio process tap
/// fronted by a private aggregate device.
///
/// The ordering here is load-bearing and was arrived at the hard way:
///
///  1. Build a `CATapDescription` and create the tap. The first call is what
///     surfaces the `NSAudioCaptureUsageDescription` prompt, and it only does
///     so for a properly signed binary launched through LaunchServices.
///  2. Read the tap's stream format before anything else needs it.
///  3. Create a *private* aggregate device whose main sub-device is the current
///     output device, with the tap attached and `TapAutoStart` enabled.
///  4. Install the IOProc **directly on the aggregate device**. Routing this
///     through `AVAudioEngine` does not work: setting
///     `kAudioOutputUnitProperty_CurrentDevice` returns `noErr` but the engine
///     keeps reading the default input device.
///
/// Teardown must run in the reverse order (stop, destroy IOProc, destroy
/// aggregate, destroy tap) or the tap leaks and later runs fail.
public final class SystemAudioTap: @unchecked Sendable {

    public typealias FrameHandler = (UnsafePointer<Float>, Int, Int) -> Void

    private let log = Logger(subsystem: "com.scribe.app", category: "SystemAudioTap")
    private let ioQueue = DispatchQueue(label: "com.scribe.systemtap.io", qos: .userInitiated)
    /// Where device changes are handled, and deliberately not `ioQueue`.
    ///
    /// Core Audio waits for `ioQueue` when capture is stopped. A handler running
    /// there and waiting for `stateLock`, while whoever holds that lock is stopping
    /// capture, is a deadlock, and a headset leaving call mode as a meeting ends
    /// is exactly when both happen at once.
    private let deviceQueue = DispatchQueue(label: "com.scribe.systemtap.device", qos: .userInitiated)
    private let stateLock = OSAllocatedUnfairLock()

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var tapUUID = UUID()
    private var running = false
    private var deviceListenerBlock: AudioObjectPropertyListenerBlock?
    /// The output device whose rate is being watched, and the rate it had when the
    /// stack was built around it.
    private var watchedDevice: (id: AudioObjectID, rate: Double, block: AudioObjectPropertyListenerBlock)?

    /// Replaced whenever the stack is built, and otherwise touched only on `ioQueue`.
    private var resampler: CallAudioResampler?

    /// Receives interleaved Float32 frames: (pointer, frameCount, channelCount).
    private var handler: FrameHandler?

    public private(set) var channelCount: Int = 2
    /// What the output device was running at when capture was last built.
    public private(set) var sampleRate: Double = AudioFormats.sampleRate

    /// Incremented on every IOProc invocation. A tap that creates successfully
    /// but leaves this at zero is the signature of a silent TCC denial, so the
    /// engine surfaces it rather than recording nothing.
    public private(set) var callbackCount: Int = 0

    /// How many times the whole stack has been torn down and rebuilt around a
    /// new output device. Surfaced so the verification can assert that
    /// plugging in headphones mid-recording actually did rebuild the aggregate
    /// device, rather than that the recording merely did not crash.
    public private(set) var rebuildCount: Int = 0

    public init() {}

    deinit { try? stop() }

    // MARK: - Property helpers

    private static func defaultOutputDeviceID() throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != AudioObjectID(kAudioObjectUnknown) else {
            throw SystemAudioTapError.noDefaultOutputDevice
        }
        return deviceID
    }

    private static func deviceUID(_ deviceID: AudioObjectID) throws -> String {
        guard let uid = AudioDevices.copyStringProperty(deviceID,
                                                        kAudioDevicePropertyDeviceUID) else {
            throw SystemAudioTapError.noDefaultOutputDevice
        }
        return uid
    }

    private static func tapStreamDescription(_ tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr else { throw SystemAudioTapError.tapFormatUnavailable(status) }
        return asbd
    }

    // MARK: - Lifecycle

    public func start(handler: @escaping FrameHandler) throws {
        try stateLock.withLockUnchecked {
            guard !running else { return }
            self.handler = handler
            try startLocked()
            running = true
        }
        installDefaultDeviceListener()
    }

    /// Nothing, except in the recording tests that run with nobody there: what the stand-in
    /// microphone is given to hear is played by a process, and is not part of the call.
    private static func unheard() -> [AudioObjectID] {
        guard var process = PlayedSound.launchArgument("--not-the-call").flatMap(pid_t.init) else { return [] }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var object = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &process, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? [object] : []
    }

    private func startLocked() throws {
        if let played = PlayedSound.call {
            channelCount = Int(played.format.channelCount)
            sampleRate = played.format.sampleRate
            resampler = try CallAudioResampler(rate: sampleRate, channels: channelCount)
            played.start { [weak self] in self?.handleInput($0.audioBufferList, at: mach_absolute_time()) }
            return
        }

        // 1. Describe a global tap that excludes nothing, left unmuted so the
        //    user still hears the meeting they are recording.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.unheard())
        tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "Scribe System Audio Tap"
        description.muteBehavior = .unmuted
        description.isPrivate = true

        // 2. Create the tap. This is the call that triggers the TCC prompt.
        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
            throw SystemAudioTapError.tapCreationFailed(tapStatus)
        }
        tapID = newTapID

        // 3. Read the delivered format.
        let asbd = try Self.tapStreamDescription(tapID)
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32 else {
            throw SystemAudioTapError.unsupportedTapFormat(asbd)
        }
        channelCount = Int(asbd.mChannelsPerFrame)
        log.info("tap format: \(asbd.mSampleRate) Hz, \(self.channelCount) ch")

        // 4. Private aggregate device with the current output as main sub-device.
        let outputDeviceID = try Self.defaultOutputDeviceID()
        let outputUID = try Self.deviceUID(outputDeviceID)

        let aggregateUID = "com.scribe.app.tap.\(UUID().uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Scribe System Audio",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]

        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary, &newAggregateID)
        guard aggStatus == noErr, newAggregateID != AudioObjectID(kAudioObjectUnknown) else {
            throw SystemAudioTapError.aggregateCreationFailed(aggStatus)
        }
        aggregateID = newAggregateID

        // The IOProc is called at the aggregate's rate, which is its main
        // sub-device's, and that is not always the rate the tap says it has. A
        // headset already in call mode is the case that matters.
        let delivered = Self.nominalSampleRate(newAggregateID) ?? asbd.mSampleRate
        sampleRate = delivered
        resampler = try CallAudioResampler(rate: delivered, channels: channelCount)
        log.info("call audio arrives at \(delivered) Hz")

        // 5. IOProc directly on the aggregate device.
        var newProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(
            &newProcID, aggregateID, ioQueue
        ) { [weak self] now, inInputData, _, _, _ in
            self?.handleInput(inInputData, at: now.pointee.mHostTime)
        }
        guard procStatus == noErr, let newProcID else {
            throw SystemAudioTapError.ioProcCreationFailed(procStatus)
        }
        procID = newProcID

        let startStatus = AudioDeviceStart(aggregateID, procID)
        guard startStatus == noErr else {
            throw SystemAudioTapError.deviceStartFailed(startStatus)
        }

        registerLiveObjects()
        watchRate(of: outputDeviceID)
    }

    private func handleInput(_ bufferList: UnsafePointer<AudioBufferList>, at hostTime: UInt64) {
        callbackCount &+= 1
        guard handler != nil else { return }

        let abl = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: bufferList))
        guard abl.count > 0 else { return }

        if abl.count == 1 {
            // Interleaved (or genuinely mono): hand the samples straight over.
            let buf = abl[0]
            guard let data = buf.mData else { return }
            let channels = Int(buf.mNumberChannels)
            let frames = Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * max(channels, 1))
            data.withMemoryRebound(to: Float.self, capacity: frames * channels) { ptr in
                deliver(ptr, frames: frames, channels: channels, at: hostTime)
            }
        } else {
            // Non-interleaved: interleave into a scratch buffer so downstream
            // only ever deals with one layout.
            let channels = abl.count
            let frames = Int(abl[0].mDataByteSize) / MemoryLayout<Float>.size
            guard frames > 0 else { return }
            var scratch = [Float](repeating: 0, count: frames * channels)
            for ch in 0..<channels {
                guard let data = abl[ch].mData else { continue }
                let src = data.assumingMemoryBound(to: Float.self)
                for f in 0..<frames { scratch[f * channels + ch] = src[f] }
            }
            scratch.withUnsafeBufferPointer { ptr in
                deliver(ptr.baseAddress!, frames: frames, channels: channels, at: hostTime)
            }
        }
    }

    /// Hands interleaved Float32 frames to the consumer at 48 kHz.
    private func deliver(_ samples: UnsafePointer<Float>, frames: Int, channels: Int, at hostTime: UInt64) {
        guard let handler else { return }
        // The tap says how many channels it has before any audio arrives. What
        // arrives is the authority.
        if resampler?.channels != channels {
            resampler = try? CallAudioResampler(rate: resampler?.rate ?? sampleRate, channels: channels)
        }
        guard let resampler else {
            handler(samples, frames, channels)
            return
        }
        let corrections = resampler.corrections
        let time = hostTime == 0 ? nil : Double(AudioConvertHostTimeToNanos(hostTime)) / 1e9
        resampler.process(samples, frames: frames, at: time) { handler($0, $1, channels) }
        if resampler.corrections != corrections {
            log.error("call audio was arriving at \(resampler.rate) Hz unannounced; corrected")
        }
    }

    public func stop() throws {
        stateLock.withLockUnchecked {
            guard running else { return }
            running = false
            stopLocked()
        }
        removeDefaultDeviceListener()
    }

    /// Reverse of setup: stop the device, remove the IOProc, destroy the
    /// aggregate, then destroy the tap. Skipping any step leaks a HAL object
    /// that survives the process and interferes with the next run.
    private func stopLocked() {
        if let played = PlayedSound.call { return played.stop() }
        stopWatchingRate()
        if aggregateID != AudioObjectID(kAudioObjectUnknown), let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil

        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }

        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }

        unregisterLiveObjects()
    }

    // MARK: - Output device changes

    /// The aggregate device pins a specific output device, so switching to
    /// headphones mid-meeting silently stops delivering audio unless the whole
    /// stack is rebuilt around the new default.
    private func installDefaultDeviceListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.rebuildForNewOutputDevice()
        }
        deviceListenerBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, deviceQueue, block)
    }

    private func removeDefaultDeviceListener() {
        guard let block = deviceListenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, deviceQueue, block)
        deviceListenerBlock = nil
    }

    /// Watches the current output device for a change of rate.
    ///
    /// The listener above fires for a *different* device. A Bluetooth headset
    /// switching to call mode stays the same device and changes only its rate.
    private func watchRate(of device: AudioObjectID) {
        guard let rate = Self.nominalSampleRate(device) else { return }
        var address = Self.nominalRateAddress
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, let now = Self.nominalSampleRate(device) else { return }
            let before = self.stateLock.withLockUnchecked {
                self.watchedDevice.flatMap { $0.id == device ? $0.rate : nil }
            }
            // Compared rather than assumed. Building the aggregate makes some
            // devices announce their rate again, and rebuilding for that would
            // make them announce it again.
            guard let before, before != now else { return }
            self.rebuild(reason: "output device went from \(before) Hz to \(now) Hz")
        }
        watchedDevice = (device, rate, block)
        AudioObjectAddPropertyListenerBlock(device, &address, deviceQueue, block)
    }

    private func stopWatchingRate() {
        guard let watched = watchedDevice else { return }
        var address = Self.nominalRateAddress
        AudioObjectRemovePropertyListenerBlock(watched.id, &address, deviceQueue, watched.block)
        watchedDevice = nil
    }

    private static var nominalRateAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func nominalSampleRate(_ device: AudioObjectID) -> Double? {
        var address = nominalRateAddress
        var rate = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr,
              rate > 0 else { return nil }
        return rate
    }

    private func rebuildForNewOutputDevice() {
        rebuild(reason: "default output device changed")
    }

    /// Tears the whole stack down and builds it again around the current
    /// default output device.
    ///
    /// Public because the output-device listener is not the only thing that
    /// invalidates an aggregate device: waking from sleep can leave the
    /// aggregate present but silent, with the IOProc never firing again, and
    /// the engine has to be able to force a rebuild from `didWake`.
    ///
    /// Returns false when the rebuild failed, in which case the tap is left
    /// stopped rather than half-built.
    @discardableResult
    public func rebuild(reason: String = "requested") -> Bool {
        stateLock.withLockUnchecked {
            guard running else { return false }
            log.info("rebuilding tap: \(reason)")
            let callbacksBefore = callbackCount
            stopLocked()
            do {
                try startLocked()
                // Preserved across the rebuild so the engine's
                // "tap delivered nothing" check keeps its history rather than
                // reading a fresh zero as a permission failure.
                callbackCount = callbacksBefore
                rebuildCount += 1
                return true
            } catch {
                log.error("failed to rebuild tap: \(error.localizedDescription)")
                running = false
                return false
            }
        }
    }

    // MARK: - Abnormal termination

    /// Aggregate devices and taps created by this process, so a termination
    /// path that never reaches `deinit` can still destroy them.
    ///
    /// Core Audio objects live in `coreaudiod`, not in this process, so a
    /// leaked aggregate device survives the app that made it. `deinit` covers
    /// a normal release and `stop()` covers a normal stop; this covers the
    /// signal handlers in `ProcessTeardown`.
    private static let liveObjects = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: (AudioObjectID, AudioObjectID)]())

    private func registerLiveObjects() {
        Self.liveObjects.withLock { $0[ObjectIdentifier(self)] = (aggregateID, tapID) }
    }

    private func unregisterLiveObjects() {
        Self.liveObjects.withLock { $0[ObjectIdentifier(self)] = nil }
    }

    /// Destroys every aggregate device and tap this process still holds.
    /// Returns how many objects were destroyed. Idempotent.
    @discardableResult
    public static func destroyRegisteredObjects() -> Int {
        let objects = liveObjects.withLock { state -> [(AudioObjectID, AudioObjectID)] in
            let all = Array(state.values)
            state.removeAll()
            return all
        }
        var destroyed = 0
        for (aggregate, tap) in objects {
            if aggregate != AudioObjectID(kAudioObjectUnknown) {
                AudioHardwareDestroyAggregateDevice(aggregate)
                destroyed += 1
            }
            if tap != AudioObjectID(kAudioObjectUnknown) {
                AudioHardwareDestroyProcessTap(tap)
                destroyed += 1
            }
        }
        return destroyed
    }
}

#endif
