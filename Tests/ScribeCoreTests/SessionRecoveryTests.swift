import AVFoundation
import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore

/// Fixtures shared with `SegmentStitchingTests`, because the interesting input
/// to both is the same thing: a segment file as a process kill actually leaves
/// it, rather than a file that is merely short.
enum RecoveryFixtures {

    /// A segment whose container was never finalised.
    ///
    /// Modelled byte-for-byte on the real one that caused this: a 28-byte
    /// `ftyp` box declaring `M4A `, then the 61 412 bytes of header space
    /// `AVAudioFile` reserves and never filled, then encoded audio with no
    /// `moov` box to say where any of its frames begin. AVFoundation reports no
    /// audio track at all for such a file — which is a stronger failure than a
    /// truncated one, where the index survives and only the samples are gone.
    ///
    /// Built rather than checked in as a binary so the shape is legible here,
    /// and deliberately well past the 1 KB `usableSegments` threshold: a file
    /// small enough to be filtered out by size would test the easy case.
    static func headerlessSegment(bytes: Int) -> Data {
        var data = Data()
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x1C])           // box length 28
        data.append(contentsOf: Array("ftyp".utf8))                 // box type
        data.append(contentsOf: Array("M4A ".utf8))                 // major brand
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00])           // minor version
        data.append(contentsOf: Array("M4A mp42isom".utf8))         // compatible brands
        precondition(data.count == 28)

        // The reserved-but-unwritten header region.
        data.append(Data(repeating: 0, count: 61_440 - 28))
        // Encoded audio with nothing to index it. The repeating pattern is what
        // AAC silence frames look like in the file that prompted this.
        let frame: [UInt8] = [0x21, 0x00, 0x03, 0x40, 0x68, 0x1C]
        while data.count < 61_440 + max(0, bytes) {
            data.append(contentsOf: frame)
        }
        return data
    }

    /// A session folder holding nothing but unfinalisable segments, i.e. the
    /// state the user's machine was left in.
    static func unrecoverableSession(id: UUID, in root: URL) throws -> URL {
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for source in [AudioSource.microphone, .systemAudio, .mixed] {
            try headerlessSegment(bytes: 40_000)
                .write(to: directory.appendingPathComponent("\(source.rawValue)-0000.m4a"))
        }
        return directory
    }

    static func temporaryRoot() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-recovery-\(UUID().uuidString)", isDirectory: true)
    }
}

/// Recovery has to be honest and has to stop asking.
///
/// These exist because of a shipped bug that made the Recover button look
/// broken. Recovery ran on a session whose every segment had died mid-write,
/// produced no audio, wrote its report into the status line — and then the
/// rescan that followed replaced that report with a fresh offer to recover the
/// very same session. The user saw a spinner, then the same banner, forever,
/// with no statement that anything had failed.
@Suite("Session recovery")
struct SessionRecoveryTests {

    // MARK: - The failure the user could not see

    @Test func aRecoveryThatProducesNoAudioSaysWhyInsteadOfNothing() async throws {
        let root = RecoveryFixtures.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        _ = try RecoveryFixtures.unrecoverableSession(id: id, in: root)

        let recovery = SessionRecovery(store: SessionStore(root: root))
        let orphan = try #require(recovery.scan().offerable.first)
        #expect(orphan.sessionID == id)

        let outcome = await recovery.reassemble(orphan, keepSegments: true)

        #expect(!outcome.didRecoverAudio)
        // The whole point: an account exists, and it is written for a person.
        let record = try #require(outcome.failureRecord)
        #expect(record.reason.contains("3 segment(s)"))
        #expect(record.reason.contains("still being written"))
        #expect(record.segmentCount == 3)
        #expect(record.byteCount > 0)
        // Not an error code and not empty.
        #expect(record.reason.count > 80)
        // And not an error dump either. The join's own message is the same
        // fact once per source, so repeating it under the explanation would
        // undo the point of having written one.
        #expect(!record.reason.contains(AudioConcatenator.nothingInsertedMessage))
    }

    @Test func anUnrecoverableSessionIsNotOfferedAgain() async throws {
        let root = RecoveryFixtures.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try RecoveryFixtures.unrecoverableSession(id: UUID(), in: root)

        let recovery = SessionRecovery(store: SessionStore(root: root))
        let orphan = try #require(recovery.scan().offerable.first)
        _ = await recovery.reassemble(orphan, keepSegments: true)

        // The loop, gone: the same folder is still on disk and still holds
        // segments, but it is reported rather than offered.
        let after = recovery.scan()
        #expect(after.offerable.isEmpty)
        #expect(after.unrecoverable.count == 1)
        #expect(after.unrecoverable.first?.failure != nil)

        // And it survives a relaunch, which is where an in-memory dismissal
        // would let the offer come straight back.
        let fresh = SessionRecovery(store: SessionStore(root: root))
        #expect(fresh.scan().offerable.isEmpty)
        #expect(fresh.scan().unrecoverable.count == 1)
    }

    @Test func aFailedRecoveryKeepsEveryFile() async throws {
        let root = RecoveryFixtures.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let directory = try RecoveryFixtures.unrecoverableSession(id: id, in: root)

        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let recovery = SessionRecovery(store: SessionStore(root: root))
        let orphan = try #require(recovery.scan().offerable.first)
        // `keepSegments: false` is the setting that deletes on success, so this
        // is the run in which a careless failure path would take the audio.
        _ = await recovery.reassemble(orphan, keepSegments: false)

        let after = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(after.filter { $0.hasSuffix(".m4a") } == before.filter { $0.hasSuffix(".m4a") })
        // The one addition is the note explaining the failure.
        #expect(after.contains(SessionRecovery.failureMarkerName))
    }

