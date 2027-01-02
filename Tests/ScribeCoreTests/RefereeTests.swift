import Testing
@testable import ScribeCore

/// In which language a second opinion is asked for. Asked in the wrong one, Whisper answers all
/// the same, sure of itself, with sentences that nobody said.
@Suite struct RefereeTests {
    @Test func whatWasReadDecides() {
        #expect(Referee.languages(reading: .english, sound: .hindustani) == [.english])
        #expect(Referee.languages(reading: .hindi, sound: .english) == [.urdu])
    }

    @Test func whereNothingWasReadTheSoundDecides() {
        #expect(Referee.languages(reading: nil, sound: .english) == [.english])
        #expect(Referee.languages(reading: nil, sound: .hindustani) == [.urdu])
    }

    @Test func whereNobodyKnowsBothAreAsked() { #expect(Referee.languages(reading: nil, sound: nil) == [.english, .urdu]) }
}
