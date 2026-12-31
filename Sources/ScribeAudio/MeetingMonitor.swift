import CoreAudio
import Foundation
import OSLog
import ScribeCore

#if os(macOS)

/// Notices when a conferencing app opens the microphone.
///
/// The expensive failure for a recorder is not a bad transcript, it is an empty
/// folder — the meeting that was never recorded because nobody pressed the
/// button. This watches for the moment that matters and says something.
///
/// **No polling and no tap.** The input device publishes whether anything at
/// all is using it, and that property is observable, so this is one listener
/// block that sits idle until the HAL fires it. Nothing is sampled on a timer,
/// no process tap is created, and the orange microphone indicator stays off —
/// Scribe is reading a property about somebody else's microphone use, not
/// opening one of its own. That distinction is the whole reason this approach
/// is acceptable to leave running.
///
/// **Why the device and not the process.** The obvious design is a listener on
/// each process object's `kAudioProcessPropertyIsRunningInput`, and it does not
/// work. `AudioObjectAddPropertyListenerBlock` returns `noErr` for that
/// property, `AudioObjectHasProperty` says it exists, and reading it gives the
/// right answer — but the HAL never delivers a change notification for it. That
/// was measured here: with listeners installed on all 34 process objects, Chrome
/// opening and closing the microphone produced zero callbacks while a 0.5-second
/// poll alongside saw both transitions. A version of this file built on that
/// property looked completely correct and detected nothing at all.
///
/// `kAudioDevicePropertyDeviceIsRunningSomewhere` on the input device does
/// deliver, once per transition, and by the time it arrives the process list
/// already names the process that caused it. So: one listener asks "is anyone
/// recording?", and the process list answers "who".
///
/// **What it cannot see.** Holding the microphone is not the same as being in a
/// meeting. A browser opening the microphone to test a headset looks identical
/// to a browser joining Google Meet. That is why the default response is to ask
/// rather than to record, and why the app list is the user's to edit.
///
/// This is macOS-only, and there is no iOS equivalent to write later: the
/// platform does not expose what other apps are doing with the microphone and
/// there is no background process that could watch if it did. The iOS
/// counterpart to this feature is calendar-driven.
@MainActor
public final class MeetingMonitor {

    /// A watched app has taken the microphone.
    public typealias CallHandler = @MainActor (MeetingCall) -> Void

    private let log = Logger(subsystem: "com.scribe.audio", category: "meeting-monitor")
    private var handler: CallHandler?

    /// The one listener that matters, on whichever device is currently the
    /// default input, plus the object it was installed on so it can be taken
    /// off again when the default changes.
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var watchedDevice: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    /// Fires when the user switches input device mid-session — a headset being
    /// plugged in during a call is exactly when this must not go deaf.
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?

    /// Bundle identifiers already announced for the current burst of microphone
    /// use, so the several callbacks the HAL sends around one transition become
    /// one call. Cleared when the device goes quiet.
    private var announced: Set<String> = []

    public private(set) var isWatching = false

    public init() {}

    /// Starts watching. Safe to call when already watching.
    public func start(onCall handler: @escaping CallHandler) {
        guard !isWatching else { return }
        self.handler = handler
        isWatching = true
        installDefaultDeviceListener()
        watchCurrentInputDevice()
        // Anything already holding the microphone when Scribe starts is a call
        // the user is plainly already in, so it seeds the set rather than
        // prompting about it.
        announced = Set(Self.processesUsingMicrophone())
        log.notice("""
            meeting monitor watching input device \(self.watchedDevice, privacy: .public); \
            already using the microphone: \(self.announced.sorted().joined(separator: ", "), privacy: .public)
            """)
    }

    /// Stops watching and removes every listener.
    ///
    /// Called when the setting is turned off and on quit. A listener block left
    /// installed keeps a closure alive that captures this object, which on a
    /// long-running menu bar app is the difference between idle and slowly
    /// growing.
    public func stop() {
        guard isWatching else { return }
        removeDeviceListener()
        removeDefaultDeviceListener()
        announced.removeAll()
        handler = nil
        isWatching = false
        log.notice("meeting monitor stopped")
    }

    deinit {
        // Listener blocks hold a reference to self; if this ever runs while
        // watching, the blocks are already gone with it. Nothing to do but say
        // so, because arriving here while watching would mean stop() was missed.
        if isWatching {
            Logger(subsystem: "com.scribe.audio", category: "meeting-monitor")
                .error("meeting monitor deallocated while still watching")
        }
    }

    // MARK: Listening

