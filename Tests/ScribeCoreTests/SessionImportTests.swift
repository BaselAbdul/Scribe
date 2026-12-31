import Foundation
import Testing
@testable import ScribeCore

/// Importing a Mac recording onto a phone.
///
/// The properties pinned here are the ones whose failure would be quiet and
/// expensive: the source folder is the user's only copy of fifty meetings, a
/// half-finished import would be indistinguishable from a working one until
/// they tried to play it, and the whole point of the feature is the transcript
/// rather than the audio — so "the audio arrived" is not the thing to assert.
@Suite("Session import")
struct SessionImportTests {

    // MARK: Fixtures

    /// A session folder shaped exactly like one this Mac writes: three tracks,
    /// a two-sided transcript, markers, and a capture profile that says system
    /// audio was recorded.
    private func makeMacSessionFolder(
        id: UUID = UUID(),
        title: String = "REX Daily Standup",
        tracks: [Session.Track]? = nil
    ) throws -> (folder: URL, session: Session) {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-source-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let defaultTracks = [
            Session.Track(source: .mixed, fileName: "mixed.m4a", duration: 2119.7,
                          sampleRate: 48_000, channelCount: 2,
                          byteCount: 3_000, segmentCount: 8),
            Session.Track(source: .microphone, fileName: "microphone.m4a", duration: 2120.5,
                          sampleRate: 48_000, channelCount: 1,
                          byteCount: 2_000, segmentCount: 8),
            Session.Track(source: .systemAudio, fileName: "systemAudio.m4a", duration: 2119.8,
                          sampleRate: 48_000, channelCount: 2,
                          byteCount: 2_500, segmentCount: 8),
        ]
        let used = tracks ?? defaultTracks

        var session = Session(
            id: id,
            title: title,
            createdAt: Date(timeIntervalSince1970: 1_757_484_090),
            duration: 2119.7,
            tracks: used,
            transcript: [
                TranscriptSegment(text: "Shall we start?", startMediaTime: 27,
                                  endMediaTime: 28.6, localeIdentifier: "en_US",
                                  confidence: 0.55, source: .microphone,
                                  engineIdentifier: "apple.en_US"),
                TranscriptSegment(text: "جی ہاں، شروع کرتے ہیں", startMediaTime: 29,
                                  endMediaTime: 32.3, localeIdentifier: "ur_PK",
                                  confidence: 0.61, languageConfidence: 0.8,
                                  source: .systemAudio,
                                  engineIdentifier: "whisper.large-v3-turbo-q5_0",
                                  romanizedText: "ji haan, shuru karte hain"),
            ],
            captureProfile: .microphoneAndSystemAudio,
            origin: .meeting,
            titleSource: .calendar,
            markers: [Marker(mediaTime: 412.5, note: "deadline moved", source: .mac)])
        session.stopReasonDescription = "Stopped by the user"

        for track in used {
            try Data(repeating: 0xAB, count: Int(track.byteCount))
                .write(to: folder.appendingPathComponent(track.fileName))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(session)
            .write(to: folder.appendingPathComponent("session.json"))
        return (folder, session)
    }

    private func makeStore() -> SessionStore {
        SessionStore(root: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-library-\(UUID().uuidString)", isDirectory: true))
    }

    /// Every file in a directory with its size and modification date, for
    /// proving the source came through untouched.
    private func fingerprint(_ folder: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let attributes = try FileManager.default
                .attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            let size = attributes[.size] as? Int ?? -1
            let modified = (attributes[.modificationDate] as? Date)?
                .timeIntervalSince1970 ?? -1
            result[name] = "\(size)@\(modified)"
        }
        return result
    }

    // MARK: Which tracks a phone keeps

    @Test func theMixIsKeptAndThePerSourceTracksAreNot() async throws {
        let (folder, _) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

        let plan = try await SessionImport.plan(for: folder, into: makeStore())
        #expect(plan.tracksToCopy.map(\.source) == [.mixed])
        #expect(Set(plan.tracksLeftBehind.map(\.source)) == [.microphone, .systemAudio])
        #expect(plan.bytesToCopy == 3_000)
        // The loss is stated rather than left for the user to discover.
        #expect(plan.lossSummary != nil)
    }

    /// A microphone-only session — every iPhone recording, and a Mac recording
    /// with system audio turned off — has no mix to prefer, so nothing may be
    /// dropped. Dropping one of two unmixed tracks would lose conversation.
    @Test func everythingIsKeptWhenThereIsNoMixToStandInForIt() throws {
        let (copy, leave) = SessionImport.partitionTracks([
            Session.Track(source: .microphone, fileName: "microphone.m4a", duration: 10,
                          sampleRate: 48_000, channelCount: 1, byteCount: 10, segmentCount: 1),
            Session.Track(source: .systemAudio, fileName: "systemAudio.m4a", duration: 10,
                          sampleRate: 48_000, channelCount: 2, byteCount: 10, segmentCount: 1),
        ])
        #expect(copy.count == 2)
        #expect(leave.isEmpty)
    }

    // MARK: The transcript is the point

    @Test func theTranscriptAndItsMetadataSurviveTheCrossing() async throws {
        let (folder, original) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        let plan = try await SessionImport.plan(for: folder, into: store)
        let imported = try await SessionImport.perform(plan, from: folder, into: store)
        let reloaded = try store.load(id: original.id)

        #expect(reloaded.transcript.count == 2)
        #expect(reloaded.transcript == original.transcript)
        // Named individually, because these are the fields that a re-encode
        // through a lossy intermediate would quietly drop and nothing in the
        // interface would look wrong afterwards.
        let urdu = try #require(reloaded.transcript.last)
        #expect(urdu.localeIdentifier == "ur_PK")
        #expect(urdu.source == .systemAudio)
        #expect(urdu.romanizedText == "ji haan, shuru karte hain")
        #expect(urdu.engineIdentifier == "whisper.large-v3-turbo-q5_0")

        #expect(reloaded.markers?.count == 1)
        #expect(reloaded.markers?.first?.note == "deadline moved")
        #expect(reloaded.title == "REX Daily Standup")
        #expect(reloaded.titleSource == .calendar)
        #expect(reloaded.origin == .meeting)
        #expect(reloaded.captureProfile == .microphoneAndSystemAudio)
        #expect(reloaded.stopReasonDescription == "Stopped by the user")
        #expect(reloaded.id == imported.id)
    }

    /// The reason a Mac session is worth carrying at all: it can say who was
    /// speaking, and a phone recording never can. Importing must not flatten
    /// that, and must not confuse the attribution logic into claiming it for a
    /// session that has only the mixed file on disk.
    @Test func speakerAttributionSurvivesEvenThoughOnlyTheMixWasCopied() async throws {
        let (folder, _) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        let plan = try await SessionImport.plan(for: folder, into: store)
        let imported = try await SessionImport.perform(plan, from: folder, into: store)

        let attribution = SpeakerAttribution(session: imported, segments: imported.transcript)
        #expect(attribution.availability == .split)
        #expect(attribution.youCount == 1)
        #expect(attribution.othersCount == 1)
        // And it must not offer to recover a split by re-transcribing the two
        // tracks separately, because those two tracks are on the Mac.
        #expect(attribution.canBeRecoveredByRetranscribing == false)
    }

    // MARK: The source is read and never written

    @Test func importingDoesNotTouchTheSourceFolder() async throws {
        let (folder, _) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        let before = try fingerprint(folder)
        let plan = try await SessionImport.plan(for: folder, into: store)
        _ = try await SessionImport.perform(plan, from: folder, into: store)
        #expect(try fingerprint(folder) == before)
    }

    // MARK: Doing it twice

    @Test func reimportingReplacesInPlaceRatherThanDuplicating() async throws {
        let (folder, original) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        let first = try await SessionImport.plan(for: folder, into: store)
        #expect(first.isAlreadyOnDevice == false)
        _ = try await SessionImport.perform(first, from: folder, into: store)

        let second = try await SessionImport.plan(for: folder, into: store)
        #expect(second.isAlreadyOnDevice == true)
        _ = try await SessionImport.perform(second, from: folder, into: store)

        #expect(store.loadAll().count == 1)
        let reloaded = try store.load(id: original.id)
        #expect(reloaded.transcript.count == 2)
        #expect(FileManager.default
            .fileExists(atPath: store.directory(for: original.id)
                .appendingPathComponent("mixed.m4a").path))
    }

