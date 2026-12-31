// make-music-clip.swift — verification helper.
//
// Renders instrumental music to a WAV, for the one Always Listening test that
// cannot be written any other way: proving that music playing through the
// computer does *not* hold a conversation open.
//
// That test needs music rather than a tone. `make-test-tone.swift` writes a
// steady sine, which is the right signal for "did the tap capture this exact
// frequency" and the wrong one here — a sine is trivially not speech, so a
// detector rejecting it proves nothing about the case that matters, which is
// real polyphonic music with harmony, note attacks and a rhythm that a
// speech detector could plausibly mistake for syllables.
//
// So this plays actual sampled instruments out of the sound bank macOS already
// ships for MIDI, through AVAudioUnitSampler, rendered offline. It is
// synthesised in the sense that nobody performed it, but the timbres are real
// recorded instruments and the material is harmonically and rhythmically
// structured. That is as close to "put a record on" as this machine can get
// without a music library on it, and it is honest about the gap.
//
// Build: swiftc -O -target arm64-apple-macos14.4 make-music-clip.swift -o make-music-clip
// Usage: make-music-clip <out.wav> [seconds]

import AVFoundation
import Foundation

let args = CommandLine.arguments
let outURL = URL(fileURLWithPath: args.count > 1 ? args[1] : "music.wav")
let seconds = args.count > 2 ? (Double(args[2]) ?? 60) : 60

let bank = URL(fileURLWithPath:
    "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
guard FileManager.default.fileExists(atPath: bank.path) else {
    FileHandle.standardError.write(Data("no GM sound bank at \(bank.path)\n".utf8))
    exit(1)
}

let sampleRate = 48_000.0
guard let renderFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                       sampleRate: sampleRate,
                                       channels: 2,
                                       interleaved: false) else { exit(1) }

let engine = AVAudioEngine()
let piano = AVAudioUnitSampler()
let bass = AVAudioUnitSampler()
engine.attach(piano)
engine.attach(bass)
engine.connect(piano, to: engine.mainMixerNode, format: nil)
engine.connect(bass, to: engine.mainMixerNode, format: nil)

// A chord progression with a walking bass under it. Four bars of two seconds,
// looped: Am – F – C – G, which is about as unmistakably musical as four chords
// get, and deliberately not a drone — the note attacks every half second are
// the part that could plausibly be mistaken for syllable onsets.
let progression: [(root: UInt8, chord: [UInt8])] = [
    (45, [57, 60, 64]),   // Am
    (41, [53, 57, 60]),   // F
    (36, [48, 52, 55]),   // C
    (43, [55, 59, 62]),   // G
]
// A melody over the top, so there is a single moving voice as well as the pad.
let melody: [UInt8] = [72, 76, 74, 72, 69, 72, 71, 69, 67, 72, 76, 79, 77, 76, 74, 72]

struct Event { let at: Double; let on: Bool; let note: UInt8; let velocity: UInt8; let bassVoice: Bool }
var events: [Event] = []

let barSeconds = 2.0
var t = 0.0
var melodyIndex = 0
var bar = 0
while t < seconds {
    let (root, chord) = progression[bar % progression.count]
    // Chord, held most of the bar.
    for note in chord {
        events.append(Event(at: t, on: true, note: note, velocity: 72, bassVoice: false))
        events.append(Event(at: t + barSeconds * 0.92, on: false, note: note, velocity: 0, bassVoice: false))
    }
    // Bass on the beat.
    for beat in 0..<2 {
        let at = t + Double(beat) * (barSeconds / 2)
        let note = beat == 0 ? root : root + 7
        events.append(Event(at: at, on: true, note: note, velocity: 88, bassVoice: true))
        events.append(Event(at: at + barSeconds * 0.45, on: false, note: note, velocity: 0, bassVoice: true))
    }
    // Melody, four notes to the bar.
    for step in 0..<4 {
        let at = t + Double(step) * (barSeconds / 4)
        let note = melody[melodyIndex % melody.count]
        melodyIndex += 1
        events.append(Event(at: at, on: true, note: note, velocity: 96, bassVoice: false))
        events.append(Event(at: at + barSeconds * 0.22, on: false, note: note, velocity: 0, bassVoice: false))
    }
    t += barSeconds
    bar += 1
}
events.sort { $0.at < $1.at }

do {
    try engine.enableManualRenderingMode(.offline, format: renderFormat, maximumFrameCount: 4096)
    try engine.start()
    // Loaded after the engine starts: the sampler needs a running graph to
    // resolve the bank, and loading first silently yields no sound.
    try piano.loadSoundBankInstrument(at: bank, program: 0,
                                      bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB),
                                      bankLSB: UInt8(kAUSampler_DefaultBankLSB))
    try bass.loadSoundBankInstrument(at: bank, program: 32,
                                     bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB),
                                     bankLSB: UInt8(kAUSampler_DefaultBankLSB))

    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false,
    ]
    // Scoped so the writer is released before the file is read back. An
    // AVAudioFile flushes its header on deallocation, so reading it while the
    // writer is still alive reports a zero-length file — the same trap
    // make-test-tone.swift documents, arrived at again from the other side.
    func renderClip() throws {
        let file = try AVAudioFile(forWriting: outURL, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            exit(1)
        }

        let totalFrames = AVAudioFramePosition(seconds * sampleRate)
        var rendered: AVAudioFramePosition = 0
        var nextEvent = 0
        // Small render blocks so MIDI events land within a few milliseconds of
        // where they belong; at 2048 frames that is 43 ms, which is inaudible
        // as timing error and keeps the loop cheap.
        let block: AVAudioFrameCount = 2048

        while rendered < totalFrames {
            let now = Double(rendered) / sampleRate
            while nextEvent < events.count, events[nextEvent].at <= now {
                let e = events[nextEvent]
                let voice = e.bassVoice ? bass : piano
                if e.on {
                    voice.startNote(e.note, withVelocity: e.velocity, onChannel: 0)
                } else {
                    voice.stopNote(e.note, onChannel: 0)
                }
                nextEvent += 1
            }
            let frames = AVAudioFrameCount(min(AVAudioFramePosition(block), totalFrames - rendered))
            let status = try engine.renderOffline(frames, to: buffer)
            guard status == .success else { break }
            try file.write(from: buffer)
            rendered += AVAudioFramePosition(buffer.frameLength)
        }
    }
    try renderClip()
    engine.stop()

    // Peak, so a clip that rendered silence — the failure mode when the sound
    // bank does not load — is reported here rather than discovered as a test
    // that mysteriously passed.
    let read = try AVAudioFile(forReading: outURL)
    guard let check = AVAudioPCMBuffer(pcmFormat: read.processingFormat,
                                       frameCapacity: AVAudioFrameCount(read.length)) else { exit(1) }
    try read.read(into: check)
    var peak: Float = 0
    if let data = check.floatChannelData {
        for ch in 0..<Int(check.format.channelCount) {
            for i in 0..<Int(check.frameLength) { peak = max(peak, abs(data[ch][i])) }
        }
    }
    print(String(format: "%@: %.1fs, peak %.3f", outURL.lastPathComponent,
                 Double(read.length) / read.fileFormat.sampleRate, peak))
    if peak < 0.001 {
        FileHandle.standardError.write(Data("rendered silence — the sound bank did not load\n".utf8))
        exit(1)
    }
} catch {
    FileHandle.standardError.write(Data("failed: \(error)\n".utf8))
    exit(1)
}
