import Foundation

/// A few seconds of a meeting, and what two versions of Scribe heard in it.
public struct EarPair: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var meeting: String
    /// Beside the file this is in.
    public var audio: String
    public var start, end: Double
    public var old, new: String

    public init(id: String, meeting: String, audio: String, start: Double, end: Double, old: String, new: String) {
        self.id = id
        self.meeting = meeting
        self.audio = audio
        self.start = start
        self.end = end
        self.old = old
        self.new = new
    }
}

public struct EarRound: Codable, Sendable, Equatable {
    public var name: String
    public var pairs: [EarPair]
    public init(name: String, pairs: [EarPair]) { self.name = name; self.pairs = pairs }
}

public enum EarAnswer: String, Codable, Sendable { case old, new, bothFine, bothWrong }

/// Which clips are asked about, and which version is called A.
public enum EarTestPlan {
    public static let enough = 30, most = 50

    public struct Question: Sendable, Equatable {
        public var pair: EarPair
        public var newIsFirst: Bool
        /// Both in the same alphabet, or the choice would be between alphabets.
        public var first: String { newIsFirst ? spelled(pair.new, pair.old) : spelled(pair.old, pair.new) }
        public var second: String { newIsFirst ? spelled(pair.old, pair.new) : spelled(pair.new, pair.old) }
        private func spelled(_ text: String, _ other: String) -> String { RomanLetters.write(text, like: other) }
    }

    /// The same questions in the same order for the same seed, so that a test that was left
    /// half way goes on where it was.
    public static func make(pairs: [EarPair], seed: UInt64) -> [Question] {
        var dice = Dice(state: seed)
        let fit = pairs.filter { pair in
            let words = [pair.old, pair.new].map { $0.split(whereSeparator: \.isWhitespace).count }
            return (1.5...13).contains(pair.end - pair.start) && words.max()! >= 4 && SoundSkeleton.make(pair.old) != SoundSkeleton.make(pair.new)
                && RomanLetters.write(pair.old, like: pair.new) != RomanLetters.write(pair.new, like: pair.old)
        }.sorted { $0.id < $1.id }.shuffled(using: &dice)
        // Two from each meeting first, and more only when those run out.
        var turn: [String: Int] = [:]
        let ordered = fit.enumerated().map { index, pair -> (round: Int, index: Int, pair: EarPair) in
            turn[pair.meeting, default: 0] += 1
            return ((turn[pair.meeting]! - 1) / 2, index, pair)
        }.sorted { ($0.round, $0.index) < ($1.round, $1.index) }.prefix(most)
        // Half and half in every ten, in an order nobody can guess.
        var sides: [Bool] = []
        while sides.count < ordered.count {
            let left = min(10, ordered.count - sides.count), extra = left % 2 == 1 && Bool.random(using: &dice) ? 1 : 0
            sides += (0..<left).map { $0 < left / 2 + extra }.shuffled(using: &dice)
        }
        return zip(ordered, sides).map { Question(pair: $0.pair, newIsFirst: $1) }
    }

    public typealias Heard = (start: Double, end: Double, text: String)

    /// Cuts the same sound where neither version is in the middle of a line.
    public static func stretches(old: [Heard], new: [Heard]) -> [(start: Double, end: Double, old: String, new: String)] {
        let all = (old.map { ($0, true) } + new.map { ($0, false) }).sorted { $0.0.start < $1.0.start }
        var out: [(start: Double, end: Double, old: String, new: String)] = []
        for (line, isOld) in all {
            if let last = out.last, line.start < last.end { out[out.count - 1].end = max(last.end, line.end) } else { out.append((line.start, line.end, "", "")) }
            let index = out.count - 1
            if isOld { out[index].old += (out[index].old.isEmpty ? "" : " ") + line.text } else { out[index].new += (out[index].new.isEmpty ? "" : " ") + line.text }
        }
        return out
    }

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}

public struct EarTestResult: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable { case new, old, same, more }

    /// The share of choices that went to the new version, and the range it is likely to be in.
    public var preferred, low, high, bothWrong: Double
    public var decided, answered: Int

    public init(_ answers: [EarAnswer]) {
        let new = answers.count { $0 == .new }, n = Double(new + answers.count { $0 == .old })
        answered = answers.count
        decided = Int(n)
        bothWrong = answers.isEmpty ? 0 : Double(answers.count { $0 == .bothWrong }) / Double(answers.count)
        guard n > 0 else { (preferred, low, high) = (0, 0, 1); return }
        // Wilson's interval, which stays honest for few answers.
        let p = Double(new) / n, z = 1.96, d = 1 + z * z / n, middle = (p + z * z / (2 * n)) / d
        let half = z * (p * (1 - p) / n + z * z / (4 * n * n)).squareRoot() / d
        (preferred, low, high) = (p, middle - half, middle + half)
    }

    public var verdict: Verdict {
        if decided >= EarTestPlan.enough || answered >= EarTestPlan.most {
            if low > 0.5 { return .new }
            if high < 0.5 { return .old }
        }
        return answered >= EarTestPlan.most ? .same : .more
    }
}

/// One test with its answers, in a folder of its own. Nothing in it leaves the Mac.
public struct EarTest: Sendable {
    public enum Choice: Sendable { case first, second, bothFine, bothWrong }

    public let folder: URL
    public let round: EarRound
    public let questions: [EarTestPlan.Question]
    private var answers: [String: EarAnswer]
    private var file: URL { folder.appendingPathComponent("answers-\(round.name).json") }

    public static func open(_ folder: URL) -> EarTest? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("round.json")), let round = try? JSONDecoder().decode(EarRound.self, from: data) else { return nil }
        let questions = EarTestPlan.make(pairs: round.pairs, seed: round.name.utf8.reduce(7) { $0 &* 31 &+ UInt64($1) })
        var test = EarTest(folder: folder, round: round, questions: questions, answers: [:])
        if let data = try? Data(contentsOf: test.file) { test.answers = (try? JSONDecoder().decode([String: EarAnswer].self, from: data)) ?? [:] }
        return questions.isEmpty ? nil : test
    }

    public var answered: Int { questions.count { answers[$0.pair.id] != nil } }
    public var next: EarTestPlan.Question? { isFinished ? nil : questions.first { answers[$0.pair.id] == nil } }
    public var result: EarTestResult { EarTestResult(questions.compactMap { answers[$0.pair.id] }) }
    public var isFinished: Bool { answered == questions.count || result.verdict != .more }

    public mutating func answer(_ choice: Choice) throws {
        guard let question = next else { return }
        answers[question.pair.id] = switch choice {
        case .first: question.newIsFirst ? .new : .old
        case .second: question.newIsFirst ? .old : .new
        case .bothFine: .bothFine
        case .bothWrong: .bothWrong
        }
        try JSONEncoder().encode(answers).write(to: file, options: .atomic)
    }
}
