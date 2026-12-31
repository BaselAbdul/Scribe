import CoreAudio
import Foundation

// Does a conferencing app's mute button change anything observable from
// outside the app?
//
// The whole of "mirror the meeting's mute state" rests on that question, and it
// cannot be answered by reading documentation. Two implementations are equally
// plausible and indistinguishable from the API surface: an app can stop pulling
// input when muted, which shows up in the HAL as the process no longer running
// input, or it can keep the stream open and throw the samples away, which shows
// up as nothing at all.
//
// So this watches every audio process object and prints a line whenever any of
// them changes. Join a call, toggle mute, and read the log. If nothing appears
// between the unmute and the mute, the answer is that the app discards samples
// and mute is not detectable — and the honest response is a manual toggle
// rather than a feature that pretends.
//
// Deliberately a poll and deliberately outside the app. `MeetingMonitor`
// documents that the HAL never delivers change notifications for
// `kAudioProcessPropertyIsRunningInput`; that finding is what this has to work
// around, so a 200 ms poll is the instrument. Nothing here ships.

let processListAddress = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyProcessObjectList,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)

func audioProcessObjects() -> [AudioObjectID] {
    var address = processListAddress
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0
    else { return [] }
    var objects = [AudioObjectID](repeating: 0,
                                  count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &objects) == noErr
    else { return [] }
    return objects
}

func boolProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool? {
    var address = AudioObjectPropertyAddress(mSelector: selector,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectHasProperty(object, &address) else { return nil }
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    else { return nil }
    return value != 0
}

func stringProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var address = AudioObjectPropertyAddress(mSelector: selector,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectHasProperty(object, &address) else { return nil }
    var value: CFString?
    var size = UInt32(MemoryLayout<CFString?>.size)
    let status = withUnsafeMutablePointer(to: &value) {
        AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
    }
    guard status == noErr, let value else { return nil }
    let string = value as String
    return string.isEmpty ? nil : string
}

func pidProperty(_ object: AudioObjectID) -> pid_t? {
    var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectHasProperty(object, &address) else { return nil }
    var value: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    else { return nil }
    return value
}

/// Everything about one process that could plausibly move when a user mutes.
struct Snapshot: Equatable {
    var runningInput = false
    var runningOutput = false
    var running = false

    var description: String {
        "input=\(runningInput ? "1" : "0") output=\(runningOutput ? "1" : "0") "
        + "running=\(running ? "1" : "0")"
    }
}

func snapshot(_ object: AudioObjectID) -> Snapshot {
    Snapshot(runningInput: boolProperty(object, kAudioProcessPropertyIsRunningInput) ?? false,
             runningOutput: boolProperty(object, kAudioProcessPropertyIsRunningOutput) ?? false,
             running: boolProperty(object, kAudioProcessPropertyIsRunning) ?? false)
}

let started = Date()
let formatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

func emit(_ message: String) {
    let elapsed = String(format: "%7.2fs", Date().timeIntervalSince(started))
    print("[\(formatter.string(from: Date())) \(elapsed)] \(message)")
    fflush(stdout)
}

// Only processes worth naming in the log. Everything else is coreaudiod, the
// system UI server and whatever else happens to hold an audio object; printing
// all 40 of them buries the two lines that matter.
let interesting = ["chrome", "teams", "zoom", "safari", "webex", "slack",
                   "discord", "facetime", "firefox", "scribe", "arc", "brave"]

func isInteresting(_ identifier: String) -> Bool {
    let lowered = identifier.lowercased()
    return interesting.contains { lowered.contains($0) }
}

var known: [AudioObjectID: Snapshot] = [:]
var names: [AudioObjectID: String] = [:]

func label(_ object: AudioObjectID) -> String {
    if let cached = names[object] { return cached }
    let bundle = stringProperty(object, kAudioProcessPropertyBundleID)
    let pid = pidProperty(object).map { String($0) } ?? "?"
    let name = "\(bundle ?? "«no bundle id»") (pid \(pid), object \(object))"
    names[object] = name
    return name
}

// The device-level property the shipping monitor listens to, sampled alongside
// so the log shows whether it would have fired. It will not distinguish a mute
// while Scribe is also recording — the device is running somewhere either way —
// and seeing that in the log is the point.
let defaultInputAddress = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultInputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)

func defaultInputDevice() -> AudioObjectID {
    var address = defaultInputAddress
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                     &address, 0, nil, &size, &device) == noErr
    else { return AudioObjectID(kAudioObjectUnknown) }
    return device
}

func deviceRunningSomewhere(_ device: AudioObjectID) -> Bool {
    boolProperty(device, kAudioDevicePropertyDeviceIsRunningSomewhere) ?? false
}

let duration = CommandLine.arguments.dropFirst().first.flatMap { Double($0) } ?? 300
let device = defaultInputDevice()

emit("watching for \(Int(duration))s. Default input device object: \(device)")
emit("""
    join a call, then toggle mute a few times with a pause between each. \
    Say out loud which state you are in as you go — the log lines are what \
    decide whether this feature is possible.
    """)

// Seed, so the first poll reports the world rather than 40 spurious changes.
for object in audioProcessObjects() {
    let state = snapshot(object)
    known[object] = state
    if state.runningInput || isInteresting(label(object)) {
        emit("  initial \(label(object)): \(state.description)")
    }
}
var lastDeviceRunning = deviceRunningSomewhere(device)
emit("  initial device isRunningSomewhere=\(lastDeviceRunning ? "1" : "0")")
emit("---- watching ----")

let deadline = Date().addingTimeInterval(duration)
while Date() < deadline {
    let objects = audioProcessObjects()
    let live = Set(objects)

    for object in objects {
        let state = snapshot(object)
        let previous = known[object]
        known[object] = state
        guard previous != state else { continue }
        // A process object that has only just appeared is a launch, not a
        // change of state, and only worth a line if it is one of ours.
        if previous == nil {
            if state.runningInput || isInteresting(label(object)) {
                emit("+ appeared \(label(object)): \(state.description)")
            }
            continue
        }
        emit("CHANGE \(label(object)): \(previous!.description) -> \(state.description)")
    }

    for object in known.keys where !live.contains(object) {
        emit("- vanished \(label(object))")
        known[object] = nil
        names[object] = nil
    }

    let running = deviceRunningSomewhere(device)
    if running != lastDeviceRunning {
        emit("DEVICE isRunningSomewhere -> \(running ? "1" : "0")")
        lastDeviceRunning = running
    }

    Thread.sleep(forTimeInterval: 0.2)
}

emit("---- done ----")
let holders = audioProcessObjects()
    .filter { boolProperty($0, kAudioProcessPropertyIsRunningInput) == true }
    .map { label($0) }
emit("still holding the microphone: \(holders.isEmpty ? "nothing" : holders.joined(separator: ", "))")
