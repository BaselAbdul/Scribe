// sound-rig: the sound side of Scripts/verify-alone.py, which tests recordings with nobody there.
//
//   play <device uid> <file>          plays it over and over
//   quit <pid>                        asks an app to quit
//   code <out.wav> <seconds> <base> <channels>   writes a sound that says at each moment which moment it is
//   read <file> <base>                says what of that sound is in a recording, and when
//   talk <speech> <out.wav>           a quiet room in which somebody speaks twice
//   users                             who uses sound now, and which devices run
//   mic <uid of a device> <new uid>   makes a device that can be taken away, around another one
//   remove <uid>                      takes it away
//   listen <uid> <seconds>            uses a microphone, like an app in a call
import AppKit
import AVFoundation
import CoreAudio

let system = AudioObjectID(kAudioObjectSystemObject)
func at(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain) }
func number(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32 { var a = at(s), v = UInt32(0), n = UInt32(4); AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v); return v }
func text(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String { var a = at(s), n = UInt32(8); var v: Unmanaged<CFString>?; return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr ? (v?.takeRetainedValue() as String? ?? "") : "" }
func objects(_ s: AudioObjectPropertySelector) -> [AudioObjectID] { var a = at(s), n = UInt32(0); AudioObjectGetPropertyDataSize(system, &a, 0, nil, &n); var r = [AudioObjectID](repeating: 0, count: Int(n) / 4); AudioObjectGetPropertyData(system, &a, 0, nil, &n, &r); return r }
func device(_ uid: String) -> AudioObjectID? { objects(kAudioHardwarePropertyDevices).first { text($0, kAudioDevicePropertyDeviceUID) == uid } }
func fail(_ m: String) -> Never { FileHandle.standardError.write(Data("sound-rig: \(m)\n".utf8)); exit(1) }

let blocks = 240, blockSeconds = 0.25, step = 10.0
let args = Array(CommandLine.arguments.dropFirst())
setvbuf(stdout, nil, _IOLBF, 0)
switch args.first {
case "play":
    // Straight to the device. A sound engine would stop whenever a device comes or goes.
    guard let id = device(args[1]) else { fail("no device \(args[1])") }
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[2]))
    let sound = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: sound)
    let samples = sound.floatChannelData![0], length = Int(sound.frameLength)
    var position = 0, proc: AudioDeviceIOProcID?
    AudioDeviceCreateIOProcIDWithBlock(&proc, id, DispatchQueue(label: "play", qos: .userInteractive)) { _, _, _, output, _ in
        let list = UnsafeMutableAudioBufferListPointer(output)
        guard let first = list.first, first.mNumberChannels > 0 else { return }
        let frames = Int(first.mDataByteSize) / 4 / Int(first.mNumberChannels)
        for b in list { let to = b.mData!.assumingMemoryBound(to: Float.self), c = Int(b.mNumberChannels); for f in 0..<frames { for k in 0..<c { to[f * c + k] = samples[(position + f) % length] } } }
        position += frames
    }
    guard AudioDeviceStart(id, proc) == noErr else { fail("the device did not start") }
    print("ready \(getpid())"); while true { sleep(60) }

case "quit":
    // As from the menu or the Dock.
    exit(NSRunningApplication(processIdentifier: pid_t(args[1])!)?.terminate() == true ? 0 : 1)

case "code":
    let seconds = Double(args[2])!, base = Double(args[3])!, rate = 48_000.0
    let file = try AVAudioFile(forWriting: URL(fileURLWithPath: args[1]), settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: Int(args[4])!, AVLinearPCMBitDepthKey: 16])
    let n = AVAudioFrameCount(seconds * rate), buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n)!
    buffer.frameLength = n; var phase = 0.0
    for i in 0..<Int(n) { let block = Int(Double(i) / rate / blockSeconds) % blocks; phase += 2 * .pi * (base + step * Double(block)) / rate; for c in 0..<Int(args[4])! { buffer.floatChannelData![c][i] = Float(0.3 * sin(phase)) } }
    try file.write(from: buffer)

