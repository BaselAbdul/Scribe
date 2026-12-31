import Foundation
import Testing
@testable import ScribeCore

/// Repairing the 23 recordings whose transcripts are missing the user's own
/// voice.
///
/// The assertions worth having here are about what the run refuses to touch and
/// what it preserves. Getting the happy path right is easy; destroying the only
/// record of a meeting whose audio is an evicted iCloud placeholder is the
/// mistake that cannot be undone.
@Suite("BulkTranscription")
struct BulkTranscriptionTests {

    func makeSession(id: UUID = UUID(),
                     title: String = "Recording",
                     createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
                     trackSources: [AudioSource] = [.microphone, .systemAudio, .mixed],
                     transcript: [TranscriptSegment] = []) -> Session {
        Session(id: id,
                title: title,
                createdAt: createdAt,
                duration: 120,
                tracks: trackSources.map {
                    Session.Track(source: $0,
                                  fileName: "\($0.rawValue).m4a",
                                  duration: 120,
                                  sampleRate: 48_000,
                                  channelCount: 1,
                                  byteCount: 2_048,
                                  segmentCount: 1)
                },
                transcript: transcript,
                captureProfile: .microphoneAndSystemAudio)
    }

    func segment(_ text: String, _ source: AudioSource, at start: TimeInterval = 0)
    -> TranscriptSegment {
        TranscriptSegment(text: text,
                          startMediaTime: start,
                          endMediaTime: start + 2,
                          localeIdentifier: "en_US",
                          source: source)
    }

    func withTemporaryStore(_ body: (SessionStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("scribe.bulk.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(SessionStore(root: root))
    }

    // MARK: Selection

    /// The real shape of this user's library: a transcript with hundreds of
    /// segments that contains only the far side of the conversation.
    @Test("A far-side-only transcript is a candidate for repair")
    func farSideOnlyIsSelected() {
        let session = makeSession(transcript: [segment("they spoke", .systemAudio)])
        #expect(BulkTranscription.oneSidedCandidates(in: [session]).count == 1)
    }

    @Test("A transcript that already has both sides is left alone")
    func splitTranscriptIsNotTouched() {
        let session = makeSession(transcript: [segment("I spoke", .microphone),
                                               segment("they spoke", .systemAudio, at: 3)])
        #expect(BulkTranscription.oneSidedCandidates(in: [session]).isEmpty)
    }

    /// A mixed transcript is not one-sided — it already contains both voices,
    /// it just cannot label them. Re-running it would cost minutes and change
    /// nothing.
    @Test("A mixed transcript is not a repair candidate")
    func mixedTranscriptIsNotACandidate() {
        let session = makeSession(transcript: [segment("both of us", .mixed)])
        #expect(BulkTranscription.oneSidedCandidates(in: [session]).isEmpty)
    }

    /// Transcribing something for the first time is a different operation with
    /// a different cost, and sweeping it in would turn a targeted repair into
    /// an open-ended job.
    @Test("A recording with no transcript is not swept into the repair run")
    func untranscribedIsNotACandidate() {
        #expect(BulkTranscription.oneSidedCandidates(in: [makeSession()]).isEmpty)
    }

    @Test("A recording with no mixed track cannot be repaired this way")
    func noMixedTrackMeansNoCandidate() {
        let session = makeSession(trackSources: [.systemAudio],
                                  transcript: [segment("they spoke", .systemAudio)])
        #expect(BulkTranscription.oneSidedCandidates(in: [session]).isEmpty)
    }

    @Test("Candidates come back oldest first")
    func candidatesAreOldestFirst() {
        let older = makeSession(title: "Older",
                                createdAt: Date(timeIntervalSince1970: 1_000),
                                transcript: [segment("a", .systemAudio)])
        let newer = makeSession(title: "Newer",
                                createdAt: Date(timeIntervalSince1970: 2_000),
                                transcript: [segment("b", .systemAudio)])
        #expect(BulkTranscription.oneSidedCandidates(in: [newer, older]).map(\.title)
                == ["Older", "Newer"])
    }

    /// The property that makes the run resumable without storing a resume
    /// token: a repaired recording stops being a candidate, so re-running
    /// simply picks up the rest.
    @Test("A repaired recording drops out of the candidate list by itself")
    func repairIsIdempotent() {
        var session = makeSession(transcript: [segment("they spoke", .systemAudio)])
        #expect(BulkTranscription.oneSidedCandidates(in: [session]).count == 1)
        session.transcript = [segment("both of us", .mixed)]
        #expect(BulkTranscription.oneSidedCandidates(in: [session]).isEmpty)
    }

    // MARK: Preservation

    @Test("The transcript being replaced is written out first, and is readable")
    func archiveRoundTrips() throws {
        try withTemporaryStore { store in
            let original = [segment("they said something important", .systemAudio)]
            let session = makeSession(transcript: original)
            try store.save(session)

            let url = try #require(try store.archiveTranscript(of: session))
            #expect(BulkTranscription.isArchiveFileName(url.lastPathComponent))

            // Readable by anything that reads an export, which is the point of
            // writing a whole document rather than a bare array.
            let decoded = try TranscriptExporter.jsonDecoder()
                .decode(TranscriptExportDocument.self, from: Data(contentsOf: url))
            #expect(decoded.segments.map(\.text) == original.map(\.text))
            #expect(decoded.session.id == session.id)
            // Compared by name: the temporary directory resolves through the
            // /private symlink, so the two URLs differ in prefix while naming
            // one file.
            #expect(store.archivedTranscriptURLs(for: session.id).map(\.lastPathComponent)
                    == [url.lastPathComponent])
        }
    }

