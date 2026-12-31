// set-audio-device.swift — read and change the system's default audio devices.
//
// Exists so the device-change hardening can be tested for real rather than
// simulated. Scribe's system-audio capture pins a specific output device
// inside a private aggregate device, so "what happens when the user plugs in
// headphones" is a question about whether that aggregate gets rebuilt — and
// the only honest way to answer it is to actually change the default output
// device while a recording is running.
//
// Usage:
//   set-audio-device list
//   set-audio-device get-output | get-input
//   set-audio-device set-output <uid>
//   set-audio-device set-input  <uid>
//
// Prints the UID on `get-*`, so a test can capture the original and restore it.

import CoreAudio
import Foundation

let system = AudioObjectID(kAudioObjectSystemObject)

func address(_ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
    -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                               mElement: kAudioObjectPropertyElementMain)
}

func stringProperty(_ object: AudioObjectID,
                    _ selector: AudioObjectPropertySelector) -> String? {
    var addr = address(selector)
    var size = UInt32(MemoryLayout<CFString?>.size)
    var unmanaged: Unmanaged<CFString>?
    let status = withUnsafeMutableBytes(of: &unmanaged) {
        AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0.baseAddress!)
    }
    guard status == noErr, let unmanaged else { return nil }
    return unmanaged.takeRetainedValue() as String
}

/// Four-character transport code, e.g. `bltn` for built-in, `virt` for a
/// virtual device, `ccwl`/`ccwr` for a Continuity Capture iPhone.
///
/// Reported because a Continuity microphone is not a safe target for an
/// automated device-switch test: it is attached over the network, it can
/// vanish mid-test when the phone moves or locks, and it takes seconds to
/// negotiate.
func transportType(_ device: AudioObjectID) -> String {
    var addr = address(kAudioDevicePropertyTransportType)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else {
        return "????"
    }
    let bytes = [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
                 UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    let text = String(bytes: bytes, encoding: .ascii) ?? "????"
    return text.trimmingCharacters(in: .whitespaces).isEmpty ? "????" : text
}

func channelCount(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
    var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0
    else { return 0 }
    let buffer = UnsafeMutableRawPointer.allocate(
        byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { buffer.deallocate() }
    guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, buffer) == noErr
    else { return 0 }
    let list = UnsafeMutableAudioBufferListPointer(
        buffer.assumingMemoryBound(to: AudioBufferList.self))
    return list.reduce(0) { $0 + Int($1.mNumberChannels) }
}

func allDevices() -> [AudioObjectID] {
    var addr = address(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0
    else { return [] }
    var ids = [AudioObjectID](repeating: 0,
                              count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr
    else { return [] }
    return ids
}

func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID {
    var addr = address(selector)
    var id = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    _ = AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id)
    return id
}

func deviceID(uid: String) -> AudioObjectID? {
    allDevices().first { stringProperty($0, kAudioDevicePropertyDeviceUID) == uid }
}

/// Sets a default device **and verifies it took**.
///
/// `AudioObjectSetPropertyData` returns `noErr` for a device Core Audio then
/// declines to select — measured here with a virtual loopback driver, which
/// reported success and left the default unchanged. A test that trusted the
/// status code would report a device change it never performed, and then
/// blame the app for not reacting to it. So the value is always read back.
func setDefaultDevice(_ selector: AudioObjectPropertySelector, uid: String) -> Bool {
    guard let target = deviceID(uid: uid) else {
        FileHandle.standardError.write(Data("no device with UID \(uid)\n".utf8))
        return false
    }
    var addr = address(selector)
    var id = target
    let status = AudioObjectSetPropertyData(
        system, &addr, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id)
    if status != noErr {
        FileHandle.standardError.write(Data("set failed: OSStatus \(status)\n".utf8))
        return false
    }
    // Settling time: the HAL applies the change asynchronously.
    for _ in 0..<40 {
        if defaultDevice(selector) == target { return true }
        usleep(50_000)
    }
    let actual = stringProperty(defaultDevice(selector), kAudioDevicePropertyDeviceUID) ?? "?"
    let message = "set reported success but the default is still \(actual)\n"
    FileHandle.standardError.write(Data(message.utf8))
    return false
}

/// Creates a public aggregate device wrapping `uid`, and returns its UID.
///
/// Exists because this machine has exactly one selectable output device, so
/// "the user plugged in headphones" cannot otherwise be reproduced. An
/// aggregate device is a real, selectable output device as far as Core Audio
/// and Scribe are concerned, so making one default and then removing it is a
/// faithful stand-in for a device appearing and disappearing.
func makeVirtualOutput(wrapping uid: String) -> String? {
    let virtualUID = "com.scribe.test.output.\(UUID().uuidString)"
    let description: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Scribe Test Output",
        kAudioAggregateDeviceUIDKey: virtualUID,
        kAudioAggregateDeviceMainSubDeviceKey: uid,
        // Public, not private: a private aggregate is invisible to the rest of
        // the system and cannot become the default output device.
        kAudioAggregateDeviceIsPrivateKey: false,
        kAudioAggregateDeviceIsStackedKey: false,
        kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
    ]
    var newID = AudioObjectID(kAudioObjectUnknown)
    let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newID)
    guard status == noErr, newID != AudioObjectID(kAudioObjectUnknown) else {
        FileHandle.standardError.write(Data("aggregate creation failed: \(status)\n".utf8))
        return nil
    }
    // Give the HAL a moment to publish it before anyone tries to select it.
    for _ in 0..<40 {
        if deviceID(uid: virtualUID) != nil { return virtualUID }
        usleep(50_000)
    }
    return virtualUID
}

