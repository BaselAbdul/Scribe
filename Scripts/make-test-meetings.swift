// make-test-meetings.swift — eight short meetings in which every word is known, and ten
// minutes in which nobody speaks.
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

/// People in a hurry.
let fast: [(String, String)] = [
    ("Rishi", "So quickly, before the next call, where are we with the customer import?"),
    ("Tara", "The import runs, but it takes eleven minutes for twenty thousand rows, and that is too slow."),
    ("You", "Did you try it without the address check, because last time that was the slow part?"),
    ("Tara", "Yes, without it the whole thing takes ninety seconds."),
    ("Rishi", "Then let us do the address check afterwards, in the background, and show a small message."),
    ("You", "Okay, I will write that down and send it to the backend team tonight."),
    ("Lekha", "एक बात और, customer का phone number कभी कभी दो बार आ जाता है।"),
    ("Rishi", "In the same file, or from two different files?"),
    ("Lekha", "दो अलग files से, इसलिए पहले वाला रखना चाहिए और दूसरा हटा देना चाहिए।"),
    ("You", "That makes sense, but please keep a list of what was removed, so that nobody asks us later."),
    ("Tara", "I can add a report with the removed rows, it is half a day of work."),
    ("Rishi", "Good. And what about the price, did the client say anything about the second invoice?"),
    ("Lekha", "उन्होंने कहा है कि payment पंद्रह January तक हो जाएगी।"),
    ("Rishi", "Fifteenth of January, okay, then we wait and we do not stop the work."),
    ("You", "One more thing, the password mail goes to the spam folder for everybody who uses the old domain."),
    ("Tara", "I know, we have to change two records on the server, I will ask Imran to do it tomorrow morning."),
    ("Rishi", "Perfect, then that is all, thank you everybody, and please write the numbers into the sheet."),
]
/// Urdu words that Hindi does not use, said by the nearest voice there is. Written in
/// Hindi letters, because the voice reads nothing else. The score goes by sound.
let urdu: [(String, String)] = [
    ("Lekha", "अस्सलाम अलैकुम, उम्मीद है आप सब ख़ैरियत से होंगे।"),
    ("YouHindi", "वालैकुम अस्सलाम, जी अल्हम्दुलिल्लाह, सब ख़ैरियत है।"),
    ("Lekha", "आज हमें तीन मुआमलात पर गुफ़्तगू करनी है, मुआहिदा, तनख़्वाहें और नई इमारत।"),
    ("YouHindi", "मुआहिदे का मुसव्विदा मैंने कल रात पढ़ लिया था, उस में दो ग़लतियाँ हैं।"),
    ("Lekha", "कौन सी ग़लतियाँ, ज़रा वज़ाहत कर दीजिए।"),
    ("YouHindi", "पहली यह कि रक़म पचास लाख लिखी है, हालाँकि पैंतालीस लाख तय हुई थी।"),
    ("YouHindi", "दूसरी यह कि मुद्दत एक साल के बजाय छह माह दर्ज है।"),
    ("Lekha", "यह तो अहम ग़लतियाँ हैं, वकील साहब से फ़ौरन राब्ता कीजिए।"),
    ("YouHindi", "जी, मैं आज दोपहर तक उनको इत्तिला दे दूँगा।"),
    ("Lekha", "अब तनख़्वाहों की तरफ़ आते हैं, मुलाज़िमीन शिकायत कर रहे हैं कि ताख़ीर हो रही है।"),
    ("YouHindi", "बैंक की तरफ़ से मसला था, इंशाअल्लाह जुमेरात तक सब को अदायगी हो जाएगी।"),
    ("Lekha", "मेहरबानी कर के सब को एक तहरीरी पैग़ाम भेज दीजिए ताकि बेचैनी ख़त्म हो।"),
    ("YouHindi", "दुरुस्त है, मैं पैग़ाम लिख कर आप को दिखा दूँगा।"),
    ("Lekha", "नई इमारत के लिए हुकूमत की इजाज़त दरकार है, और दरख़्वास्त अभी तक जमा नहीं हुई।"),
    ("YouHindi", "इस की ज़िम्मेदारी किस की थी?"),
    ("Lekha", "पहले फ़ैसल साहब की थी, मगर वह इस्तीफ़ा दे चुके हैं।"),
    ("YouHindi", "तो फिर मेरा मशवरा है कि यह काम साइमा को सौंप दिया जाए।"),
    ("Lekha", "मुनासिब है, मैं उन से मुलाक़ात कर के तफ़सील समझा दूँगी।"),
    ("YouHindi", "बहुत शुक्रिया, अगली नशिस्त मंगल को रखते हैं।"),
    ("Lekha", "ठीक है, ख़ुदा हाफ़िज़।"),
]
/// In a café, with other people talking behind them.
let cafe: [(String, String)] = [
    ("Tara", "Sorry for the noise, I am in a café near the station because the office has no power."),
    ("Rishi", "No problem, we can hear you, just stay close to the microphone."),
    ("Tara", "I spoke to the supplier, and they can deliver the first two hundred machines in the second week of February."),
    ("You", "And the rest, when do the other three hundred arrive?"),
    ("Tara", "They said the end of March, but they want forty percent of the money before they start."),
    ("Rishi", "Forty is too much, last year we paid twenty five percent."),
    ("Lekha", "मैं उनसे दोबारा बात करूँगी, शायद वह तीस percent पर मान जाएँ।"),
    ("You", "Please ask them also about the guarantee, because the old one ended after six months."),
    ("Lekha", "जी, guarantee के बारे में भी पूछ लूँगी और आपको कल शाम तक बता दूँगी।"),
    ("Rishi", "What happens if they are late, is there anything in the contract about that?"),
    ("Tara", "Not yet, I want to add a line that they pay one percent for every week they are late."),
    ("You", "I agree with that, but let the lawyer read it first, he found a mistake last time."),
    ("Rishi", "Who is going to send it to the lawyer?"),
    ("You", "I will send it on Monday morning, after Tara has added the line."),
    ("Tara", "Good, then I will finish my part on Sunday."),
    ("Lekha", "और गोदाम में जगह कम है, दो सौ machines के लिए हमें एक और कमरा चाहिए।"),
    ("Rishi", "That is a real problem, let us look at the floor plan together next week."),
]
/// Three people who do not wait for each other.
let eager: [(String, String)] = [
    ("Rishi", "I think the new logo is too dark, people will not see it on a phone in the sun."),
    ("Tara", "But the client has chosen it, and they liked the dark one most of all."),
    ("You", "We could use a lighter one only for the phone."),
    ("Rishi", "Yes, that is what I wanted to say, one logo and two versions."),
    ("Tara", "Fine, but then somebody has to draw the second one before Thursday."),
    ("You", "I can ask the designer today, she usually needs one day for something like this."),
    ("Rishi", "And the font, is that decided or are we still talking about it?"),
    ("Tara", "It is decided, we take the one with the round letters."),
    ("You", "Wait, I thought we said the thin one."),
    ("Tara", "No, the thin one cannot be read by older people, we tested it with nine of them."),
    ("Rishi", "She is right, seven of the nine could not read it without glasses."),
    ("You", "Okay, then the round one, I did not know about the test."),
    ("Tara", "I will send you the result, it is only one page."),
    ("Rishi", "Can we also talk about the music in the film, because I find it too loud?"),
    ("You", "It is loud at the start, and after ten seconds it is good."),
    ("Tara", "I would cut the first ten seconds completely, nobody needs them."),
    ("Rishi", "Then the film has only fifty seconds, and the client paid for sixty."),
    ("You", "Let us show them both and ask, that is the simplest way."),
    ("Tara", "Agreed, and please do it this week, because next week they are all on holiday."),
    ("Rishi", "I will write to them in the evening and put you both in copy."),
]