    /// A recording the user has renamed or annotated on the phone is still
    /// theirs. Replacing it is a decision the interface asks about; what this
    /// pins is that the replacement is complete rather than a merge that
    /// leaves the old audio next to the new metadata.
    @Test func replacingLeavesNoFilesFromTheOlderCopyBehind() async throws {
        let id = UUID()
        let (folder, _) = try makeMacSessionFolder(id: id)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        let plan = try await SessionImport.plan(for: folder, into: store)
        _ = try await SessionImport.perform(plan, from: folder, into: store)
        // Something only the older copy had.
        try Data("stale".utf8).write(to: store.directory(for: id)
            .appendingPathComponent("leftover.m4a"))

        _ = try await SessionImport.perform(
            try await SessionImport.plan(for: folder, into: store), from: folder, into: store)

        let contents = try FileManager.default
            .contentsOfDirectory(atPath: store.directory(for: id).path)
        #expect(!contents.contains("leftover.m4a"))
        #expect(contents.contains("mixed.m4a"))
        #expect(contents.contains("session.json"))
    }

    // MARK: Failing safely

    @Test func aFailedCopyLeavesTheLibraryExactlyAsItWas() async throws {
        let (folder, original) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        let plan = try await SessionImport.plan(for: folder, into: store)
        // The download failing halfway is the real case and cannot be staged
        // in a unit test; a track that goes away between planning and copying
        // reaches the same code by the same route.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("mixed.m4a"))

        await #expect(throws: SessionImport.Failure.self) {
            _ = try await SessionImport.perform(plan, from: folder, into: store)
        }
        #expect(store.loadAll().isEmpty)
        #expect(!FileManager.default
            .fileExists(atPath: store.directory(for: original.id).path))
    }

    @Test func aFailedReimportLeavesTheCopyAlreadyOnTheDeviceIntact() async throws {
        let (folder, original) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        _ = try await SessionImport.perform(
            try await SessionImport.plan(for: folder, into: store), from: folder, into: store)

        let plan = try await SessionImport.plan(for: folder, into: store)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("mixed.m4a"))
        await #expect(throws: SessionImport.Failure.self) {
            _ = try await SessionImport.perform(plan, from: folder, into: store)
        }

        let survivor = try store.load(id: original.id)
        #expect(survivor.transcript.count == 2)
        #expect(FileManager.default
            .fileExists(atPath: store.directory(for: original.id)
                .appendingPathComponent("mixed.m4a").path))
    }

    @Test func aFolderWithoutSessionJSONIsRefusedByName() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("Scribe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        await #expect(throws: SessionImport.Failure.self) {
            _ = try await SessionImport.plan(for: folder, into: makeStore())
        }
    }

    // MARK: Either shape of pick

    @Test func pickingSessionJSONImportsTheFolderAroundIt() async throws {
        let (folder, original) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        let picked = folder.appendingPathComponent("session.json")
        #expect(SessionImport.sessionFolder(for: picked).path == folder.path)

        let plan = try await SessionImport.plan(for: picked, into: store)
        _ = try await SessionImport.perform(plan, from: picked, into: store)
        #expect(try store.load(id: original.id).transcript.count == 2)
    }

    // MARK: Saying it is imported

    @Test func anImportedSessionSaysSoAndNamesWhatStayedBehind() async throws {
        let (folder, _) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        let plan = try await SessionImport.plan(for: folder, into: store)
        let imported = try await SessionImport.perform(
            plan, from: folder, into: store, at: Date(timeIntervalSince1970: 1_757_500_000))

        let record = try #require(imported.importRecord)
        #expect(imported.isImported)
        #expect(record.sourceName == plan.sourceFolderName)
        #expect(Set(record.omittedTrackSources) == [.microphone, .systemAudio])
        #expect(record.omissionSummary != nil)
        // And it survives the round trip, since the badge is drawn from disk.
        #expect(try store.load(id: imported.id).isImported)
    }

    /// A session recorded on this phone has no import record, so nothing in
    /// the interface can mistake it for one that came from elsewhere.
    @Test func aLocallyRecordedSessionIsNotMarkedAsImported() {
        #expect(Session(title: "Recorded here").isImported == false)
    }

    // MARK: Track list honesty

    @Test func theStoredTrackListNamesOnlyTheFilesThatAreActuallyHere() async throws {
        let (folder, _) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        let plan = try await SessionImport.plan(for: folder, into: store)
        let imported = try await SessionImport.perform(plan, from: folder, into: store)

        #expect(imported.tracks.map(\.fileName) == ["mixed.m4a"])
        #expect(imported.totalByteCount == 3_000)
        // `playbackURL` has to point at something that exists, or the detail
        // screen offers a Play button that does nothing.
        let playback = try #require(store.playbackURL(for: imported))
        #expect(FileManager.default.fileExists(atPath: playback.path))
    }

    @Test func aTranscriptWhoseAudioWasDeletedOnTheMacStillImports() async throws {
        let (folder, original) = try makeMacSessionFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore()

        for name in ["mixed.m4a", "microphone.m4a", "systemAudio.m4a"] {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }

        let plan = try await SessionImport.plan(for: folder, into: store)
        #expect(plan.tracksToCopy.isEmpty)
        #expect(plan.missingTrackFileNames.count == 3)

        let imported = try await SessionImport.perform(plan, from: folder, into: store)
        #expect(imported.transcript.count == 2)
        #expect(imported.tracks.isEmpty)
        #expect(try store.load(id: original.id).transcript.count == 2)
    }
}
