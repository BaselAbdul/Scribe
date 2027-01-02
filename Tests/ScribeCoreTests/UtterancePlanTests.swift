import Foundation
import Testing
@testable import ScribeCore

/// Cutting a track into pieces to recognise, and admitting what was skipped.
@Suite("UtterancePlan")
struct UtterancePlanTests {

    static let hop = 0.02

    func loudness(_ duration: Double, loud: [ClosedRange<Double>] = [], at level: Float = -25,
                  floor: Float = -65) -> [Float] {
        (0..<Int(duration / Self.hop)).map { index in
            let time = Double(index) * Self.hop
            return loud.contains { $0.contains(time) } ? level : floor
        }
    }

    func turn(_ start: Double, _ end: Double, _ voice: String = "you") -> VoiceTurn {
        VoiceTurn(start: start, end: end, voiceID: voice, source: .microphone)
    }

    /// The promise the whole coverage display rests on.
    /// A piece that began seven seconds before its first word put the answer before the
    /// question.
    @Test("A piece begins where somebody begins to speak, and never loses a soft start")
    func tightened() {
        // Two seconds of a café, a soft word, loud speech, and the café again.
        let loudness = [Float](repeating: -52, count: 100) + [Float](repeating: -42, count: 20) + [Float](repeating: -28, count: 150) + [Float](repeating: -51, count: 130)
        let piece = PlannedUtterance(start: 10, end: 18, speakerID: "a", source: .systemAudio)
        let tight = UtterancePlan.tightened(piece, loudness: [Float](repeating: -60, count: 500) + loudness, hop: 0.02)
        #expect(abs(tight.start - 11.75) < 0.05 && abs(tight.end - 15.65) < 0.05)
        // Other tables talking, twelve decibels below.
        let cafe = [Float](repeating: -60, count: 500) + (0..<350).map { Float(-36 + $0 % 5) } + [Float](repeating: -22, count: 50)
        #expect(UtterancePlan.tightened(PlannedUtterance(start: 10, end: 18, speakerID: "a", source: .systemAudio), loudness: cafe, hop: 0.02).start > 16.5)
        // All of one loudness: nothing to go by, so nothing is taken.
        #expect(UtterancePlan.tightened(piece, loudness: [Float](repeating: -50, count: 1_000), hop: 0.02) == piece)
        // A click does not count as somebody speaking.
        var clicks = [Float](repeating: -60, count: 1_000); clicks[520] = -20; for index in 600..<700 { clicks[index] = -30 }
        #expect(UtterancePlan.tightened(piece, loudness: clicks, hop: 0.02).start > 11.5)
    }

    @Test("Every moment is accounted for exactly once", arguments: 0..<200)
    func spansTile(seed: Int) {
        var state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 1
        func random(_ top: Double) -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(UInt64(1) << 31) * top
        }
        let duration = 0.5 + random(180)
        let turns = (0..<Int(random(12))).map { _ -> VoiceTurn in
            let start = random(duration)
            // Some run past the end, as a diarizer's last window does.
            return turn(start, start + random(40), ["you", "speaker-1"][Int(random(2))])
        }
        let sound = (0..<Int(duration / Self.hop)).map { _ in Float(-70 + random(50)) }
        let plan = UtterancePlan.make(turns: turns, loudness: sound, hop: Self.hop, duration: duration)

        #expect(plan.spans.first?.start == 0)
        #expect(plan.spans.last?.end == duration)
        for (a, b) in zip(plan.spans, plan.spans.dropFirst()) { #expect(a.end == b.start) }
        #expect(plan.spans.allSatisfy { $0.end > $0.start })
        for piece in plan.utterances {
            #expect(piece.start >= 0 && piece.end <= duration)
            #expect(piece.end - piece.start <= UtterancePlan.longest + 0.001)
            #expect(piece.end > piece.start)
        }
        for turn in turns where turn.start < duration - 0.05 && turn.end - turn.start > 0.05 {
            let middle = (turn.start + min(turn.end, duration)) / 2
            #expect(plan.utterances.contains { $0.start <= middle && middle <= $0.end })
        }
    }

    @Test("A long turn is cut where it is quietest")
    func cutsAtThePause() throws {
        var sound = loudness(20, loud: [0...20])
        for index in Int(8.5 / Self.hop)..<Int(8.7 / Self.hop) { sound[index] = -60 }
        let plan = UtterancePlan.make(turns: [turn(0, 20)], loudness: sound, hop: Self.hop, duration: 20)
        #expect(plan.utterances.count == 2)
        let cut = try #require(plan.utterances.first?.end)
        #expect((8.5...8.7).contains(cut))
        #expect(plan.utterances[1].start == cut)
    }

