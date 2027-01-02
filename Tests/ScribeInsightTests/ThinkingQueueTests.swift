import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight
@testable import ScribeMind

/// When meetings are read, and what makes it stop.
@MainActor
@Suite("ThinkingQueue")
struct ThinkingQueueTests {

    /// Holds a meeting open until the test lets it go.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var open = false
        func release() { lock.withLock { open = true } }
        func wait() async throws { while !lock.withLock({ open }) { try Task.checkCancellation(); try await Task.sleep(for: .milliseconds(5)) } }
    }

    struct Slow: ThinkingModel {
        let id = "slow"
        let calls: Counter
        var gate: Gate?
        /// The part at which the gate is, if not right after the first answer.
        var stopsAt: Int?
        var state: Health = .ready
        func reply(system: String, user: String, schema: String, window: Int) async throws -> Data {
            calls.add("reply")
            if user.contains(Prompts.extract) { calls.add("chapter") }
            if calls["chapter"] >= stopsAt ?? 0, calls["reply"] > 1 { try await gate?.wait() }
            return Data((user.contains(Prompts.restMark) ? #"{"runs":[]}"# : #"{"items":[]}"#).utf8)
        }
        func health() async -> Health { state }
        func unload() async { calls.add("unload") }
    }

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-\(UUID().uuidString)")
    var store: SessionStore { SessionStore(root: folder) }

    func meeting(lines: Int = 4) throws -> UUID {
        let session = Session(duration: Double(lines) * 5, tracks: [], transcript: (0..<lines).map {
            TranscriptSegment(text: "line number \($0) about the plan for the release and the budget", startMediaTime: Double($0) * 5,
                              endMediaTime: Double($0) * 5 + 4, source: .mixed)
        })
        try store.save(session)
        return session.id
    }

    func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<600 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(done(), "\(what)")
    }

    @Test("A finished meeting is read, saved and announced")
    func reads() async throws {
        let id = try meeting(), calls = Counter()
        let queue = ThinkingQueue(store: store, model: Slow(calls: calls), hasPower: { true }, hasRoom: { true })
        var told: [UUID] = []
        queue.onFinished = { told.append($0.sessionID) }
        queue.enqueue(id)
        await until("saved") { told == [id] }
        let saved = try #require(try InsightStore(store: store).load(id))
        #expect(saved.transcriptFingerprint == TranscriptIndex.fingerprint(of: try store.load(id: id).transcript))
        #expect(queue.status == .idle && queue.pending.isEmpty)
        await until("memory given back") { calls["unload"] >= 1 }
    }

    @Test("Two meetings in a row, and the model is loaded once")
    func twoInARow() async throws {
        let first = try meeting(), second = try meeting(), calls = Counter()
        let queue = ThinkingQueue(store: store, model: Slow(calls: calls), hasPower: { true }, hasRoom: { true })
        var told: [UUID] = []
        queue.onFinished = { told.append($0.sessionID) }
        queue.enqueue(first)
        queue.enqueue(second)
        await until("both") { told == [first, second] }
        await until("memory given back") { calls["unload"] >= 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls["unload"] == 1)
    }

    @Test("It waits while the Mac is short of memory, but not for ever, and not when the user asked")
    func crowded() async throws {
        let id = try meeting(), calls = Counter()
        var clock = Date()
        let queue = ThinkingQueue(store: store, model: Slow(calls: calls), hasPower: { true }, hasRoom: { false })
        queue.now = { clock }
        queue.enqueue(id)
        #expect(queue.status == .waitingForMemory && queue.pending == [id])
        clock += ThinkingQueue.patience - 60
        queue.poke()
        #expect(queue.status == .waitingForMemory)
        clock += 120
        queue.poke()
        await until("read all the same") { queue.status == .idle && queue.pending.isEmpty }

        let other = try meeting()
        queue.enqueue(other, asked: true)
        #expect(queue.isReading)
        await until("read at once") { queue.status == .idle }
    }

    @Test("A recording stops it at once, and it carries on from where it was")
    func recordingWins() async throws {
        let id = try meeting(lines: 400), calls = Counter(), gate = Gate()
        let queue = ThinkingQueue(store: store, model: Slow(calls: calls, gate: gate, stopsAt: 2), hasPower: { true }, hasRoom: { true })
        queue.enqueue(id)
        await until("some of it read") { calls["chapter"] >= 2 }
        queue.hold(.recording)
        #expect(queue.status == .idle && queue.pending == [id])
        let before = calls["chapter"]
        try await Task.sleep(for: .milliseconds(60))
        #expect(calls["chapter"] <= before + 1)
        gate.release()
        queue.release(.recording)
        await until("finished") { (try? InsightStore(store: store).load(id)) != nil }
        let whole = ChapterSplitter.split(lines: MeetingText(session: try store.load(id: id), deep: nil).lines, targetTokens: 1_400).count
        #expect(calls["chapter"] <= whole + 1, "started over instead of carrying on")
        #expect(!FileManager.default.fileExists(atPath: store.directory(for: id).appendingPathComponent("insights.partial.json").path))
    }

    @Test("Two reasons to wait are both respected")
    func twoReasons() async throws {
        let id = try meeting(), calls = Counter()
        let queue = ThinkingQueue(store: store, model: Slow(calls: calls), hasPower: { true }, hasRoom: { true })
        queue.hold(.recording); queue.hold(.improving)
        queue.enqueue(id)
        queue.release(.recording)
        try await Task.sleep(for: .milliseconds(40))
        #expect(calls["reply"] == 0)
        queue.release(.improving)
        await until("read") { (try? InsightStore(store: store).load(id)) != nil }
    }

    @Test("A nearly empty battery waits, unless the user asked")
    func battery() async throws {
        let id = try meeting(), calls = Counter()
        let queue = ThinkingQueue(store: store, model: Slow(calls: calls), hasPower: { false }, hasRoom: { true })
        queue.enqueue(id)
        await until("says why") { queue.status == .waitingForPower }
        #expect(calls["reply"] == 0)
        queue.enqueue(id, asked: true)
        await until("read") { (try? InsightStore(store: store).load(id)) != nil }
    }

    @Test("When Ollama is closed it says so and keeps the meeting waiting")
    func closed() async throws {
        let id = try meeting()
        let queue = ThinkingQueue(store: store, model: Slow(calls: Counter(), state: .notRunning), hasPower: { true }, hasRoom: { true })
        queue.enqueue(id)
        await until("says why") { queue.status == .unavailable(.notRunning) }
        #expect(queue.pending == [id])
    }

    @Test("A deleted meeting is dropped and its folder does not come back")
    func deleted() async throws {
        let id = try meeting(lines: 200), calls = Counter()
        let queue = ThinkingQueue(store: store, model: Slow(calls: calls), hasPower: { true }, hasRoom: { true })
        queue.enqueue(id)
        await until("started") { calls["reply"] >= 1 }
        try store.delete(id: id)
        queue.forget(id)
        try await Task.sleep(for: .milliseconds(80))
        #expect(!FileManager.default.fileExists(atPath: store.directory(for: id).path))
        #expect(queue.pending.isEmpty)
    }

    @Test("An empty transcript is not a meeting to read")
    func empty() async throws {
        let session = Session(duration: 5, tracks: [])
        try store.save(session)
        let calls = Counter()
        let queue = ThinkingQueue(store: store, model: Slow(calls: calls), hasPower: { true }, hasRoom: { true })
        queue.enqueue(session.id)
        await until("passed over") { queue.pending.isEmpty && queue.status == .idle }
        #expect(calls["reply"] == 0)
    }

    @Test("What the user ticked off stays ticked off when a meeting is read again")
    func choicesSurvive() async throws {
        let id = try meeting()
        let line = try store.load(id: id).transcript[0]
        try InsightStore(store: store).save(MeetingInsights(sessionID: id, transcriptFingerprint: "old", modelID: "m", brief: [], insights: [
            Insight(kind: .commitment, text: "x", evidence: [Evidence(lineIDs: [line.id], quote: "q", start: 0, end: 4, origin: .speech)], state: .done)],
            coverage: []))
        let queue = ThinkingQueue(store: store, model: Slow(calls: Counter()), hasPower: { true }, hasRoom: { true })
        queue.enqueue(id)
        await until("read again") { (try? InsightStore(store: store).load(id))??.transcriptFingerprint != "old" }
        #expect(try InsightStore(store: store).load(id)?.insights.first?.state == .done)
    }
}
