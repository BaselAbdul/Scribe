// make-test-meetings.swift — four short meetings in which every word is known.
//
//   swiftc -O Scripts/make-test-meetings.swift -o make && ./make <folder>
//
// A stand-in for clips somebody has corrected, for when nobody has the time. Each
// meeting has a microphone track, a call track and the mix, saved the way Scribe
// saves them, with room noise, echo, people who overlap, and sentences that change
// language half way.
//
// What it can prove is limited, and worth saying. The Mac's voices speak more
// clearly than people do, there is one Hindi voice and no Urdu one, and nobody
// mumbles. So the scores flatter every version of Scribe. The *difference* between
// two versions on the same audio is what to read, and even that needs checking
// against real clips before anything is switched on for everybody.

import AVFoundation
import Foundation

let rate = 48_000.0
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
/// Voice, words a minute, and pitch. Above 1 is a higher, smaller voice.
let voices: [String: (voice: String, pace: Int, pitch: Double)] = [
    "You": ("Aman", 180, 1), "Rishi": ("Rishi", 185, 1), "Tara": ("Tara", 180, 1),
    "Lekha": ("Lekha", 175, 1), "YouHindi": ("Lekha", 170, 0.8),
]
let english: [(String, String)] = [
    ("Rishi", "Good morning everyone, let us start with the status of the new release."),
    ("Tara", "Testing is almost finished, but two of the payment cases are still failing."),
    ("You", "I will look at the payment cases today and send an update before lunch."),
    ("Rishi", "Can we still ship on Friday, or should we move it to Monday?"),
    ("Tara", "I would prefer Monday, because the client has not approved the final design."),
    ("Rishi", "Okay."),
    ("You", "Fine, then we ship on Monday, and I will inform the client myself."),
    ("Tara", "Yes, correct."),
    ("Rishi", "The hosting budget is forty thousand rupees and we have already spent thirty."),
    ("Tara", "Please do not approve any new spending until finance confirms the numbers."),
    ("You", "Agreed. Who is going to talk to the finance team about it?"),
    ("Rishi", "I can do that, but not before Wednesday afternoon."),
    ("You", "Sure."),
    ("Tara", "No problem."),
    ("Tara", "One more risk, the login page becomes very slow when many users join together."),
    ("You", "Let us keep that as an open question and discuss it in the next meeting."),
]
let hindustani: [(String, String)] = [
    ("Lekha", "मुझे आप से एक ज़रूरी बात करनी है।"),
    ("YouHindi", "जी बोलिए, मैं सुन रहा हूँ।"),
    ("Lekha", "इस मामले पर हमें मिलकर ग़ौर करना चाहिए और जल्द फ़ैसला करना चाहिए।"),
    ("YouHindi", "जी हाँ।"),
    ("YouHindi", "मेरा ख़याल है कि हमें कल तक इंतज़ार करना चाहिए।"),
    ("Lekha", "अच्छा।"),
    ("Lekha", "लेकिन ग्राहक बहुत नाराज़ है और वह आज ही जवाब चाहता है।"),
    ("YouHindi", "ठीक है, मैं आज शाम को उनसे ख़ुद बात कर लूँगा।"),
    ("Lekha", "ठीक है।"),
    ("Lekha", "पिछले महीने का हिसाब अभी तक पूरा नहीं हुआ है।"),
    ("YouHindi", "हाँ हाँ।"),
    ("YouHindi", "वह काम मैं मंगलवार तक मुकम्मल कर दूँगा।"),
    ("Lekha", "क्या आप को इस काम के लिए किसी की मदद चाहिए?"),
    ("YouHindi", "नहीं, मदद की ज़रूरत नहीं है, मैं अकेला कर सकता हूँ।"),
]
let mixed: [(String, String)] = [
    ("Rishi", "Okay, so what is the plan for the client meeting tomorrow?"),
    ("Lekha", "मुझे लगता है कि हमें पहले demo दिखाना चाहिए, फिर budget की बात करेंगे।"),
    ("Rishi", "Right."),
    ("You", "Yes, I agree, the demo should come first."),
    ("Lekha", "जी।"),
    ("YouHindi", "लेकिन demo अभी तैयार नहीं है, थोड़ा time लगेगा।"),
    ("Rishi", "How much time do you need to finish it?"),
    ("YouHindi", "मुझे कम से कम दो दिन चाहिए, क्योंकि testing बाकी है।"),
    ("Tara", "Then please update the client that the meeting has moved to Thursday."),
    ("Lekha", "ठीक है, मैं client को आज ही email भेज दूँगी।"),
    ("Rishi", "Great, and who will prepare the presentation?"),
    ("Lekha", "अच्छा।"),
    ("You", "I will prepare the presentation and share it by Wednesday night."),
    ("Lekha", "अच्छा, और design team से भी एक बार पूछ लीजिए।"),
    ("Tara", "I will ask the design team and let everyone know."),
]

/// Somebody who speaks two languages has one voice.
func oneVoice(_ script: [(String, String)]) -> [(String, String)] {
    script.map { ($0.0 == "You" ? "YouHindi" : $0.0, $0.1) }
}

let meetings: [(kind: String, script: [(String, String)], leaks: Bool)] = [
    ("english", english, false), ("hindustani", hindustani, false), ("mixed", oneVoice(mixed), false),
    ("leak", oneVoice(Array(mixed[..<8]) + Array(english[4..<14])), true),
]