    /// Voice detection misses quiet people. Their words are recognised anyway,
    /// with nobody's name on them.
    @Test("Sound that no voice was assigned to is still listened to")
    func unclaimedSoundIsNotSilence() throws {
        let plan = UtterancePlan.make(turns: [turn(0, 4)], loudness: loudness(20, loud: [0...4, 10...13]),
                                      hop: Self.hop, duration: 20)
        let stray = try #require(plan.utterances.first { $0.start > 5 })
        #expect(stray.speakerID == nil)
        #expect(stray.start <= 10.05 && stray.end >= 12.9)
        #expect(plan.spans.contains { $0.kind == .noSpeech && $0.start < 7 && $0.end > 7 })
    }

    @Test("Hiss on a track nobody used is silence")
    func faintNoiseIsSilence() {
        let plan = UtterancePlan.make(turns: [], loudness: loudness(20, loud: [5...9], at: -75, floor: -110),
                                      hop: Self.hop, duration: 20)
        #expect(plan.utterances.isEmpty)
        #expect(plan.spans == [SpeechSpan(start: 0, end: 20, kind: .noSpeech)])
    }

    @Test("One word is given enough room to be heard")
    func shortTurnsGrow() throws {
        let plan = UtterancePlan.make(turns: [turn(5, 5.3)], loudness: loudness(20, loud: [5...5.3]),
                                      hop: Self.hop, duration: 20)
        let piece = try #require(plan.utterances.first)
        #expect(plan.utterances.count == 1)
        #expect(piece.start < 5 && piece.end > 5.3)
        #expect(abs(piece.end - piece.start - 1) < 0.001)
    }