case "read":
    // For every 50 ms: how loud the sound is within the band, and which moment of it this is.
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[1])), base = Double(args[2])!, rate = file.processingFormat.sampleRate
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    let x = buffer.floatChannelData![0], count = Int(buffer.frameLength), window = Int(0.1 * rate), hop = Int(0.05 * rate)
    func power(_ from: Int, _ f: Double) -> Double { let w = 2 * cos(2 * .pi * f / rate); var a = 0.0, b = 0.0; for i in from..<from + window { let c = Double(x[i]) * (0.5 - 0.5 * cos(2 * .pi * Double(i - from) / Double(window))) + w * a - b; b = a; a = c }; return a * a + b * b - w * a * b }
    var out: [String] = []
    for from in stride(from: 0, to: count - window, by: hop) {
        var best = (p: 0.0, k: -1)
        // Coarse, then fine: a tenth of a second sees 10 Hz apart only just.
        for k in stride(from: 0, to: blocks, by: 1) { let p = power(from, base + step * Double(k)); if p > best.p { best = (p, k) } }
        let amplitude = 4 * best.p.squareRoot() / Double(window)
        out.append(String(format: "[%.2f,%d,%.4f]", Double(from) / rate, amplitude > 0.01 ? best.k : -1, amplitude))
    }
    print("{\"seconds\":\(Double(count) / rate),\"heard\":[\(out.joined(separator: ","))]}")

case "talk":
    // A quiet room, the speech, a quiet room, and the speech again.
    let source = try AVAudioFile(forReading: URL(fileURLWithPath: args[1])), rate = source.processingFormat.sampleRate
    let speech = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length))!; try source.read(into: speech)
    let out = try AVAudioFile(forWriting: URL(fileURLWithPath: args[2]), settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
    let said = Int(Double(speech.frameLength) / rate * 48_000), parts = [10 * 48_000, said, 16 * 48_000, said, 20 * 48_000], whole = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: AVAudioFrameCount(parts.reduce(0, +)))!
    whole.frameLength = whole.frameCapacity; var at = 0
    for (k, n) in parts.enumerated() { for i in 0..<n { let word = k % 2 == 1 ? speech.floatChannelData![0][min(Int(speech.frameLength) - 1, Int(Double(i) * rate / 48_000))] * 0.5 : 0; whole.floatChannelData![0][at] = word + Float.random(in: -0.0004...0.0004); at += 1 } }
    try out.write(from: whole)

case "users":
    for p in objects(kAudioHardwarePropertyProcessObjectList) { let i = number(p, kAudioProcessPropertyIsRunningInput), o = number(p, kAudioProcessPropertyIsRunningOutput); if i + o > 0 { print("process \(text(p, kAudioProcessPropertyBundleID)) \(i) \(o)") } }
    for d in objects(kAudioHardwarePropertyDevices) where number(d, kAudioDevicePropertyDeviceIsRunningSomewhere) > 0 { print("device \(text(d, kAudioDevicePropertyDeviceUID))") }
    print("default-output \(text(number(system, kAudioHardwarePropertyDefaultOutputDevice), kAudioDevicePropertyDeviceUID))")

case "mic":
    var id = AudioObjectID(0)
    let status = AudioHardwareCreateAggregateDevice([kAudioAggregateDeviceNameKey: "Scribe test microphone", kAudioAggregateDeviceUIDKey: args[2], kAudioAggregateDeviceMainSubDeviceKey: args[1],
                                                     kAudioAggregateDeviceIsPrivateKey: false, kAudioAggregateDeviceIsStackedKey: false, kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: args[1]]]] as CFDictionary, &id)
    guard status == noErr else { fail("could not make it: \(status)") }

case "remove":
    guard args[1].hasPrefix("com.scribe.test."), let id = device(args[1]) else { exit(0) }
    exit(AudioHardwareDestroyAggregateDevice(id) == noErr ? 0 : 1)

case "listen":
    guard let id = device(args[1]) else { fail("no device") }
    var proc: AudioDeviceIOProcID?
    AudioDeviceCreateIOProcIDWithBlock(&proc, id, DispatchQueue(label: "listen")) { _, _, _, _, _ in }
    AudioDeviceStart(id, proc); print("ready \(getpid())"); Thread.sleep(forTimeInterval: Double(args[2])!); AudioDeviceStop(id, proc)

default: fail("play, code, read, users, mic, remove or listen")
}
