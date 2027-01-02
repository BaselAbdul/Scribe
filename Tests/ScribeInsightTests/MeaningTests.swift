import Foundation
import Testing
import ScribeCore
@testable import ScribeMind

/// Search by what was meant, in the words and in the sound itself.
@Suite("Meaning")
struct MeaningTests {
    /// Three directions stand for three subjects.
    struct Fake: MeaningModel {
        func words(_ texts: [String]) async throws -> [[Float]] { texts.map { $0.contains("budget") || $0.contains("money") ? [1, 0, 0] : $0.contains("launch") ? [0, 1, 0] : [0, 0, 1] } }
        func sounds(_ clips: [Data]) async throws -> [[Float]] { clips.map { $0.count == 1 ? [1, 0, 0] : [0, 0, 1] } }
    }
    static func session(_ lines: [(String, Double)]) -> Session {
        Session(duration: 600, tracks: [], transcript: lines.map { TranscriptSegment(text: $0.0, startMediaTime: $0.1, endMediaTime: $0.1 + 3, source: .mixed) })
    }

    @Test("Short lines beside each other are one piece, and a pause begins a new one")
    func pieces() {
        let pieces = MeaningPiece.cut(Self.session([("we talked", 0), ("about the budget", 3.5), ("and the", 7), ("launch", 11), ("far away", 60), ("  ", 70)]).transcript)
        #expect(pieces.map(\.text) == ["we talked about the budget and the", "launch", "far away"] && pieces[0].end <= 12 && pieces[0].start == 0)
    }

    @Test("What is kept beside a meeting is small, opens again, and is out of date when the transcript changes")
    func file() throws {
        let vectors = MeetingMeaning(fingerprint: "f", pieces: [.init(start: 1.5, end: 9, words: (0..<256).map { Float($0) / 256 }, sound: nil), .init(start: 20, end: 30, words: [Float](repeating: 0.5, count: 256), sound: [Float](repeating: -0.25, count: 256))])
        let data = vectors.encoded()
        #expect(data.count < 2 * 2 * 256 * 2 + 200)
        let again = try #require(MeetingMeaning(data))
        #expect(again.fingerprint == "f" && again.pieces.count == 2 && again.pieces[0].sound == nil && again.pieces[1].sound != nil)
        #expect(zip(again.pieces[0].words, vectors.pieces[0].words).allSatisfy { abs($0 - $1) < 0.001 } && again.pieces[1].start == 20)
        #expect(MeetingMeaning(Data("rubbish".utf8)) == nil && MeetingMeaning(data.dropLast(7)) == nil)
    }

    @Test("It finds what was meant, and says when only the sound fits")
    func search() async throws {
        let one = UUID(), two = UUID(), index = MeaningIndex(model: Fake())
        await index.put(MeetingMeaning(fingerprint: "a", pieces: [.init(start: 0, end: 5, words: [1, 0, 0], sound: nil), .init(start: 10, end: 15, words: [0, 1, 0], sound: nil)]), for: one)
        await index.put(MeetingMeaning(fingerprint: "b", pieces: [.init(start: 30, end: 35, words: [0, 0, 1], sound: [1, 0, 0])]), for: two)
        let places = try await index.search("how much money is left", limit: 5)
        #expect(places.first?.sessionID == one && places.first?.start == 0 && places.first?.isBySound == false)
        #expect(places.contains { $0.sessionID == two && $0.isBySound })
        #expect(try await index.search("how much money is left", in: [two], limit: 5).map(\.sessionID) == [two])
        await index.remove(one)
        #expect(try await index.search("money", limit: 5).allSatisfy { $0.sessionID == two })
    }

    @Test("Long numbers are cut to the first 256 and made one long again")
    func short() {
        let vector = MeetingMeaning.short((0..<768).map { _ in Float(2) })
        #expect(vector.count == 256 && abs(vector.reduce(0) { $0 + $1 * $1 } - 1) < 0.001)
        #expect(MeetingMeaning.short([0, 0, 0]) == [0, 0, 0])
    }
}