    private func installDefaultDeviceListener() {
        var address = Self.defaultInputAddress
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.watchCurrentInputDevice() }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
        if status == noErr {
            defaultDeviceListener = block
        } else {
            log.error("could not watch the default input device: \(status, privacy: .public)")
        }
    }

    private func removeDefaultDeviceListener() {
        guard let defaultDeviceListener else { return }
        var address = Self.defaultInputAddress
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address,
            DispatchQueue.main, defaultDeviceListener)
        self.defaultDeviceListener = nil
    }

    /// Points the running listener at whichever device is the default input now.
    private func watchCurrentInputDevice() {
        let device = Self.defaultInputDevice()
        guard device != watchedDevice else { return }
        removeDeviceListener()
        guard device != AudioObjectID(kAudioObjectUnknown) else {
            log.notice("no default input device to watch")
            return
        }
        var address = Self.runningSomewhereAddress
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.inputActivityChanged() }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            device, &address, DispatchQueue.main, block)
        if status == noErr {
            deviceListener = block
            watchedDevice = device
            log.debug("watching input device \(device, privacy: .public)")
        } else {
            log.error("""
                could not watch device \(device, privacy: .public) for input \
                activity: \(status, privacy: .public)
                """)
        }
    }

    private func removeDeviceListener() {
        guard let deviceListener, watchedDevice != AudioObjectID(kAudioObjectUnknown) else { return }
        var address = Self.runningSomewhereAddress
        AudioObjectRemovePropertyListenerBlock(
            watchedDevice, &address, DispatchQueue.main, deviceListener)
        self.deviceListener = nil
        watchedDevice = AudioObjectID(kAudioObjectUnknown)
    }

    /// Something started or stopped using the input device. Find out who.
    private func inputActivityChanged() {
        let holders = Set(Self.processesUsingMicrophone())
        guard !holders.isEmpty else {
            // The microphone is free again, so the next app to take it is a new
            // call rather than a repeat of this one.
            if !announced.isEmpty {
                log.debug("microphone released")
                announced.removeAll()
            }
            return
        }
        for bundleIdentifier in holders.subtracting(announced).sorted() {
            announced.insert(bundleIdentifier)
            log.notice("microphone opened by \(bundleIdentifier, privacy: .public)")
            handler?(MeetingCall(bundleIdentifier: bundleIdentifier, startedAt: Date()))
        }
        // Drop anything that has let go, so leaving and rejoining a call within
        // one session is noticed. The prompt policy, not this, decides whether
        // that deserves another prompt.
        announced.formIntersection(holders)
    }

    // MARK: Core Audio

    private static var defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    private static var runningSomewhereAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    private static var processListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    private static var runningInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyIsRunningInput,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    public static func defaultInputDevice() -> AudioObjectID {
        var address = defaultInputAddress
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &address, 0, nil, &size, &device) == noErr
        else { return AudioObjectID(kAudioObjectUnknown) }
        return device
    }

    /// Every process the HAL currently knows about.
    public static func audioProcessObjects() -> [AudioObjectID] {
        var address = processListAddress
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0
        else { return [] }
        var objects = [AudioObjectID](repeating: 0,
                                      count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &objects) == noErr
        else { return [] }
        return objects
    }

    /// Readable and correct — just not observable. See the note at the top.
    public static func isRunningInput(_ object: AudioObjectID) -> Bool {
        var address = runningInputAddress
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
        else { return false }
        return value != 0
    }

    public static func bundleIdentifier(_ object: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: CFString? = nil
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        let identifier = value as String
        return identifier.isEmpty ? nil : identifier
    }

    /// Bundle identifiers currently holding the microphone.
    ///
    /// Read on demand — when the device says activity changed, and by the
    /// settings pane so a user adding an app to the list can see what is
    /// actually running rather than having to know its bundle identifier.
    public static func processesUsingMicrophone() -> [String] {
        Array(Set(audioProcessObjects()
            .filter { isRunningInput($0) }
            .compactMap { bundleIdentifier($0) }))
            .sorted()
    }
}

#else

/// The same shape, doing nothing, everywhere that is not macOS.
///
/// Not a stub that will be filled in later: there is nothing to fill it with.
/// iOS does not publish what other apps are doing with the microphone, and even
/// if it did there is no background process Scribe could keep alive to watch.
/// The Core Audio HAL this is built on — process objects, device property
/// listeners — is macOS-only, which is why the implementation above does not
/// compile here at all.
///
/// It exists so `RecordingEngine` is one type on both platforms rather than two
/// with a seam down the middle. `MeetingDetection.isAppDetectionSupported` is
/// what the interface should ask; the iOS settings screen uses it to say
/// plainly that this is a Mac feature and to point at the calendar instead,
/// which is the honest counterpart on a phone.
@MainActor
public final class MeetingMonitor {

    public typealias CallHandler = @MainActor (MeetingCall) -> Void

    public private(set) var isWatching = false

    public init() {}

    /// Accepts the handler and never calls it.
    public func start(onCall handler: @escaping CallHandler) {
        Logger(subsystem: "com.scribe.audio", category: "meeting-monitor")
            .debug("meeting detection is macOS-only; nothing to watch here")
    }

    public func stop() {}

    /// Always empty: the platform does not expose this.
    public static func processesUsingMicrophone() -> [String] { [] }
}

#endif
