#if os(macOS)
import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore
import ScribeTranscribe

/// The helper is a separate program that can crash, hang or lie. None of that
/// may cost a recording or a transcript.
@Suite("DeepTranscriptRunner")
@MainActor
struct DeepTranscriptRunnerTests {

    /// A library with one recording in it and a shell script for a helper.
    final class Bench {
        let root: URL
        let store: SessionStore
        var session: Session
        let helper: URL

        init(helper body: String) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("deep-\(UUID().uuidString)")
            store = SessionStore(root: root.appendingPathComponent("library"))
            session = Session(title: "Stand-Up", duration: 60,
                              tracks: [.init(source: .mixed, fileName: "mixed.m4a", duration: 60,
                                             sampleRate: 48_000, channelCount: 2, byteCount: 1, segmentCount: 1)],
                              transcript: [TranscriptSegment(text: "we ship on friday", startMediaTime: 1,
                                                             endMediaTime: 3)])
            try store.save(session)
            try Data("audio".utf8).write(to: store.url(for: session.tracks[0], in: session))
            helper = root.appendingPathComponent("helper.sh")
            let result = DeepResult(sessionID: session.id,
                                    segments: [TranscriptSegment(text: "we ship the build on friday",
                                                                 startMediaTime: 1, endMediaTime: 3,
                                                                 speakerID: "you", certainty: .sure)],
                                    people: [SessionPerson(id: "you", isUser: true)],
                                    spans: [SpeechSpan(start: 0, end: 60, kind: .speech)])
            try result.encoded().write(to: root.appendingPathComponent("good.json"))
            try ("#!/bin/bash\nOUT=\"$7\"; GOOD=\"\(root.path)/good.json\"; STARTED=\"\(root.path)/started\"\n"
                 + "echo x >> \"$STARTED\"\n" + body + "\n").write(to: helper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        var saved: Data? { try? Data(contentsOf: store.metadataURL(for: session.id)) }
        var starts: Int {
            ((try? String(contentsOf: root.appendingPathComponent("started"), encoding: .utf8)) ?? "")
                .split(separator: "\n").count
        }

        @MainActor func runner(audio: @escaping @Sendable (URL) -> DeepTranscriptRunner.AudioState = { _ in .ready },
                               replaced: @escaping @MainActor (Session) -> Void = { _ in }) -> DeepTranscriptRunner {
            DeepTranscriptRunner(store: store, helper: helper, models: root, needs: ModelSet(files: []), audioState: audio, onReplaced: replaced)
        }
    }