/// Somebody who speaks two languages has one voice.
func oneVoice(_ script: [(String, String)]) -> [(String, String)] {
    script.map { ($0.0 == "You" ? "YouHindi" : $0.0, $0.1) }
}

struct Meeting {
    var kind: String, script: [(String, String)], leaks = false
    /// How much faster than usual people speak.
    var haste = 1.0
    /// How often somebody starts before the last one has finished, and by how long.
    var overlap = 0.2, early = 0.1...0.25
    var isCafe = false
}
let meetings = [
    Meeting(kind: "english", script: english), Meeting(kind: "hindustani", script: hindustani), Meeting(kind: "mixed", script: oneVoice(mixed)),
    Meeting(kind: "leak", script: oneVoice(Array(mixed[..<8]) + Array(english[4..<14])), leaks: true),
    Meeting(kind: "fast", script: oneVoice(fast), haste: 1.3), Meeting(kind: "urdu", script: urdu),
    Meeting(kind: "cafe", script: oneVoice(cafe), isCafe: true), Meeting(kind: "overlap", script: oneVoice(eager), overlap: 0.65, early: 0.4...1.0),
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

/// What has been said already. Filled by many voices at once, because one after another
/// takes two minutes.
nonisolated(unsafe) var spoken: [String: [Float]] = [:]
let lock = NSLock()

func speak(_ who: String, _ text: String, haste: Double = 1) throws -> [Float] {
    let key = "\(who) \(haste) \(text)"
    if let known = lock.withLock({ spoken[key] }) { return known }
    let sound = try say(who, text, haste)
    lock.withLock { spoken[key] = sound }
    return sound
}

func say(_ who: String, _ text: String, _ haste: Double) throws -> [Float] {
    let (voice, usual, pitch) = voices[who]!, pace = Int(Double(usual) * haste)
    let file = out.appendingPathComponent(UUID().uuidString + ".wav")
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

/// Noise with the highs taken off, which is what air and motors sound like.
func rumble(_ count: Int, _ level: Float, _ dull: Float, _ dice: inout Dice) -> [Float] {
    var last: Float = 0
    var sound = (0..<count).map { _ -> Float in last += (dice.noise(1) - last) * dull; return last }
    let loud = (sound.reduce(0) { $0 + $1 * $1 } / Float(max(1, count))).squareRoot()
    for index in sound.indices { sound[index] *= level / max(loud, 1e-6) }
    return sound
}

/// Six people at other tables, too far away to be understood, with cups.
func cafeNoise(_ count: Int, _ dice: inout Dice) throws -> [Float] {
    var noise = rumble(count, 0.008, 0.2, &dice)
    let talk = try (english.prefix(6) + hindustani.prefix(6)).map { try speak($0.0, $0.1) }
    for _ in 0..<6 {
        var at = Int(Double.random(in: 0...1, using: &dice) * rate)
        while at < count {
            let sound = talk[Int.random(in: 0..<talk.count, using: &dice)], level = Float.random(in: 0.05...0.11, using: &dice)
            // Backwards it has the sound of speech and no words, so that nothing heard in it is right.
            for (offset, value) in sound.reversed().enumerated() where at + offset < count { noise[at + offset] += value * level }
            at += sound.count + Int(Double.random(in: 0.1...0.8, using: &dice) * rate)
        }
    }
    for _ in 0..<(count / Int(4 * rate)) { ring(&noise, at: Int.random(in: 0..<count, using: &dice), [2_900, 4_100, 5_300], 0.05, 0.04) }
    return noise
}

/// Something struck that dies away.
func ring(_ sound: inout [Float], at start: Int, _ tones: [Double], _ level: Float, _ fade: Double) {
    for offset in 0..<Int(fade * 6 * rate) where start + offset < sound.count {
        let time = Double(offset) / rate
        sound[start + offset] += level * Float(exp(-time / fade) * tones.reduce(0) { $0 + sin(2 * .pi * $1 * time) } / Double(tones.count))
    }
}

/// Two minutes each of a quiet room, a fan, typing, music, and a telephone.
func nobody(_ dice: inout Dice) -> [Float] {
    let part = Int(120 * rate)
    let quiet = rumble(part, 0.0008, 1, &dice), fan = rumble(part, 0.02, 0.06, &dice).enumerated().map { $1 * (1 + 0.15 * sin(Float($0) * 2 * .pi * 1.4 / Float(rate))) }
    var typing = rumble(part, 0.0015, 1, &dice), at = 0.5
    while at < 119 {
        for (offset, value) in rumble(Int(0.018 * rate), 0.09, 0.7, &dice).enumerated() { typing[Int(at * rate) + offset] += value * Float(exp(-Double(offset) / 250)) }
        at += Double.random(in: 0...1, using: &dice) < 0.1 ? Double.random(in: 0.5...2, using: &dice) : Double.random(in: 0.07...0.25, using: &dice)
    }
    var music = rumble(part, 0.0006, 1, &dice)
    let chords = [[220.0, 277.2, 329.6], [196, 246.9, 293.7], [174.6, 220, 261.6], [196, 246.9, 329.6]]
    for beat in 0..<236 { ring(&music, at: Int(Double(beat) * 0.5 * rate), [chords[beat / 8 % 4][beat % 3] * (beat % 2 == 0 ? 2 : 1)] + (beat % 8 == 0 ? chords[beat / 8 % 4] : []), 0.12, 0.35) }
    var phone = rumble(part, 0.0015, 1, &dice)
    for call in 0..<20 { for pulse in 0..<20 { ring(&phone, at: Int((Double(call) * 6 + Double(pulse) * 0.1) * rate), [1_100, 1_400], 0.1, 0.06) } }
    return quiet + fan + typing + music + phone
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
let all = meetings.flatMap { meeting in meeting.script.map { ($0.0, $0.1, meeting.haste) } }
DispatchQueue.concurrentPerform(iterations: all.count) { _ = try! speak(all[$0].0, all[$0].1, haste: all[$0].2) }
var clips: [[String: Any]] = []
for (index, meeting) in meetings.enumerated() {
    var dice = Dice(state: UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15)
    var near: [(Int, [Float])] = [], far: [(Int, [Float])] = [], turns: [[String: Any]] = [], clock = 0.8
    for (who, text) in meeting.script {
        let sound = try speak(who, text, haste: meeting.haste), start = max(0.3, clock), length = Double(sound.count) / rate
        turns.append(["start": start, "end": start + length, "text": text,
                      "speaker": who.hasPrefix("You") ? "You" : who])
        if who.hasPrefix("You") { near.append((Int(start * rate), sound)) } else { far.append((Int(start * rate), sound)) }
        // Now and then somebody starts before the last person has finished.
        clock = start + length + (Double.random(in: 0...1, using: &dice) < meeting.overlap
            ? Double.random(in: -meeting.early.upperBound ... -meeting.early.lowerBound, using: &dice) : Double.random(in: 0.25...0.9, using: &dice))
    }
    let count = Int((clock + 1.5) * rate), seconds = Double(count) / rate
    func track(_ parts: [(Int, [Float])]) -> [Float] {
        var whole = [Float](repeating: 0, count: count)
        for (at, sound) in parts { for (offset, value) in sound.enumerated() where at + offset < count { whole[at + offset] += value } }
        return whole
    }
    var call = track(far), microphone = room(track(near), &dice)
    for at in 0..<count { call[at] += dice.noise(0.0004); microphone[at] += dice.noise(0.0025) }
    if meeting.isCafe { for (at, value) in try cafeNoise(count, &dice).enumerated() { call[at] += value } }
    if meeting.leaks {
        let heard = room(call, &dice), late = Int(0.1 * rate)
        for at in late..<count { microphone[at] += heard[at - late] * 0.45 }
    }
    try keep(index, meeting.kind, seconds, turns, microphone, call)
}
var dice = Dice(state: 99)
let silence = nobody(&dice)
try keep(meetings.count, "silence", Double(silence.count) / rate, [], silence, rumble(silence.count, 0.0004, 1, &dice))
try JSONSerialization.data(withJSONObject: clips, options: [.prettyPrinted, .sortedKeys]).write(to: out.appendingPathComponent("gold.json"))

func keep(_ index: Int, _ kind: String, _ seconds: Double, _ turns: [[String: Any]], _ microphone: [Float], _ call: [Float]) throws {
    let id = String(format: "00000000-0000-4000-8000-%012d", index + 1)
    let folder = out.appendingPathComponent("library/\(id)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var tracks: [[String: Any]] = []
    for (source, sound) in [("microphone", microphone), ("systemAudio", call), ("mixed", zip(microphone, call).map(+))] {
        try save(sound, to: folder.appendingPathComponent(source + ".m4a"))
        tracks.append(["source": source, "fileName": source + ".m4a", "duration": seconds, "sampleRate": rate,
                       "channelCount": 1, "byteCount": 0, "segmentCount": 1])
    }
    let session: [String: Any] = ["id": id, "title": "Test \(kind)", "createdAt": "2026-12-31T10:00:00Z", "duration": seconds,
                                  "timeline": ["spans": []], "tracks": tracks, "pauseCount": 0, "transcript": []]
    try JSONSerialization.data(withJSONObject: session).write(to: folder.appendingPathComponent("session.json"))
    clips.append(["clip": String(format: "%02d", index + 1), "sessionID": id, "start": 0, "duration": seconds,
                  "stratum": kind, "turns": turns, "done": true])
    print("\(kind): \(Int(seconds))s, \(turns.count) lines, \(turns.reduce(0) { $0 + ($1["text"] as! String).split(separator: " ").count }) words")
}
