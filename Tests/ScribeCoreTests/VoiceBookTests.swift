import Foundation
import Testing
@testable import ScribeCore

/// Knowing a voice again. Off unless the user asks for it.
@Suite("VoiceBook")
struct VoiceBookTests {
    static let rishi: [Float] = [1, 0, 0, 0.1], tara: [Float] = [0, 1, 0, 0.1], close: [Float] = [0.95, 0.12, 0.05, 0.1], between: [Float] = [0.7, 0.7, 0, 0.1]
    let session = UUID()

    @Test("A named voice is suggested the next time it is heard, and only suggested")
    func suggests() {
        var book = VoiceBook()
        book.heard(["speaker-1": Self.rishi, "speaker-2": Self.tara], in: session)
        book.named("speaker-1", "Rishi", in: session)
        let next = UUID()
        book.heard(["speaker-4": Self.close], in: next)
        #expect(book.suggestion(for: "speaker-4", in: next) == "Rishi")
        #expect(book.suggestion(for: "speaker-2", in: session) == nil)
    }

    @Test("A voice between two names is given neither")
    func between() {
        var book = VoiceBook()
        book.heard(["a": Self.rishi, "b": Self.tara], in: session)
        book.named("a", "Rishi", in: session); book.named("b", "Tara", in: session)
        let next = UUID()
        book.heard(["c": Self.between], in: next)
        #expect(book.suggestion(for: "c", in: next) == nil)
    }

    @Test("Forgetting somebody removes their voice everywhere, and forgetting all leaves nothing")
    func forgets() throws {
        var book = VoiceBook()
        book.heard(["a": Self.rishi], in: session)
        book.named("a", "Rishi", in: session)
        book.forget("Rishi")
        book.heard(["b": Self.close], in: UUID())
        #expect(book.names.isEmpty && book.suggestion(for: "a", in: session) == nil)
        #expect(try !String(decoding: JSONEncoder().encode(book), as: UTF8.self).contains("Rishi"))
    }

    @Test("Voices nobody has named are let go of after a while")
    func bounded() {
        var book = VoiceBook()
        let ids = (0..<30).map { _ in UUID() }
        for id in ids { book.heard(["a": Self.rishi], in: id) }
        book.named("a", "Rishi", in: ids[0])
        #expect(book.names.isEmpty, "the oldest are gone")
        book.named("a", "Rishi", in: ids[29])
        #expect(book.names == ["Rishi"])
    }

    @Test("Voice prints are averaged by how long each was speaking, and turns without one are passed over")
    func averaging() {
        let turns = [VoiceTurn(start: 0, end: 9, voiceID: "a", source: .systemAudio, print: [1, 0]), VoiceTurn(start: 10, end: 11, voiceID: "a", source: .systemAudio, print: [0, 1]),
                     VoiceTurn(start: 12, end: 13, voiceID: "a", source: .systemAudio), VoiceTurn(start: 12, end: 20, voiceID: "someone", source: .systemAudio, print: [1, 1])]
        let prints = VoiceBook.prints(of: turns)
        #expect(prints.keys.sorted() == ["a"] && abs(prints["a"]![0] - 0.9) < 0.001 && abs(prints["a"]![1] - 0.1) < 0.001)
    }

    @Test("A result without voices reads as before, and says nothing about them")
    func optional() throws {
        let plain = DeepResult(sessionID: session, segments: [], people: [], spans: [])
        #expect(try !String(decoding: plain.encoded(), as: UTF8.self).contains("voices") && DeepResult.read(from: plain.encoded()).voices == nil)
    }
}
