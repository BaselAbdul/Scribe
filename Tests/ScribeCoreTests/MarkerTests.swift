import Foundation
import Testing
@testable import ScribeCore

/// Flagging the interesting thirty seconds of a ninety-minute meeting.
@Suite("Markers")
struct MarkerTests {

    func segment(_ text: String, at start: TimeInterval) -> TranscriptSegment {
        TranscriptSegment(text: text,
                          startMediaTime: start,
                          endMediaTime: start + 2,
                          localeIdentifier: "en_US",
                          source: .mixed)
    }

    // MARK: Adding

    @Test("Markers are kept in recording order however they arrive")
    func markersAreSorted() {
        var markers: [Marker] = []
        for time in [90.0, 10.0, 50.0] {
            Markers.insert(Marker(mediaTime: time, source: .mac), into: &markers)
        }
        #expect(markers.map(\.mediaTime) == [10, 50, 90])
    }

    /// The obvious failure of a one-key action is pressing it twice.
    @Test("Pressing the key twice does not make two markers")
    func doublePressIsOneMarker() {
        var markers: [Marker] = []
        #expect(Markers.insert(Marker(mediaTime: 30, source: .mac), into: &markers))
        #expect(!Markers.insert(Marker(mediaTime: 31, source: .mac), into: &markers))
        #expect(markers.count == 1)
    }

    /// A watch retrying a delivery sends the same moment again with a new id.
    /// That must not become a second marker.
    @Test("A redelivered marker from another device coalesces")
    func redeliveryCoalesces() {
        var markers: [Marker] = []
        Markers.insert(Marker(mediaTime: 30, source: .watch), into: &markers)
        Markers.insert(Marker(id: UUID(), mediaTime: 30.4, source: .watch), into: &markers)
        #expect(markers.count == 1)
    }

    @Test("Two deliberate marks a few seconds apart both survive")
    func distinctMarksSurvive() {
        var markers: [Marker] = []
        Markers.insert(Marker(mediaTime: 30, source: .mac), into: &markers)
        Markers.insert(Marker(mediaTime: 35, source: .mac), into: &markers)
        #expect(markers.count == 2)
    }

