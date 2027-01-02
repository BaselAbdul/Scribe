import Foundation
import Testing
@testable import ScribeCore

/// Choosing where recordings are saved, and moving the ones already saved.
///
/// The case that matters throughout is the external disk that is not plugged
/// in, because it is indistinguishable from a first run if you only check
/// whether the folder exists.
@Suite("Storage location")
struct StorageLocationTests {

    private func temporaryDirectory() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-storage-tests-\(UUID().uuidString)",
                                    isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeSession(in root: URL, bytes: Int = 1024) -> UUID {
        let id = UUID()
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = Data(repeating: 0x41, count: bytes)
        try? data.write(to: directory.appendingPathComponent("mixed.m4a"))
        try? Data("{}".utf8).write(to: directory.appendingPathComponent("session.json"))
        return id
    }

    // MARK: Choosing a folder

    @Test func anUnsetLocationMeansTheDefault() {
        let defaults = UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe-test-\(UUID().uuidString)")!
        #expect(SessionStore.configuredRoot(defaults: defaults) == SessionStore.defaultRoot)
        #expect(SessionStore.storageLocationProblem(defaults: defaults) == nil)
    }

    @Test func aChosenFolderIsUsedWhenItIsWritable() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe-test-\(UUID().uuidString)")!
        defaults.set(root.path, forKey: SessionStore.recordingsDirectoryKey)

        #expect(SessionStore.configuredRoot(defaults: defaults).path == root.path)
        #expect(SessionStore.storageLocationProblem(defaults: defaults) == nil)
    }

    /// The disconnected external disk. Recording into nowhere is worse than
    /// recording into the wrong place, so this falls back rather than failing —
    /// but it must not do so silently.
    @Test func anUnreachableFolderFallsBackAndSaysSo() {
        let defaults = UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe-test-\(UUID().uuidString)")!
        defaults.set("/Volumes/NoSuchDisk/Scribe",
                     forKey: SessionStore.recordingsDirectoryKey)

        #expect(SessionStore.configuredRoot(defaults: defaults) == SessionStore.defaultRoot)

        let problem = SessionStore.storageLocationProblem(defaults: defaults)
        #expect(problem != nil)
        #expect(problem?.contains("/Volumes/NoSuchDisk/Scribe") == true)
        // Says where the recordings are going instead, which is the thing the
        // user has to know in order not to go looking in the wrong place.
        #expect(problem?.contains(SessionStore.defaultRoot.path(percentEncoded: false)) == true)
    }

    /// A folder that does not exist yet is fine if its parent is writable. That
    /// is a first run; a missing parent is a missing disk.
    @Test func aFolderThatDoesNotExistYetIsUsableIfItsParentIs() {
        let parent = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }

        #expect(SessionStore.isUsable(parent.appendingPathComponent("Scribe", isDirectory: true)))
        #expect(!SessionStore.isUsable(URL(fileURLWithPath: "/Volumes/NoSuchDisk/Scribe")))
    }

    @Test func theStoreReadsTheConfiguredFolder() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        #expect(store.root == root)
    }

    // MARK: Moving what is already recorded

    @Test func movingCarriesEveryRecordingAcross() {
        let source = temporaryDirectory()
        let destination = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        let ids = (0..<3).map { _ in makeSession(in: source) }

        let survey = SessionRelocation.survey(source)
        #expect(survey.count == 3)
        #expect(survey.bytes > 0)

        let outcome = SessionRelocation.move(from: source, to: destination)

        #expect(outcome.moved == 3)
        #expect(outcome.isCompleteSuccess)
        for id in ids {
            let moved = destination.appendingPathComponent(id.uuidString)
                .appendingPathComponent("mixed.m4a")
            #expect(FileManager.default.fileExists(atPath: moved.path))
        }
        #expect(SessionRelocation.survey(source).count == 0)
    }

    /// Nothing is overwritten. Deciding which copy of a meeting to destroy is
    /// not a decision this code gets to make on the user's behalf.
    @Test func aRecordingAlreadyAtTheDestinationIsLeftAlone() {
        let source = temporaryDirectory()
        let destination = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        let id = makeSession(in: source, bytes: 16)
        // A different recording of the same name already at the destination.
        let existing = destination.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try? Data(repeating: 0x42, count: 999).write(to: existing.appendingPathComponent("mixed.m4a"))

        let outcome = SessionRelocation.move(from: source, to: destination)

        #expect(outcome.moved == 0)
        #expect(outcome.skipped == 1)
        // The one that was already there is untouched, and so is the source.
        let kept = try? Data(contentsOf: existing.appendingPathComponent("mixed.m4a"))
        #expect(kept?.count == 999)
        #expect(FileManager.default.fileExists(
            atPath: source.appendingPathComponent(id.uuidString).path))
    }

    /// Exports and anything else the user keeps beside their recordings are not
    /// recordings, and a move should not sweep them up.
    @Test func onlyRecordingFoldersAreMoved() {
        let source = temporaryDirectory()
        let destination = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        _ = makeSession(in: source)
        let exports = source.appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        try? Data("x".utf8).write(to: exports.appendingPathComponent("notes.md"))

        let outcome = SessionRelocation.move(from: source, to: destination)

        #expect(outcome.moved == 1)
        #expect(FileManager.default.fileExists(atPath: exports.path))
        #expect(!FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("Exports").path))
    }

    @Test func movingIntoTheSameFolderDoesNothing() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = makeSession(in: root)

        let outcome = SessionRelocation.move(from: root, to: root)

        #expect(outcome.moved == 0)
        #expect(outcome.failures.isEmpty)
        #expect(SessionRelocation.survey(root).count == 1)
    }

    @Test func progressIsReportedAndEndsAtTheTotal() {
        let source = temporaryDirectory()
        let destination = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        for _ in 0..<4 { _ = makeSession(in: source) }

        let reports = OSAllocatedUnfairLockBox()
        _ = SessionRelocation.move(from: source, to: destination) { done, total in
            reports.append((done, total))
        }

        let seen = reports.value
        #expect(seen.last?.done == 4)
        #expect(seen.allSatisfy { $0.total == 4 })
    }
}

/// Collects progress callbacks, which arrive on whatever thread the move is on.
private final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [(done: Int, total: Int)] = []

    func append(_ value: (done: Int, total: Int)) {
        lock.lock(); defer { lock.unlock() }
        storage.append(value)
    }

    var value: [(done: Int, total: Int)] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}