func destroyDevice(uid: String) -> Bool {
    guard let id = deviceID(uid: uid) else { return true }
    return AudioHardwareDestroyAggregateDevice(id) == noErr
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
    print("usage: set-audio-device list | get-output | get-input | set-output <uid> | set-input <uid>")
    exit(2)
}

switch command {
case "list":
    let outDefault = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
    let inDefault = defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
    for device in allDevices() {
        guard let uid = stringProperty(device, kAudioDevicePropertyDeviceUID) else { continue }
        let name = stringProperty(device, kAudioObjectPropertyName) ?? uid
        let ins = channelCount(device, scope: kAudioObjectPropertyScopeInput)
        let outs = channelCount(device, scope: kAudioObjectPropertyScopeOutput)
        var flags: [String] = []
        if device == outDefault { flags.append("DEFAULT-OUT") }
        if device == inDefault { flags.append("DEFAULT-IN") }
        print("\(uid)\t in:\(ins) out:\(outs)\t\(transportType(device))\t\(name)\t"
              + flags.joined(separator: ","))
    }

case "get-output":
    print(stringProperty(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
                         kAudioDevicePropertyDeviceUID) ?? "")

case "get-input":
    print(stringProperty(defaultDevice(kAudioHardwarePropertyDefaultInputDevice),
                         kAudioDevicePropertyDeviceUID) ?? "")

case "set-output":
    guard arguments.count > 1 else { exit(2) }
    exit(setDefaultDevice(kAudioHardwarePropertyDefaultOutputDevice, uid: arguments[1]) ? 0 : 1)

case "set-input":
    guard arguments.count > 1 else { exit(2) }
    exit(setDefaultDevice(kAudioHardwarePropertyDefaultInputDevice, uid: arguments[1]) ? 0 : 1)

case "make-virtual-output":
    guard arguments.count > 1 else { exit(2) }
    guard let uid = makeVirtualOutput(wrapping: arguments[1]) else { exit(1) }
    print(uid)

case "destroy":
    guard arguments.count > 1 else { exit(2) }
    exit(destroyDevice(uid: arguments[1]) ? 0 : 1)

default:
    print("unknown command \(command)")
    exit(2)
}