    @Test("Nothing is archived when there was nothing to lose")
    func nothingToArchive() throws {
        try withTemporaryStore { store in
            let session = makeSession()
            try store.save(session)
            #expect(try store.archiveTranscript(of: session) == nil)
            #expect(store.archivedTranscriptURLs(for: session.id).isEmpty)
        }
    }

    @Test("Repairing twice keeps both previous transcripts")
    func archivesAccumulate() throws {
        try withTemporaryStore { store in
            let session = makeSession(transcript: [segment("first", .systemAudio)])
            try store.save(session)
            _ = try store.archiveTranscript(of: session,
                                            at: Date(timeIntervalSince1970: 1_700_000_000))
            _ = try store.archiveTranscript(of: session,
                                            at: Date(timeIntervalSince1970: 1_700_000_060))
            #expect(store.archivedTranscriptURLs(for: session.id).count == 2)
        }
    }

    /// Writing it down again takes minutes, and the meeting can be renamed meanwhile.
    @Test("A new transcript keeps the old one as a file, and everything changed while it was made")
    func replacing() throws {
        try withTemporaryStore { store in
            var session = makeSession(transcript: [segment("the only copy", .systemAudio)])
            try store.save(session)
            session.title = "Renamed meanwhile"
            try store.save(session)
            let made = try store.replaceTranscript(of: session.id, with: [segment("written again", .systemAudio)])
            #expect(made.title == "Renamed meanwhile" && made.transcript.map(\.text) == ["written again"])
            #expect(try store.load(id: session.id).transcript.map(\.text) == ["written again"])
            #expect(store.archivedTranscriptURLs(for: session.id).count == 1)
        }
    }

    /// An archive must not be mistaken for the session's own metadata, or a
    /// reload would try to decode it as one.
    @Test("Archives do not disturb loading the session")
    func archiveDoesNotBreakLoading() throws {
        try withTemporaryStore { store in
            let session = makeSession(transcript: [segment("first", .systemAudio)])
            try store.save(session)
            _ = try store.archiveTranscript(of: session)
            #expect(store.loadAll().count == 1)
            #expect(try store.load(id: session.id).transcript.count == 1)
        }
    }

    // MARK: Progress

    @Test("Progress counts recordings rather than showing a bare spinner")
    func progressReadsAsACount() {
        let progress = BulkTranscriptionProgress(total: 23,
                                                 completed: 2,
                                                 currentTitle: "Stand-Up")
        #expect(progress.countSummary == "3 of 23")
        #expect(progress.detail.contains("3 of 23"))
        #expect(progress.detail.contains("Stand-Up"))
        #expect(!progress.isFinished)
    }

    @Test("Stopping says what has already been banked")
    func stoppingReportsWorkKept() {
        let progress = BulkTranscriptionProgress(total: 23,
                                                 completed: 7,
                                                 currentTitle: "Stand-Up",
                                                 isStopping: true)
        #expect(progress.detail.contains("7 of 23 already saved"))
    }

    /// Finished, stopped early, and finished with failures are indistinguishable
    /// once the progress bar goes away, so each gets its own sentence.
    @Test("The three ways a run can end each say something different")
    func completionMessagesAreDistinct() {
        let clean = BulkTranscriptionProgress(total: 23, completed: 23)
        #expect(clean.completionMessage(wasStopped: false).contains("Re-transcribed 23 of 23"))
        #expect(clean.completionMessage(wasStopped: false).contains("previous transcripts were kept"))

        let stopped = BulkTranscriptionProgress(total: 23, completed: 5)
        #expect(stopped.completionMessage(wasStopped: true).contains("Stopped after"))

        let partial = BulkTranscriptionProgress(total: 23, completed: 20, failed: 3)
        let message = partial.completionMessage(wasStopped: false)
        #expect(message.contains("3 produced no text"))
        #expect(message.contains("left as they were"))
    }

    @Test("A failure counts towards completion so the run cannot stall")
    func failuresAdvanceTheRun() {
        #expect(BulkTranscriptionProgress(total: 2, completed: 1, failed: 1).isFinished)
    }
}
