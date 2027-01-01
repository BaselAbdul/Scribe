import Foundation
import Testing
@testable import ScribeCore

/// What is written has to be what is read at the next start, or the index of a whole library is
/// made again every time Scribe is opened.
@Suite("Index on disk")
struct IndexOnDiskTests {
    private func session(_ n: Int) -> Session {
        Session(title: "Meeting \(n)", createdAt: Date(timeIntervalSince1970: 1_780_000_000.123 + Double(n)), duration: 60, tracks: [],
                transcript: [TranscriptSegment(text: "we ship on friday", startMediaTime: 1.0005, endMediaTime: 3, source: .microphone), TranscriptSegment(text: "یہ کام کل تک ہو جائے گا", startMediaTime: 4, endMediaTime: 6, source: .systemAudio)])
    }

    @Test("An index that was saved is used at the next start, and nothing is done again")
    func comesBack() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("index-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let sessions = (0..<4).map(session), store = TranscriptIndexStore(url: url)
        var index = TranscriptIndex()
        #expect(index.rebuild(from: sessions) == 4)
        store.save(index)
        var again = store.load()
        #expect(again.sessionCount == 4)
        #expect(again.rebuild(from: sessions) == 0)
        #expect(again.search("friday").count == 4)
    }
}