    // MARK: - The user's choices

    /// Discarding goes to the Trash, so the one destructive choice in recovery
    /// is still reversible. "Unrecoverable" is this code's opinion, not a fact
    /// about the bytes, and a confirmation sheet is one stray click from being
    /// accepted.
    @Test func discardRemovesTheRecordingOnlyWhenItIsAskedFor() async throws {
        let root = RecoveryFixtures.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try RecoveryFixtures.unrecoverableSession(id: UUID(), in: root)

        let recovery = SessionRecovery(store: SessionStore(root: root))
        let orphan = try #require(recovery.scan().offerable.first)
        _ = await recovery.reassemble(orphan, keepSegments: true)
        #expect(FileManager.default.fileExists(atPath: directory.path))

        let failed = try #require(recovery.scan().unrecoverable.first)
        let trashed = try recovery.discard(failed)

        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(recovery.scan().isEmpty)

        #if os(macOS)
        // Gone from the library but not gone from the disk.
        let landed = try #require(trashed)
        #expect(FileManager.default.fileExists(atPath: landed.path))
        #expect(landed.path.contains(".Trash"))
        // Tidied up, so a test run does not litter the real Trash.
        try? FileManager.default.removeItem(at: landed)
        #endif
    }

    @Test func keepingWithoutRecoveringStopsTheOfferAndKeepsTheAudio() throws {
        let root = RecoveryFixtures.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try RecoveryFixtures.unrecoverableSession(id: UUID(), in: root)

        let recovery = SessionRecovery(store: SessionStore(root: root))
        let orphan = try #require(recovery.scan().offerable.first)
        #expect(recovery.keepWithoutRecovering(orphan))

        #expect(recovery.scan().offerable.isEmpty)
        #expect(recovery.scan().unrecoverable.count == 1)
        for source in [AudioSource.microphone, .systemAudio, .mixed] {
            let segment = directory.appendingPathComponent("\(source.rawValue)-0000.m4a")
            #expect(FileManager.default.fileExists(atPath: segment.path))
        }
    }

    @Test func clearingTheNotePutsTheRecordingBackInTheOffer() async throws {
        let root = RecoveryFixtures.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try RecoveryFixtures.unrecoverableSession(id: UUID(), in: root)

        let recovery = SessionRecovery(store: SessionStore(root: root))
        let orphan = try #require(recovery.scan().offerable.first)
        _ = await recovery.reassemble(orphan, keepSegments: true)
        #expect(recovery.scan().offerable.isEmpty)

        recovery.clearFailure(in: orphan.directory)
        #expect(recovery.scan().offerable.count == 1)
        #expect(recovery.scan().unrecoverable.isEmpty)
    }

    // MARK: - Partial recovery, which must be salvaged and labelled

    /// The lesson this project already learned once: one segment that died
    /// mid-write must not cost the user the intact segments beside it, and what
    /// comes back has to be labelled as partial.
    @Test func aPartialRecoverySalvagesTheIntactSegmentsAndSaysSo() async throws {
        let root = RecoveryFixtures.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Real segments from the real recorder, so the salvage is being proved
        // against audio the app would actually have written.
        let recorder = try SegmentedRecorder(directory: directory,
                                             source: .microphone,
                                             channels: 1,
                                             segmentSeconds: 1.0,
                                             bitRatePerChannel: 64_000)
        let rate = AudioFormats.sampleRate
        let blockFrames = Int(rate * 0.1)
        var phase = 0.0
        let increment = 2 * Double.pi * 440 / rate
        var block = [Float](repeating: 0, count: blockFrames)
        for _ in 0..<40 {
            for index in 0..<blockFrames {
                block[index] = Float(sin(phase)) * 0.5
                phase += increment
                if phase > 2 * Double.pi { phase -= 2 * Double.pi }
            }
            block.withUnsafeBufferPointer { recorder.write($0.baseAddress!, frames: blockFrames, channels: 1) }
        }
        _ = await recorder.finish(keepSegments: true)

        // Remove the joined track so the folder looks interrupted rather than
        // finished, then kill the last segment the way a crash would.
        try? FileManager.default.removeItem(
            at: directory.appendingPathComponent("microphone.m4a"))
        let segments = AudioConcatenator.usableSegments(
            AudioConcatenator.segmentURLs(in: directory, source: .microphone))
        #expect(segments.count > 2)
        try RecoveryFixtures.headerlessSegment(bytes: 100_000).write(to: segments[segments.count - 1])

        let recovery = SessionRecovery(store: SessionStore(root: root))
        let orphan = try #require(recovery.scan().offerable.first)
        let outcome = await recovery.reassemble(orphan, keepSegments: true)

        // Salvaged, not abandoned.
        #expect(outcome.didRecoverAudio)
        #expect(outcome.isPartial)
        #expect(outcome.recoveredDuration > 0)
        #expect(outcome.lostSegments.count == 1)
        #expect(outcome.failureRecord == nil)

        // Labelled, in the session the user opens.
        let session = try #require(outcome.session)
        let note = try #require(session.stopReasonDescription)
        #expect(note.contains("Recovered after an interrupted recording"))
        #expect(note.contains("1 segment(s) were still being written"))

        // A partial success is a success, so the offer stops.
        #expect(recovery.scan().offerable.isEmpty)
    }
}