/// The same meetings every time, so that two runs can be compared.
struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
    mutating func noise(_ level: Float) -> Float {
        (0..<4).reduce(0) { sum, _ in sum + Float.random(in: -1...1, using: &self) } * 0.87 * level
    }
}

func run(_ tool: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fatalError("\(tool) failed") }
}

func speak(_ who: String, _ text: String) throws -> [Float] {
    let (voice, pace, pitch) = voices[who]!
    let file = out.appendingPathComponent("voice.wav")
    try run("say", ["-v", voice, "-r", "\(pace)", "--file-format=WAVE", "--data-format=LEI16@48000", "-o", file.path, text])
    defer { try? FileManager.default.removeItem(at: file) }
    let audio = try AVAudioFile(forReading: file)
    let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
    try audio.read(into: buffer)
    var sound = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    if pitch != 1 {
        sound = (0..<Int(Double(sound.count - 1) / pitch)).map { index in
            let at = Double(index) * pitch, whole = Int(at), part = Float(at - Double(whole))
            return sound[whole] * (1 - part) + sound[min(whole + 1, sound.count - 1)] * part
        }
    }
    if let first = sound.firstIndex(where: { abs($0) > 0.004 }), let last = sound.lastIndex(where: { abs($0) > 0.004 }) {
        sound = Array(sound[first...last])
    }
    let level = (sound.reduce(0) { $0 + $1 * $1 } / Float(max(1, sound.count))).squareRoot()
    return sound.map { $0 * 0.12 / max(level, 1e-6) }
}

/// A few reflections, as from a desk and a wall.
func room(_ sound: [Float], _ dice: inout Dice) -> [Float] {
    var heard = sound
    for _ in 0..<6 {
        let late = Int(Double.random(in: 0.006...0.055, using: &dice) * rate)
        let level = Float.random(in: 0.05...0.22, using: &dice)
        for index in late..<heard.count { heard[index] += sound[index - late] * level }
    }
    return heard
}

func save(_ sound: [Float], to file: URL) throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sound.count))!
    buffer.frameLength = buffer.frameCapacity
    sound.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: sound.count) }
    // The same compression a real recording goes through.
    let audio = try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                                             AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000],
                                commonFormat: .pcmFormatFloat32, interleaved: false)
    try audio.write(from: buffer)
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var clips: [[String: Any]] = []
for (index, meeting) in meetings.enumerated() {
    var dice = Dice(state: UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15)
    var near: [(Int, [Float])] = [], far: [(Int, [Float])] = [], turns: [[String: Any]] = [], clock = 0.8
    for (who, text) in meeting.script {
        let sound = try speak(who, text), start = max(0.3, clock), length = Double(sound.count) / rate
        turns.append(["start": start, "end": start + length, "text": text,
                      "speaker": who.hasPrefix("You") ? "You" : who])
        if who.hasPrefix("You") { near.append((Int(start * rate), sound)) } else { far.append((Int(start * rate), sound)) }
        // Now and then somebody starts before the last person has finished.
        clock = start + length + (Double.random(in: 0...1, using: &dice) < 0.2
            ? Double.random(in: -0.25 ... -0.1, using: &dice) : Double.random(in: 0.25...0.9, using: &dice))
    }
    let count = Int((clock + 1.5) * rate), seconds = Double(count) / rate
    func track(_ parts: [(Int, [Float])]) -> [Float] {
        var whole = [Float](repeating: 0, count: count)
        for (at, sound) in parts { for (offset, value) in sound.enumerated() where at + offset < count { whole[at + offset] += value } }
        return whole
    }
    var call = track(far), microphone = room(track(near), &dice)
    for at in 0..<count { call[at] += dice.noise(0.0004); microphone[at] += dice.noise(0.0025) }
    if meeting.leaks {
        let heard = room(call, &dice), late = Int(0.1 * rate)
        for at in late..<count { microphone[at] += heard[at - late] * 0.45 }
    }
    let id = String(format: "00000000-0000-4000-8000-%012d", index + 1)
    let folder = out.appendingPathComponent("library/\(id)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var tracks: [[String: Any]] = []
    for (source, sound) in [("microphone", microphone), ("systemAudio", call), ("mixed", zip(microphone, call).map(+))] {
        try save(sound, to: folder.appendingPathComponent(source + ".m4a"))
        tracks.append(["source": source, "fileName": source + ".m4a", "duration": seconds, "sampleRate": rate,
                       "channelCount": 1, "byteCount": 0, "segmentCount": 1])
    }
    let session: [String: Any] = ["id": id, "title": "Test \(meeting.kind)", "createdAt": "2026-12-31T10:00:00Z", "duration": seconds,
                                  "timeline": ["spans": []], "tracks": tracks, "pauseCount": 0, "transcript": []]
    try JSONSerialization.data(withJSONObject: session).write(to: folder.appendingPathComponent("session.json"))
    clips.append(["clip": String(format: "%02d", index + 1), "sessionID": id, "start": 0, "duration": seconds,
                  "stratum": meeting.kind, "turns": turns, "done": true])
    print("\(meeting.kind): \(Int(seconds))s, \(turns.count) lines")
}
try JSONSerialization.data(withJSONObject: clips, options: .prettyPrinted).write(to: out.appendingPathComponent("gold.json"))
