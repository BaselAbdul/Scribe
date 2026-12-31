// macOS only, in full. Every symbol here is Core Audio HAL — AudioObjectID,
// kAudioHardwarePropertyDevices, device UIDs — and none of it exists on iOS,
// where route selection belongs to AVAudioSession and the user, not to the
// app. `AudioInputDevice` is gated with the rest because its `id` is an
// `AudioObjectID`; there is no iOS type to spell it in.
#if os(macOS)

import AVFoundation
import CoreAudio
import Foundation

/// An audio input device the user can pick as the microphone.
public struct AudioInputDevice: Identifiable, Sendable, Hashable {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let channelCount: Int
    public let isDefault: Bool

    public init(id: AudioObjectID, uid: String, name: String,
                channelCount: Int, isDefault: Bool) {
        self.id = id
        self.uid = uid
        self.name = name
        self.channelCount = channelCount
        self.isDefault = isDefault
    }
}

public enum AudioDevices {

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: scope,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    public static func defaultInputDeviceID() -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &addr, 0, nil, &size, &device) == noErr,
              device != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return device
    }

    /// Core Audio returns CFString properties at +1. Reading into a bridged
    /// `CFString?` over-retains and makes the compiler warn about forming a raw
    /// pointer to a value that may hold an object reference, so go through
    /// `Unmanaged` and take the retain explicitly.
    static func copyStringProperty(_ object: AudioObjectID,
                                   _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var unmanaged: Unmanaged<CFString>? = nil
        let status = withUnsafeMutableBytes(of: &unmanaged) { raw -> OSStatus in
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, raw.baseAddress!)
        }
        guard status == noErr, let unmanaged else { return nil }
        return unmanaged.takeRetainedValue() as String
    }

    public static func name(of device: AudioObjectID) -> String? {
        copyStringProperty(device, kAudioObjectPropertyName)
    }

    public static func uid(of device: AudioObjectID) -> String? {
        copyStringProperty(device, kAudioDevicePropertyDeviceUID)
    }

    /// Number of input channels, which is also how a device is identified as an
    /// input at all: output-only devices report zero.
    public static func inputChannelCount(of device: AudioObjectID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration,
                           scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr,
              size > 0 else { return 0 }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                      alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, buffer) == noErr else {
            return 0
        }
        let list = UnsafeMutableAudioBufferListPointer(
            buffer.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Every device with at least one input channel. On this machine that
    /// surfaces the built-in mic, a Continuity iPhone mic when nearby, and any
    /// virtual devices such as Microsoft Teams Audio.
    public static func inputDevices() -> [AudioInputDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &addr, 0, nil, &size, &ids) == noErr else { return [] }

        let defaultID = defaultInputDeviceID()
        return ids.compactMap { id -> AudioInputDevice? in
            let channels = inputChannelCount(of: id)
            guard channels > 0, let uid = uid(of: id) else { return nil }
            return AudioInputDevice(id: id,
                                    uid: uid,
                                    name: name(of: id) ?? uid,
                                    channelCount: channels,
                                    isDefault: id == defaultID)
        }
        .sorted { ($0.isDefault ? 0 : 1, $0.name) < ($1.isDefault ? 0 : 1, $1.name) }
    }

    public static func device(withUID uid: String) -> AudioObjectID? {
        inputDevices().first { $0.uid == uid }?.id
    }

    /// Every audio object the HAL currently knows about.
    public static func allDeviceIDs() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    /// UIDs of aggregate devices this app created and did not destroy.
    ///
    /// The tap's private aggregate is named with a `com.scribe.app.tap.`
    /// prefix precisely so a leak is identifiable from outside the process.
    /// The soak test and the teardown verification both count these: an
    /// aggregate device that outlives its recording is the clearest possible
    /// evidence that teardown did not run.
    public static func leakedScribeAggregateUIDs() -> [String] {
        allDeviceIDs().compactMap { uid(of: $0) }
            .filter { $0.hasPrefix("com.scribe.app.tap.") }
            .sorted()
    }
}

#endif