    static let good = #"""
    echo 'library chatter'
    echo '{"progress":{"stage":"people","fraction":0.5}}'
    cp "$GOOD" "$OUT"
    echo '{"done":{}}'
    """#

    func until(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("A good result replaces the transcript, and the old one is kept")
    func goodResult() async throws {
        let bench = try Bench(helper: Self.good)
        var delivered: Session?
        let runner = bench.runner(replaced: { delivered = $0 })
        runner.enqueue(bench.session.id)
        #expect(await until { runner.status == .finished(bench.session.id) })

        let now = try bench.store.load(id: bench.session.id)
        #expect(now.transcript.first?.text == "we ship the build on friday")
        #expect(now.people?.first?.isUser == true)
        #expect(delivered == now)
        #expect(bench.store.archivedTranscriptURLs(for: bench.session.id).count == 1)
        let kept = bench.store.directory(for: bench.session.id).appendingPathComponent("deep-transcript.json")
        #expect(try DeepResult.read(from: Data(contentsOf: kept)).spans.count == 1)
    }

    @Test("Whatever goes wrong, the saved recording does not change by one byte", arguments: [
        "exit 1",
        "kill -SEGV $$",
        #"echo '{"failed":{"message":"no model"}}'; exit 1"#,
        #"echo '{"done":{}}'"#,                                     // claims success, wrote nothing
        #"echo 'not json' > "$OUT"; echo '{"done":{}}'"#,
        #"head -c 40 "$GOOD" > "$OUT"; exit 1"#,
        #"sed 's/"formatVersion":1/"formatVersion":9/' "$GOOD" > "$OUT"; echo '{"done":{}}'"#,
        #"sed 's/"end":60/"end":20/' "$GOOD" > "$OUT"; echo '{"done":{}}'"#,
    ])
    func failuresChangeNothing(body: String) async throws {
        let bench = try Bench(helper: body)
        let before = bench.saved
        let runner = bench.runner()
        runner.enqueue(bench.session.id)
        #expect(await until { if case .failed = runner.status { true } else { false } })
        #expect(bench.saved == before)
        #expect(bench.store.archivedTranscriptURLs(for: bench.session.id).isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: bench.store.directory(for: bench.session.id).path)
        #expect(Set(left) == ["session.json", "mixed.m4a"])
    }

    @Test("The helper's own explanation reaches the user")
    func helperMessage() async throws {
        let bench = try Bench(helper: #"echo '{"failed":{"message":"The speaker model is missing."}}'; exit 1"#)
        let runner = bench.runner()
        runner.enqueue(bench.session.id)
        #expect(await until { runner.status == .failed(bench.session.id, "The speaker model is missing.") })
    }

    /// The rule everything else gives way to.
    @Test("Recording stops the helper within a second, and it starts again afterwards")
    func recordingComesFirst() async throws {
        // Ignores a polite request to stop, as a model stuck in the GPU would.
        let bench = try Bench(helper: """
        trap '' TERM
        if [ "$(wc -l < "$STARTED")" -eq 1 ]; then echo $$ > "$STARTED.pid"; while true; do sleep 0.05; done; fi
        \(Self.good)
        """)
        let runner = bench.runner()
        runner.enqueue(bench.session.id)
        let pidFile = bench.root.appendingPathComponent("started.pid")
        #expect(await until { FileManager.default.fileExists(atPath: pidFile.path) })
        try await Task.sleep(for: .milliseconds(50))
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))

        runner.hold()
        #expect(await until(1) { kill(pid, 0) != 0 })
        #expect(runner.pending == [bench.session.id])

        try await Task.sleep(for: .milliseconds(150))
        #expect(bench.starts == 1)
        runner.release()
        #expect(await until { runner.status == .finished(bench.session.id) })
        #expect(bench.starts == 2)
    }

    /// The stopped helper takes a moment to die, and tidies up when it does.
    @Test("Starting again at once is not spoiled by the pass that was stopped")
    func quickRestart() async throws {
        let bench = try Bench(helper: """
        trap '' TERM
        if [ "$(wc -l < "$STARTED")" -eq 1 ]; then while true; do sleep 0.05; done; fi
        cp "$GOOD" "$OUT"; sleep 0.8; echo '{"done":{}}'
        """)
        let runner = bench.runner()
        runner.enqueue(bench.session.id)
        #expect(await until { bench.starts == 1 })
        runner.hold()
        runner.release()
        #expect(await until { if case .running = runner.status { false } else { bench.starts == 2 } })
        #expect(runner.status == .finished(bench.session.id))
    }

    @Test("Nothing starts while a recording is running")
    func heldFromTheStart() async throws {
        let bench = try Bench(helper: Self.good)
        let runner = bench.runner()
        runner.hold()
        runner.enqueue(bench.session.id)
        try await Task.sleep(for: .milliseconds(150))
        #expect(bench.starts == 0)
        #expect(runner.pending == [bench.session.id])
    }

    @Test("Asking twice runs once")
    func duplicatesCollapse() async throws {
        let bench = try Bench(helper: "sleep 0.2\n" + Self.good)
        let runner = bench.runner()
        runner.enqueue(bench.session.id)
        runner.enqueue(bench.session.id)
        #expect(await until { runner.status == .finished(bench.session.id) })
        #expect(runner.pending.isEmpty && bench.starts == 1)
    }

    @Test("Audio still in iCloud is waited for, not reported as silence")
    func cloudAudioWaits() async throws {
        let bench = try Bench(helper: Self.good)
        let runner = bench.runner(audio: { _ in .downloading })
        runner.enqueue(bench.session.id)
        #expect(await until { runner.status == .waitingForAudio(bench.session.id) })
        #expect(bench.starts == 0)
        #expect(runner.pending == [bench.session.id])
    }

    @Test("Audio that is gone is said to be gone")
    func missingAudioFails() async throws {
        let bench = try Bench(helper: Self.good)
        let runner = bench.runner(audio: { _ in .missing })
        runner.enqueue(bench.session.id)
        #expect(await until { if case .failed = runner.status { true } else { false } })
        #expect(bench.starts == 0 && runner.pending.isEmpty)
    }

    @Test("Without the helper installed, nothing is attempted and it says so")
    func noHelper() throws {
        let bench = try Bench(helper: Self.good)
        let runner = DeepTranscriptRunner(store: bench.store, helper: nil, models: bench.root, needs: ModelSet(files: []),
                                          audioState: { _ in .ready }, onReplaced: { _ in })
        runner.enqueue(bench.session.id)
        #expect(runner.status == .unavailable)
        #expect(!runner.isAvailable && runner.pending.isEmpty)
    }

    @Test("A deleted recording is dropped, even in the middle of its pass")
    func forgetting() async throws {
        let bench = try Bench(helper: "sleep 5\n" + Self.good)
        let runner = bench.runner()
        runner.enqueue(bench.session.id)
        #expect(await until { bench.starts == 1 })
        try bench.store.delete(id: bench.session.id)
        runner.forget(bench.session.id)
        #expect(runner.status == .idle && runner.pending.isEmpty)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!FileManager.default.fileExists(atPath: bench.store.directory(for: bench.session.id).path))
    }

    @Test("Moving the library drops work queued for the old one")
    func movingTheLibrary() throws {
        let bench = try Bench(helper: Self.good)
        let runner = bench.runner()
        runner.hold()
        runner.enqueue(bench.session.id)
        runner.adopt(SessionStore(root: bench.root.appendingPathComponent("elsewhere")))
        #expect(runner.pending.isEmpty)
    }

    // MARK: The swap

    @Test("A transcript changed while the helper worked is not overwritten")
    func changedMeanwhile() throws {
        let bench = try Bench(helper: "")
        let started = TranscriptIndex.fingerprint(of: bench.session.transcript)
        bench.session.transcript[0].text = "corrected by hand"
        try bench.store.save(bench.session)
        let before = bench.saved
        let deep = try DeepResult.read(from: Data(contentsOf: bench.root.appendingPathComponent("good.json")))
        #expect(throws: DeepSwap.Problem.changedMeanwhile) {
            try DeepSwap.apply(deep, to: bench.session.id, in: bench.store, startedFrom: started)
        }
        #expect(bench.saved == before)
    }

    @Test("A name or marker added meanwhile survives the swap")
    func otherEditsSurvive() throws {
        let bench = try Bench(helper: "")
        let started = TranscriptIndex.fingerprint(of: bench.session.transcript)
        bench.session.title = "Renamed"
        bench.session.markers = [Marker(mediaTime: 5, source: .mac)]
        try bench.store.save(bench.session)
        let deep = try DeepResult.read(from: Data(contentsOf: bench.root.appendingPathComponent("good.json")))
        let swapped = try DeepSwap.apply(deep, to: bench.session.id, in: bench.store, startedFrom: started)
        #expect(swapped.title == "Renamed" && swapped.markers?.count == 1)
    }

    @Test("If the old transcript cannot be kept, it is not replaced")
    func archiveFailureBlocksTheSwap() throws {
        let bench = try Bench(helper: "")
        let before = bench.saved
        let folder = bench.store.directory(for: bench.session.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let deep = try DeepResult.read(from: Data(contentsOf: bench.root.appendingPathComponent("good.json")))
        #expect(throws: (any Error).self) {
            try DeepSwap.apply(deep, to: bench.session.id, in: bench.store,
                               startedFrom: TranscriptIndex.fingerprint(of: bench.session.transcript))
        }
        #expect(bench.saved == before)
    }
}
#endif
