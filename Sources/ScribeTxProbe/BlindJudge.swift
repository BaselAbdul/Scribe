import Foundation
import ScribeCore
import ScribeMind
import ScribeTranscribe

/// The ear test without a person: two judges that had no part in writing either version say which
/// of the two fits what was said.
///
/// One hears the sound and never learns who wrote what. It is the model that the search uses, which
/// puts a sentence near the sound of it. The other reads both versions, once in each order, and says
/// which a person is more likely to have said. How far either can be believed is measured first, on
/// the invented meetings whose every word is known. On real ones only numbers are printed.
enum BlindJudge {
    private struct Verdict: Decodable { var choice: String }

    static func run(_ folder: URL, old: String, new: String) async throws {
        func read<T: Decodable>(_ type: T.Type, _ file: String) throws -> T { try JSONDecoder().decode(type, from: Data(contentsOf: folder.appendingPathComponent(file))) }
        let clips = try read([GoldSet.Clip].self, "gold.json"), before = try read(GoldSet.Hypothesis.self, "heard-\(old).json"), after = try read(GoldSet.Hypothesis.self, "heard-\(new).json")
        let isKnown = FileManager.default.fileExists(atPath: folder.appendingPathComponent("library").path)
        let meaning = OllamaMeaning(), reader = OllamaClient()
        var sound = Tally(), words = Tally(), both = Tally()

        for clip in clips where !clip.turns.isEmpty {
            let parts = EarTestPlan.stretches(old: (before[clip.clip] ?? []).map { ($0.start, $0.end, $0.text) }, new: (after[clip.clip] ?? []).map { ($0.start, $0.end, $0.text) })
                .filter { part in
                    (1.5...13).contains(part.end - part.start) && max(part.old.split(separator: " ").count, part.new.split(separator: " ").count) >= 4
                        && !part.old.isEmpty && !part.new.isEmpty && SoundSkeleton.make(part.old) != SoundSkeleton.make(part.new)
                }
            guard !parts.isEmpty else { continue }
            let recorded = isKnown ? folder.appendingPathComponent("library/\(clip.sessionID.uuidString)/mixed.m4a") : folder.appendingPathComponent("audio/\(clip.clip)-mixed.wav")
            for part in parts {
                // In the same letters, or it would be the alphabet that is judged.
                let a = RomanLetters.write(part.old, like: "a"), b = RomanLetters.write(part.new, like: "a")
                guard a != b else { continue }
                let samples = try GoldSet.read(recorded, from: max(0, part.start - 0.15), seconds: part.end - part.start + 0.3)
                let heard = try await meaning.sounds([wave(samples)])[0], written = try await meaning.words([a, b].map { "title: none | text: " + $0 })
                let bySound = Double(likeness(heard, written[1]) - likeness(heard, written[0]))

                var byWords = 0.0
                for newIsFirst in [true, false] {
                    let first = newIsFirst ? b : a, second = newIsFirst ? a : b
                    let user = "First:\n\(first)\n\nSecond:\n\(second)"
                    let data = try await reader.reply(system: "Two machines listened to the same few seconds of a work meeting in English, Hindi and Urdu, often mixed, and wrote down what they heard, in Latin letters. At least one made mistakes. Say which version is more likely what the person really said: words that exist, that fit together and that make sense in a meeting. Do not prefer a version for being longer, shorter or more formal. Answer \"first\", \"second\" or \"same\".",
                                                      user: user, schema: #"{"type":"object","properties":{"choice":{"type":"string","enum":["first","second","same"]}},"required":["choice"]}"#, window: 4096)
                    let choice = (try? JSONDecoder().decode(Verdict.self, from: data))?.choice
                    if choice == "first" { byWords += newIsFirst ? 1 : -1 } else if choice == "second" { byWords += newIsFirst ? -1 : 1 }
                }

                var truth = 0.0
                if isKnown {
                    let said = clip.turns.filter { let middle = ($0.start + $0.end) / 2; return middle > part.start && middle < part.end }.map(\.text).joined(separator: " ")
                    guard !said.isEmpty else { continue }
                    truth = Scoring.words(reference: said, heard: part.old).errorRate - Scoring.words(reference: said, heard: part.new).errorRate
                }
                sound.add(bySound, truth, certain: 0.01); words.add(byWords, truth, certain: 1.5)
                // Together only where neither contradicts the other.
                let agreed = bySound * byWords > 0 ? bySound : byWords == 0 && abs(bySound) > 0.02 ? bySound : 0
                both.add(agreed, truth, certain: 0)
            }
        }
        await reader.unload()
        print("\(old) against \(new), \(sound.all) stretches that differ\(isKnown ? ", whose words are known" : "")")
        sound.say("by the sound", isKnown); words.say("by the words", isKnown); both.say("where both agree", isKnown)
    }

    private struct Tally {
        var all = 0, new = 0, old = 0, right = 0, wrong = 0
        mutating func add(_ opinion: Double, _ truth: Double, certain: Double) {
            all += 1
            guard abs(opinion) > certain else { return }
            if opinion > 0 { new += 1 } else { old += 1 }
            if truth != 0 { if (truth > 0) == (opinion > 0) { right += 1 } else { wrong += 1 } }
        }
        func say(_ title: String, _ isKnown: Bool) {
            let decided = new + old, share = decided > 0 ? Double(new) / Double(decided) : 0
            // Wilson, 95 in 100.
            let n = Double(max(1, decided)), z = 1.96, middle = (share + z * z / (2 * n)) / (1 + z * z / n), around = z * (share * (1 - share) / n + z * z / (4 * n * n)).squareRoot() / (1 + z * z / n)
            print(title.padding(toLength: 18, withPad: " ", startingAt: 0) + String(format: "new %3d  old %3d  neither %3d   the new one in %.0f%% (%.0f to %.0f%%)", new, old, all - decided, 100 * share, 100 * (middle - around), 100 * (middle + around))
                  + (isKnown ? "   and is right in \(right) of \(right + wrong)" : ""))
        }
    }

    private static func likeness(_ a: [Float], _ b: [Float]) -> Float {
        var ab: Float = 0, aa: Float = 0, bb: Float = 0
        for (x, y) in zip(a, b) { ab += x * y; aa += x * x; bb += y * y }
        return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : 0
    }

    private static func wave(_ samples: [Float]) -> Data {
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: "RIFF".utf8); put(UInt32(36 + samples.count * 2)); data.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(16_000)); put(UInt32(32_000)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: "data".utf8); put(UInt32(samples.count * 2))
        for s in samples { put(Int16(max(-1, min(1, s)) * 32_767)) }
        return data
    }
}