    /// There is one sound on a track. Two pieces over the same second would write
    /// its words down twice, once under each name.
    @Test("People who take turns are cut into pieces that take turns", arguments: 0..<100)
    func piecesDoNotOverlap(seed: Int) {
        var state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 7
        func random(_ top: Double) -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(UInt64(1) << 31) * top
        }
        var turns: [VoiceTurn] = [], clock = random(2)
        while clock < 55 {
            let end = clock + 0.15 + random(seed % 2 == 0 ? 1 : 16)
            turns.append(turn(clock, end, ["you", "speaker-1", "speaker-2"][Int(random(3))]))
            clock = end + random(0.6)
        }
        let plan = UtterancePlan.make(turns: turns, loudness: loudness(60, loud: turns.map { $0.start...$0.end }),
                                      hop: Self.hop, duration: 60)
        for (a, b) in zip(plan.utterances, plan.utterances.dropFirst()) {
            #expect(b.start >= a.end - 0.0001)
        }
    }

    @Test("Breaths inside one person's turn do not split it")
    func shortGapsJoin() {
        let plan = UtterancePlan.make(turns: [turn(0, 3), turn(3.2, 6)], loudness: loudness(10, loud: [0...6]),
                                      hop: Self.hop, duration: 10)
        #expect(plan.utterances.count == 1)
        #expect(plan.utterances.first?.speakerID == "you")
    }

    /// Recognisers do much better on a sentence than on the halves of one, and
    /// every piece costs the same however short it is.
    @Test("A pause for thought does not split a sentence")
    func pausesForThoughtJoin() {
        #expect(UtterancePlan.joiningThoughts([piece(0, 3), piece(3.8, 6)],
                                              languages: [.english, .english]).count == 1)
    }

    @Test("Unless somebody else spoke in it")
    func interruptionsSplit() {
        let plan = UtterancePlan.make(turns: [turn(0, 3), turn(3.1, 3.7, "speaker-1"), turn(3.8, 6)],
                                      loudness: loudness(10, loud: [0...6]), hop: Self.hop, duration: 10)
        #expect(plan.utterances.map(\.speakerID) == ["you", "speaker-1", "you"])
    }

    @Test("A real silence still ends a line")
    func silencesSplit() {
        let plan = UtterancePlan.make(turns: [turn(0, 3), turn(4.5, 6)], loudness: loudness(10, loud: [0...3, 4.5...6]),
                                      hop: Self.hop, duration: 10)
        #expect(plan.utterances.count == 2)
    }

    /// Real meetings are full of this. Splitting here once cut one ten-minute call
    /// into twice as many pieces, most of them too short to understand.
    @Test("Somebody talking over a person does not break that person's sentence")
    func talkingOverDoesNotSplit() {
        let plan = UtterancePlan.make(turns: [turn(0, 3), turn(2.5, 5, "speaker-1"), turn(3.2, 6)],
                                      loudness: loudness(10, loud: [0...6]), hop: Self.hop, duration: 10)
        #expect(plan.utterances.map(\.speakerID) == ["you", "speaker-1"])
        #expect(plan.utterances.first?.end == 6)
        let joined = UtterancePlan.joiningThoughts([piece(0, 3), piece(2.5, 5, "speaker-1"), piece(3.6, 6)],
                                                   languages: [nil, nil, nil])
        #expect(joined.count == 2)
    }

    // MARK: Joining by language

    func piece(_ start: Double, _ end: Double, _ speaker: String? = "you") -> PlannedUtterance {
        PlannedUtterance(start: start, end: end, speakerID: speaker, source: .microphone)
    }

    /// One line in two languages comes back half translated.
    @Test("A pause where the language changes stays a break")
    func languageChangesSplit() {
        let joined = UtterancePlan.joiningThoughts([piece(0, 3), piece(3.6, 6), piece(6.7, 9)],
                                                   languages: [.english, .hindustani, .hindustani])
        #expect(joined.map(\.start) == [0, 3.6])
        #expect(joined.map(\.end) == [3, 9])
    }

    @Test("Not being able to tell the language is no reason to break a sentence")
    func unknownLanguageJoins() {
        #expect(UtterancePlan.joiningThoughts([piece(0, 3), piece(3.6, 4.6), piece(5, 8)],
                                              languages: [.english, nil, .english]).count == 1)
        // What is known carries over what is not.
        #expect(UtterancePlan.joiningThoughts([piece(0, 3), piece(3.6, 4.6), piece(5, 8)],
                                              languages: [.english, nil, .hindustani]).count == 2)
    }

    @Test("People, silences and long lines still break")
    func otherBreaks() {
        #expect(UtterancePlan.joiningThoughts([piece(0, 3), piece(3.6, 6, "speaker-1")], languages: [nil, nil]).count == 2)
        #expect(UtterancePlan.joiningThoughts([piece(0, 3), piece(4.2, 6)], languages: [nil, nil]).count == 2)
        #expect(UtterancePlan.joiningThoughts([piece(0, 7), piece(7.5, 13)], languages: [nil, nil]).count == 2)
        #expect(UtterancePlan.joiningThoughts([piece(0, 3), piece(3.1, 3.6, "speaker-1"), piece(3.8, 6)],
                                              languages: [nil, nil, nil]).count == 3)
        #expect(UtterancePlan.joiningThoughts([piece(0, 1, nil), piece(1.5, 3, nil)], languages: [nil, nil]).count == 2)
        #expect(UtterancePlan.joiningThoughts([], languages: []).isEmpty)
    }

    // MARK: What is left of an echo

    @Test("A faint trace of the call is not the user speaking")
    func residueIsDropped() {
        let spoken = [piece(0, 4), piece(10, 14), piece(20, 23)], trace = piece(6, 7), murmur = piece(30, 31)
        let levels: [Double: Float] = [0: -21, 10: -24, 20: -22, 6: -44, 30: -44]
        let kept = UtterancePlan.droppingResidue(spoken + [trace, murmur],
                                                 level: { levels[$0.start]! },
                                                 callShare: { $0.start == 6 ? 0.9 : 0 })
        // The murmur is as faint, but nobody else was speaking, so it was somebody.
        #expect(kept.map(\.start) == [0, 10, 20, 30])
    }

    @Test("Speaking up while somebody else talks is kept")
    func talkingOverIsKept() {
        let all = [piece(0, 4), piece(6, 7)]
        #expect(UtterancePlan.droppingResidue(all, level: { $0.start == 0 ? -21 : -27 }, callShare: { _ in 1 }).count == 2)
        #expect(UtterancePlan.droppingResidue([], level: { _ in 0 }, callShare: { _ in 1 }).isEmpty)
    }

    @Test("Audio is taken with a little either side, inside the recording")
    func padding() {
        let piece = PlannedUtterance(start: 0.1, end: 9.95, speakerID: nil, source: .mixed)
        #expect(piece.audioRange(within: 10) == 0...10)
        let middle = PlannedUtterance(start: 4, end: 6, speakerID: nil, source: .mixed)
        #expect(abs(middle.audioRange(within: 10).lowerBound - 3.85) < 0.0001)
    }

    // MARK: Two tracks, one meeting

    @Test("Silence is only silence when both sides were silent")
    func tracksCombine() {
        let you = [SpeechSpan(start: 0, end: 5, kind: .speech), SpeechSpan(start: 5, end: 10, kind: .noSpeech)]
        let them = [SpeechSpan(start: 0, end: 7, kind: .noSpeech), SpeechSpan(start: 7, end: 10, kind: .speech)]
        #expect(SpeechSpan.combine([you, them], duration: 10) == [
            SpeechSpan(start: 0, end: 5, kind: .speech),
            SpeechSpan(start: 5, end: 7, kind: .noSpeech),
            SpeechSpan(start: 7, end: 10, kind: .speech),
        ])
    }

    @Test("A stretch that could not be read is never hidden by the other side")
    func failureShows() {
        let a = [SpeechSpan(start: 0, end: 10, kind: .speech)]
        let b = [SpeechSpan(start: 0, end: 4, kind: .failed), SpeechSpan(start: 4, end: 10, kind: .speech)]
        #expect(SpeechSpan.combine([a, b], duration: 10).first == SpeechSpan(start: 0, end: 4, kind: .failed))
        #expect(SpeechSpan.combine([], duration: 3) == [SpeechSpan(start: 0, end: 3, kind: .noSpeech)])
    }
}
