import AVFoundation
import Foundation
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeTranscribe

/// Measures search by meaning. On real meetings it prints numbers and nothing that was said.
enum MeaningProbe {
    /// `--meaning-create`: gives Ollama the model from Scribe's own folder.
    static func create() async throws {
        let folder = WhisperModelStore.standardDirectory
        try await OllamaMeaning().create(from: ModelSet.meaning.files.map { (folder.appendingPathComponent($0.fileName), $0.sha256) })
        print("ready: \(await OllamaMeaning().isReady())")
    }

    struct Clip: Decodable { var clip: String }
    struct Turn: Decodable { var start, end: Double; var text: String }

    /// `--meaning-real <gold folder> <readings>`: a question is made about each of twenty lines
    /// that were heard surely, and looked for among all of them by sound alone.
    static func real(_ folder: URL, _ name: String) async throws {
        let heard = try JSONDecoder().decode([String: [Turn]].self, from: Data(contentsOf: folder.appendingPathComponent("heard-\(name).json"))), model = OllamaMeaning(), mind = OllamaClient()
        var pieces: [(text: String, sound: Data)] = []
        for (clip, turns) in heard.sorted(by: { $0.key < $1.key }) {
            let samples = try read(folder.appendingPathComponent("audio/\(clip)-mixed.wav"))
            for turn in turns where turn.end - turn.start >= 2 && turn.text.split(separator: " ").count >= 6 {
                pieces.append((turn.text, wave(Array(samples[min(samples.count, Int(turn.start * 16_000))..<min(samples.count, Int(turn.end * 16_000))]))))
            }
        }
        struct Reply: Decodable { var question: String }
        var asked: [(piece: Int, question: String)] = []
        for index in stride(from: 0, to: pieces.count, by: max(1, pieces.count / 20)) {
            if let reply = try? await mind.ask(Reply.self, system: "Write one short plain English question that this sentence from a meeting answers or is about. Name its subject in other words than the sentence does.", user: pieces[index].text,
                                              schema: #"{"type":"object","properties":{"question":{"type":"string"}},"required":["question"]}"#, window: 4_096) { asked.append((index, reply.question)) }
        }
        await mind.unload()
        let began = Date()
        var sounds: [[Float]] = []
        for start in stride(from: 0, to: pieces.count, by: 16) { sounds += try await model.sounds(pieces[start..<min(pieces.count, start + 16)].map(\.sound)) }
        let took = Date().timeIntervalSince(began), words = try await model.words(pieces.map { "title: none | text: \($0.text)" }), questions = try await model.words(asked.map { "task: search result | query: \($0.question)" })
        func ranks(_ vectors: [[Float]]) -> [Int] {
            zip(asked, questions).map { one, wanted in
                let near = vectors.map { zip(MeetingMeaning.near($0), MeetingMeaning.near(wanted)).reduce(0) { $0 + $1.0 * $1.1 } }
                return near.count { $0 > near[one.piece] } + 1
            }
        }
        for (title, vectors) in [("by sound", sounds), ("by words", words)] {
            let all = ranks(vectors)
            print("\(title): \(all.count { $0 == 1 }) first, \(all.count { $0 <= 3 }) in the first three, \(all.count { $0 <= 5 }) in the first five, of \(all.count) questions among \(pieces.count) pieces")
        }
        print(String(format: "%.2f s for each sound", took / Double(max(1, pieces.count))))
    }

    /// `--meaning-ask <questions> <cases>…`: whether Ask looks in the right place, by words alone
    /// and with meaning.
    static func ask(_ questions: URL, _ cases: [URL]) async throws {
        var sessions: [Session] = []
        for url in cases {
            for one in MindProbe.parse(try String(contentsOf: url, encoding: .utf8)) {
                sessions.append(Session(title: one.title, duration: Double(one.lines.count) * 5, tracks: [], transcript: one.lines.enumerated().filter { $0.element.who != "Screen" }.map {
                    TranscriptSegment(text: $0.element.text, startMediaTime: Double($0.offset) * 5, endMediaTime: Double($0.offset) * 5 + 4.5, source: .mixed)
                }))
            }
        }
        var index = TranscriptIndex()
        index.rebuild(from: sessions)
        let meaning = MeaningIndex(model: OllamaMeaning())
        for session in sessions { await meaning.put(try await MeaningIndex.understand(session, fingerprint: "", with: OllamaMeaning()) { _ in nil }, for: session.id) }
        let asked = try String(contentsOf: questions, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("//") }.map { line in let cut = line.components(separatedBy: " | "); return (cut[0], cut[1]) }
        // The third needs no large model to look for other words, and so no seconds to wait.
        for (title, engine, asks) in [("words alone", AskEngine(model: OllamaClient()), true), ("with meaning", AskEngine(model: OllamaClient(), meaning: meaning), true), ("meaning, no extra words", AskEngine(model: OllamaClient(), meaning: meaning), false)]
        where CommandLine.arguments.last != "quick" || !asks {
            var ranks: [Int] = []
            for (question, want) in asked {
                let places = await engine.places(for: question, index: index, insights: [], asksForWords: asks)
                ranks.append((places.firstIndex { $0.contains(want) } ?? 98) + 1)
                if ranks.last! > 3 { print("  \(title), \(ranks.last! > 90 ? "not found" : "place \(ranks.last!)"): \(question)") }
            }
            print("\(title): right place first in \(ranks.count { $0 == 1 }), among the first three in \(ranks.count { $0 <= 3 }), among those read in \(ranks.count { $0 <= 24 }), of \(ranks.count)")
        }
        await OllamaClient().unload()
    }

    static func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url), buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    static func wave(_ samples: [Float]) -> Data { WaveFile.data(samples, rate: 16_000) }
}
