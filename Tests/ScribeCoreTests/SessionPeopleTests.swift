import Foundation
import Testing
@testable import ScribeCore

/// Saying who somebody is.
@Suite("Naming people")
struct SessionPeopleTests {

    func session() -> Session {
        var session = Session()
        session.people = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1")]
        return session
    }

    @Test("A name goes to one person and is trimmed")
    func naming() {
        var session = session()
        session.namePerson("speaker-1", as: "  Sana ")
        #expect(session.people?.map(\.displayName) == ["You", "Sana"])
    }

    @Test("Clearing a name brings the description back")
    func clearing() {
        var session = session()
        session.namePerson("speaker-1", as: "Sana")
        session.namePerson("speaker-1", as: "  ")
        #expect(session.people?.last?.name == nil)
        #expect(session.people?.last?.displayName == "Speaker 1")
    }

    @Test("Somebody who is not in the meeting cannot be named into it")
    func strangers() {
        var session = session()
        session.namePerson("speaker-9", as: "Sana")
        #expect(session.people == self.session().people)
        var old = Session()
        old.namePerson("you", as: "Sana")
        #expect(old.people == nil)
    }

    @Test("A line finds its person")
    func lookup() {
        let line = TranscriptSegment(text: "hi", startMediaTime: 0, endMediaTime: 1, speakerID: "speaker-1")
        #expect(session().person(for: line)?.id == "speaker-1")
        #expect(session().person(for: TranscriptSegment(text: "hi", startMediaTime: 0, endMediaTime: 1)) == nil)
    }
}