    /// A note is the only thing a duplicate can usefully add, so it is kept
    /// rather than dropped with the marker carrying it.
    @Test("A duplicate carrying a note adds the note")
    func duplicateWithNoteEnrichesTheOriginal() {
        var markers: [Marker] = []
        Markers.insert(Marker(mediaTime: 30, source: .mac), into: &markers)
        #expect(Markers.insert(Marker(mediaTime: 30.5, note: "the decision",
                                      source: .phone), into: &markers))
        #expect(markers.count == 1)
        #expect(markers[0].note == "the decision")
    }

    @Test("A blank note is no note")
    func blankNotesAreDropped() {
        #expect(Marker(mediaTime: 1, note: "   ", source: .mac).note == nil)
    }

    /// The media clock never runs backwards, so a negative position is a bug
    /// somewhere upstream and is clamped rather than stored.
    @Test("A negative position is clamped")
    func negativeTimesAreClamped() {
        #expect(Marker(mediaTime: -5, source: .watch).mediaTime == 0)
    }

    // MARK: Moving between them

    @Test("Stepping forwards and backwards finds the neighbouring markers")
    func stepping() {
        let markers = [Marker(mediaTime: 10, source: .mac),
                       Marker(mediaTime: 50, source: .mac),
                       Marker(mediaTime: 90, source: .mac)]
        #expect(Markers.next(after: 10, in: markers)?.mediaTime == 50)
        #expect(Markers.next(after: 90, in: markers) == nil)
        #expect(Markers.previous(before: 90, in: markers)?.mediaTime == 50)
        #expect(Markers.previous(before: 10, in: markers) == nil)
    }

    @Test("The nearest marker to a moment is found within tolerance")
    func nearestMarker() {
        let markers = [Marker(mediaTime: 10, source: .mac),
                       Marker(mediaTime: 50, source: .mac)]
        #expect(Markers.marker(near: 12, in: markers, tolerance: 3)?.mediaTime == 10)
        #expect(Markers.marker(near: 30, in: markers, tolerance: 3) == nil)
    }

    // MARK: Into the prompt

    @Test("A marked moment carries its surrounding transcript")
    func excerptsCoverTheMoment() throws {
        let segments = (0..<20).map { segment("line \($0)", at: Double($0) * 10) }
        let excerpts = Markers.excerpts(for: [Marker(mediaTime: 100, source: .mac)],
                                        in: segments)
        let texts = try #require(excerpts.first?.segments).map(\.text)
        #expect(texts.contains("line 10"))
        #expect(texts.contains("line 8"))
        #expect(texts.contains("line 12"))
        #expect(!texts.contains("line 15"))
    }

    @Test("The prompt section tells the model these moments matter more")
    func promptSectionIsDirective() throws {
        let segments = [segment("we agreed to ship on Friday", at: 100)]
        let section = try #require(
            Markers.promptSection(for: [Marker(mediaTime: 100, source: .mac)], in: segments))
        #expect(section.contains("flagged"))
        #expect(section.contains("more weight"))
        #expect(section.contains("we agreed to ship on Friday"))
        #expect(section.contains("1:40"))
    }

    @Test("A note on a marker reaches the model")
    func notesReachTheModel() throws {
        let segments = [segment("the number is forty", at: 30)]
        let section = try #require(
            Markers.promptSection(for: [Marker(mediaTime: 30, note: "budget", source: .watch)],
                                  in: segments))
        #expect(section.contains("budget"))
    }

    /// Telling a model "highlighted moments: none" spends its attention saying
    /// nothing, so an unmarked recording produces no section at all.
    @Test("Nothing marked means nothing said about markers")
    func noMarkersMeansNoSection() {
        let segments = [segment("anything", at: 0)]
        #expect(Markers.promptSection(for: [], in: segments) == nil)
        #expect(Markers.promptSection(for: [Marker(mediaTime: 5, source: .mac)], in: []) == nil)
    }

    /// A marker past the end of the transcript has nothing to quote, and an
    /// empty excerpt in a prompt is worse than no excerpt.
    @Test("A marker with no transcript around it is left out")
    func emptyExcerptsAreDropped() {
        let segments = [segment("early words", at: 5)]
        #expect(Markers.promptSection(for: [Marker(mediaTime: 900, source: .mac)],
                                      in: segments) == nil)
    }

    @Test("The briefing includes marked moments when there are any")
    func promptContextCarriesMarkers() {
        var session = Session(title: "Stand-Up")
        session.transcript = [segment("we agreed to ship on Friday", at: 100)]
        session.markers = [Marker(mediaTime: 100, source: .mac)]
        let context = PromptContext(session: session, segments: session.transcript)
        #expect(context.markedMoments != nil)
        #expect(context.text.contains("more weight"))
    }

    @Test("An unmarked recording's briefing says nothing about markers")
    func promptContextStaysQuietWithoutMarkers() {
        var session = Session(title: "Stand-Up")
        session.transcript = [segment("we agreed to ship on Friday", at: 100)]
        let context = PromptContext(session: session, segments: session.transcript)
        #expect(context.markedMoments == nil)
        #expect(!context.text.contains("more weight"))
    }

    // MARK: Storage

    @Test("Timecodes read as times, including past an hour")
    func timecodes() {
        #expect(Markers.timecode(9) == "0:09")
        #expect(Markers.timecode(100) == "1:40")
        #expect(Markers.timecode(3_725) == "1:02:05")
    }

    @Test("Markers survive a round trip through the store")
    func markersPersist() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("scribe.markers.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        var session = Session(title: "Stand-Up")
        session.markers = [Marker(mediaTime: 42, note: "decision", source: .watch)]
        try store.save(session)

        let loaded = try store.load(id: session.id)
        #expect(loaded.markers?.count == 1)
        #expect(loaded.markers?.first?.mediaTime == 42)
        #expect(loaded.markers?.first?.source == .watch)
        #expect(loaded.markers?.first?.note == "decision")
    }

    /// Every session written before markers existed has to keep loading.
    @Test("A session from before markers still decodes")
    func legacySessionsDecode() throws {
        let json = #"{"id":"\#(UUID().uuidString)","title":"Old","createdAt":0,"duration":1,"timeline":{"spans":[]},"tracks":[],"pauseCount":0,"transcript":[]}"#
        let session = try JSONDecoder().decode(Session.self, from: Data(json.utf8))
        #expect(session.markers == nil)
    }

    /// The watch is the surface that makes this worth having, so the model has
    /// to be able to say a marker came from one before that code exists.
    @Test("A marker knows which device made it")
    func markersCarryTheirOrigin() {
        #expect(Marker(mediaTime: 1, source: .watch).source.displayName == "Apple Watch")
        #expect(Marker.Source.allCases.count == 3)
    }
}
