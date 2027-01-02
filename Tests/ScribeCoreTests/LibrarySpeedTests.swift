import CryptoKit
import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore
import ScribeUI

@Suite("A library that does not get in the way")
@MainActor
struct LibrarySpeedTests {

    /// How a fingerprint was made until it turned out to be three quarters of the time it took
    /// to open a page. They are on disk in every library, so a faster way has to say the same.
    private func asBefore(_ segments: [TranscriptSegment], _ screen: [ScreenTextEntry]) -> String {
        func stamp(_ time: TimeInterval) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), time) }
        var content = ""
        for one in segments { content += one.text + "\u{1F}" + stamp(one.startMediaTime) + "\u{1E}" }
        for one in screen { content += one.text + "\u{1F}" + stamp(one.mediaTime) + "\u{1E}" }
        return "\(segments.count)-\(screen.count)-" + SHA256.hash(data: Data(content.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    @Test("A fingerprint is the same as it always was")
    func sameFingerprint() {
        var random = SystemRandomNumberGenerator()
        let words = ["we ship on friday", "یہ کام کل تک ہو جائے گا", "मुझे लगता है", "", "e\u{301}clair 🇵🇰"]
        let times: [TimeInterval] = [0, 0.0005, 0.0015, 1.0005, 2.5, 59.9995, 3_600.1234567, 86_399.9999, -0.0004, 1e7 + 0.1235] + (0..<400).map { _ in Double.random(in: 0...20_000, using: &random) }
        let lines = times.enumerated().map { TranscriptSegment(text: words[$0 % words.count], startMediaTime: $1, endMediaTime: $1 + 1) }
        let screen = [ScreenTextEntry(text: "Release 4.2\nTarget: Monday", mediaTime: 14.0625, lastSeenMediaTime: 300, appName: "Keynote")]
        #expect(TranscriptIndex.fingerprint(of: lines, screenText: screen) == asBefore(lines, screen))
        #expect(TranscriptIndex.fingerprint(of: []) == asBefore([], []))
        for line in lines { #expect(TranscriptIndex.fingerprint(of: [line]) == asBefore([line], [])) }
    }

    private func engine(_ count: Int = 3) throws -> (RecordingEngine, SessionStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)"), store = SessionStore(root: root.appendingPathComponent("Recordings"))
        for n in 0..<count {
            try store.save(Session(title: "Meeting \(n)", createdAt: Date(timeIntervalSince1970: 1_780_000_000 + Double(n)), duration: 60, tracks: [], transcript: [TranscriptSegment(text: "we ship on friday", startMediaTime: 1, endMediaTime: 3, source: .microphone)]))
        }
        let defaults = try #require(UserDefaults(suiteName: "\(NSTemporaryDirectory())library-\(UUID().uuidString)"))
        return (RecordingEngine(settings: Settings(defaults: defaults), store: store, support: root.appendingPathComponent("Support")), store, root)
    }

    private func until(_ what: String, _ done: () -> Bool) async { for _ in 0..<800 where !done() { try? await Task.sleep(for: .milliseconds(5)) }; #expect(done(), "\(what)") }

    @Test("The index is kept where it was told, and nowhere else")
    func staysInItsPlace() async throws {
        let (engine, _, root) = try engine(); defer { try? FileManager.default.removeItem(at: root) }
        let users = TranscriptIndexStore().url, before = try? FileManager.default.attributesOfItem(atPath: users.path)[.modificationDate] as? Date
        engine.reloadSessions()
        await until("read") { engine.hasReadSessionsFolder }
        let hits = await engine.searchTranscripts("friday")
        #expect(hits.count == 3 && engine.searchIndexSummary.sessions == 3)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Support/transcript-index.json").path))
        #expect((try? FileManager.default.attributesOfItem(atPath: users.path)[.modificationDate] as? Date) == before)
    }

    @Test("Reading a library in which nothing changed tells nobody that it did")
    func quietWhenTheSame() async throws {
        let (engine, store, root) = try engine(); defer { try? FileManager.default.removeItem(at: root) }
        var read = 0
        engine.onRead = { read += 1 }
        engine.reloadSessions()
        await until("first") { read == 1 && !engine.isReloadingSessions }
        nonisolated(unsafe) var changed = false
        withObservationTracking { _ = engine.sessions } onChange: { changed = true }
        engine.reloadSessions()
        await until("second") { !engine.isReloadingSessions }
        #expect(!changed && read == 1)

        var one = try #require(engine.sessions.first)
        one.title = "Another name"
        try store.save(one)
        engine.reloadSessions()
        await until("third") { read == 2 && !engine.isReloadingSessions }
        #expect(changed && engine.sessions.contains { $0.title == "Another name" } && engine.sessions.count == 3)
    }

    @Test("A changed meeting is found by its new words at once")
    func staysCurrent() async throws {
        let (engine, _, root) = try engine(); defer { try? FileManager.default.removeItem(at: root) }
        engine.reloadSessions()
        await until("read") { engine.hasReadSessionsFolder }
        #expect(await engine.searchTranscripts("monday").isEmpty)
        let id = try #require(engine.sessions.first?.id)
        engine.change(id) { $0.transcript[0].text = "we ship on monday" }
        #expect(await engine.searchTranscripts("monday").count == 1)
        #expect(await engine.searchTranscripts("friday").count == 2)
    }
}

@Suite("Worked out once")
struct RememberedTests {
    @Test("The same question is answered from memory, and another one is not")
    func once() {
        let known = Remembered<[Int], Int>()
        var times = 0
        func sum(_ numbers: [Int]) -> Int { known(numbers) { times += 1; return $0.reduce(0, +) } }
        #expect(sum([1, 2]) == 3 && sum([1, 2]) == 3 && times == 1)
        #expect(sum([1, 3]) == 4 && times == 2)
        #expect(sum([1, 2]) == 3 && times == 3)
    }

    @Test("Things are put beside each other only where there is room")
    func beside() {
        #expect(SideBySide.fits([100, 50], spacing: 10, in: 160))
        #expect(!SideBySide.fits([100, 50], spacing: 10, in: 155))
        #expect(SideBySide.fits([100, 50], spacing: 10, in: nil) && SideBySide.fits([], spacing: 10, in: 0))
    }
}
