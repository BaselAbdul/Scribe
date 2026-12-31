import Foundation

/// How a transcript differs from what was really said.
public struct WordScore: Sendable, Codable, Equatable {
    public var referenceWords: Int
    public var substituted: Int
    public var missing: Int
    public var invented: Int

    public init(referenceWords: Int, substituted: Int, missing: Int, invented: Int) {
        self.referenceWords = referenceWords
        self.substituted = substituted
        self.missing = missing
        self.invented = invented
    }

    /// Errors per spoken word. Text produced from silence still counts, so this
    /// divides by one word rather than by none.
    public var errorRate: Double {
        Double(substituted + missing + invented) / Double(max(1, referenceWords))
    }

    /// Adds words, so a long clip weighs more than a short one.
    public static func + (a: WordScore, b: WordScore) -> WordScore {
        WordScore(referenceWords: a.referenceWords + b.referenceWords,
                  substituted: a.substituted + b.substituted,
                  missing: a.missing + b.missing,
                  invented: a.invented + b.invented)
    }
}

/// Measures a transcript against one a person corrected.
///
/// Script is not scored. This user reads Urdu in Nastaliq, one recogniser writes
/// Devanagari and another writes Latin, and whether the right words were heard is
/// a different question from which letters they were written in.
///
/// Known limit: یہ and وہ have no consonants left once vowels are gone, so one
/// taken for the other *across scripts* is not noticed.
public enum Scoring {

    // MARK: Words

    public static func words(reference: String, heard: String) -> WordScore {
        let truth = tokens(reference), guess = tokens(heard)
        var cost = Array(repeating: Array(repeating: 0, count: guess.count + 1),
                         count: truth.count + 1)
        for i in 0...truth.count { cost[i][0] = i }
        for j in 0...guess.count { cost[0][j] = j }
        for i in truth.indices {
            for j in guess.indices {
                cost[i + 1][j + 1] = min(cost[i][j + 1] + 1, cost[i + 1][j] + 1,
                                         cost[i][j] + (truth[i].matches(guess[j]) ? 0 : 1))
            }
        }
        var score = WordScore(referenceWords: truth.count, substituted: 0, missing: 0, invented: 0)
        var i = truth.count, j = guess.count
        while i > 0 || j > 0 {
            if i > 0, j > 0 {
                let same = truth[i - 1].matches(guess[j - 1])
                if cost[i][j] == cost[i - 1][j - 1] + (same ? 0 : 1) {
                    if !same { score.substituted += 1 }
                    i -= 1; j -= 1
                    continue
                }
            }
            if i > 0, cost[i][j] == cost[i - 1][j] + 1 {
                score.missing += 1; i -= 1
            } else {
                score.invented += 1; j -= 1
            }
        }
        return score
    }

    private struct Token {
        var text: String
        var script: TextScript
        var key: String

        func matches(_ other: Token) -> Bool {
            text == other.text || script != other.script && key == other.key
        }
    }

    private static func tokens(_ text: String) -> [Token] {
        let folded = String(String.UnicodeScalarView(
            text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.compactMap {
                // Vowel marks Urdu readers leave out, and invisible direction marks.
                if (0x064B...0x065F).contains($0.value) || $0.value == 0x0670 { return nil }
                if $0.properties.generalCategory == .format { return nil }
                return urduForms[$0] ?? $0
            }))
        return folded.split { character in
            !character.unicodeScalars.contains {
                $0.properties.isAlphabetic || $0.properties.numericType != nil
            }
        }.map { Token(text: String($0), script: TextScript.classify(String($0)),
                      key: SoundSkeleton.wordKey(String($0))) }
    }

    /// Letters an Arabic keyboard produces, as an Urdu one would.
    private static let urduForms: [Unicode.Scalar: Unicode.Scalar] = [
        "ي": "ی", "ى": "ی", "ك": "ک", "ه": "ہ", "ة": "ہ", "أ": "ا", "إ": "ا",
    ]

    // MARK: Speakers

    /// Share of real speaking time given to the wrong person or to nobody.
    ///
    /// The labels themselves mean nothing, so they are first matched to people in
    /// whichever way gives the best result overall.
    public static func speakerError(reference: [(ClosedRange<Double>, String)],
                                    heard: [(ClosedRange<Double>, String)]) -> Double {
        let spoken = reference.reduce(0) { $0 + $1.0.upperBound - $1.0.lowerBound }
        guard spoken > 0 else { return 0 }
        let people = Array(Set(reference.map(\.1))).sorted()

        // Matching everybody at once doubles in cost with each label, so only the
        // labels with the most speech take part. No real meeting has more.
        var talk: [String: Double] = [:]
        for (range, label) in heard { talk[label, default: 0] += range.upperBound - range.lowerBound }
        let labels = talk.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(12).map(\.key)

        let shared = people.map { person in
            labels.map { label in
                var total = 0.0
                for (a, who) in reference where who == person {
                    for (b, which) in heard where which == label {
                        total += max(0, min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound))
                    }
                }
                return total
            }
        }
        // best[used] is the most time explained with that set of labels taken.
        var best = [0: 0.0]
        for person in shared {
            var next = best
            for (used, total) in best {
                for (label, time) in person.enumerated() where used & (1 << label) == 0 && time > 0 {
                    next[used | 1 << label] = max(next[used | 1 << label] ?? 0, total + time)
                }
            }
            best = next
        }
        return max(0, 1 - (best.values.max() ?? 0) / spoken)
    }
}
