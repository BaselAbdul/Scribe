import Foundation
import Testing
@testable import ScribeCore

/// The on-disk layout, pinned.
///
/// This matters more for the port than it looks. The layout is the only thing
/// the two platforms share at rest: a session folder copied off a phone has to
/// open on the Mac. If iOS drifted -- a different folder name, a different
/// metadata filename, a `Session` field that only encodes on one side -- the
/// two apps would still each work perfectly while quietly being unable to read
/// each other's recordings.
@Suite("Session store layout")
struct SessionStoreLayoutTests {

    private func makeStore() -> (SessionStore, URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-store-\(UUID().uuidString)", isDirectory: true)
        return (SessionStore(root: root), root)
    }

    /// Something about a meeting may be saved at the very moment it is deleted. The meeting
    /// has to go all the same: it is private, and somebody asked for that.
    @Test("A meeting can be deleted while its last file is being written")
    func deletedDuringAWrite() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        for _ in 0..<12 {
            let id = UUID()
            try store.createDirectory(for: id)
            let folder = store.directory(for: id)
            for n in 0..<40 { try Data("x".utf8).write(to: folder.appendingPathComponent("before-\(n)")) }
            let started = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                started.signal()
                let end = Date().addingTimeInterval(0.03)
                var n = 0
                while Date() < end { n += 1; try? Data("x".utf8).write(to: folder.appendingPathComponent("late-\(n)")) }
                finished.signal()
            }
            _ = started.wait(timeout: .now() + 1)
            try store.delete(id: id)
            _ = finished.wait(timeout: .now() + 1)
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test("Deleting a meeting that is not there still says so")
    func deletingNothing() {
        let (store, _) = makeStore()
        #expect(throws: (any Error).self) { try store.delete(id: UUID()) }
    }

    @Test func aSessionIsADirectoryOfItsUUIDHoldingSessionJSONAndItsTracks() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID()
        try store.createDirectory(for: id)
        let track = Session.Track(source: .microphone,
                                  fileName: "microphone.m4a",
                                  duration: 12.5,
                                  sampleRate: 48_000,
                                  channelCount: 1,
                                  byteCount: 4_096,
                                  segmentCount: 3)
        let session = Session(id: id,
                              title: "Layout Check",
                              createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                              duration: 12.5,
                              tracks: [track])
        // A real file where the metadata says one is, so `playbackURL` is
        // checked against something that exists rather than against a string.
        try Data(repeating: 0, count: 4_096)
            .write(to: store.directory(for: id).appendingPathComponent("microphone.m4a"))
        try store.save(session)

        #expect(store.directory(for: id).lastPathComponent == id.uuidString)
        #expect(store.metadataURL(for: id).lastPathComponent == "session.json")
        #expect(FileManager.default.fileExists(atPath: store.metadataURL(for: id).path))

        let playback = try #require(store.playbackURL(for: session))
        #expect(playback.lastPathComponent == "microphone.m4a")
        #expect(FileManager.default.fileExists(atPath: playback.path))
        #expect(store.diskUsage(for: id) > 4_000)
    }

    @Test func aSavedSessionReloadsIdentically() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID()
        try store.createDirectory(for: id)
        let session = Session(
            id: id,
            title: "دوبارہ پڑھنا",     // non-ASCII title, since JSON escaping is a real risk
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 30,
            tracks: [Session.Track(source: .microphone, fileName: "microphone.m4a",
                                   duration: 30, sampleRate: 48_000, channelCount: 1,
                                   byteCount: 1024, segmentCount: 2)],
            transcript: [TranscriptSegment(text: "یہ ایک ٹیسٹ ہے",
                                           startMediaTime: 0, endMediaTime: 3,
                                           localeIdentifier: "ur-PK",
                                           source: .microphone, isFinal: true)])
        try store.save(session)

        let reloaded = try store.load(id: id)
        #expect(reloaded == session)
        #expect(reloaded.transcript.first?.text == "یہ ایک ٹیسٹ ہے")
        #expect(reloaded.transcript.first?.script == .arabic)
    }

    @Test func loadAllSkipsDirectoriesWithoutMetadataRatherThanFailing() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let good = UUID()
        try store.createDirectory(for: good)
        try store.save(Session(id: good, title: "Good", createdAt: Date(),
                               duration: 1, tracks: []))

        // A session directory whose metadata never got written, which is what
        // a kill between createDirectory and save leaves behind. On iOS that
        // is jetsam, and it needs to cost the user this one recording rather
        // than the whole list.
        try store.createDirectory(for: UUID())
        // And a stray file that is not a session directory at all.
        try Data().write(to: root.appendingPathComponent(".DS_Store"))

        let all = store.loadAll()
        #expect(all.count == 1)
        #expect(all.first?.title == "Good")
    }

    /// The default location, which is the part that differs by platform.
    @Test func theDefaultRootIsScribeInsideTheDocumentsDirectory() {
        let store = SessionStore()
        #expect(store.root.lastPathComponent == "Scribe")
        let documents = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
        #expect(store.root.deletingLastPathComponent().path == documents.path)

        #if os(iOS)
        // Inside the app container, which is only useful to the user because
        // the app declares UIFileSharingEnabled and
        // LSSupportsOpeningDocumentsInPlace. Without those this folder exists
        // and is unreachable.
        #expect(store.root.path.contains("/Documents/"))
        #endif
    }
}
