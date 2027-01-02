import Foundation
import Testing
@testable import ScribeCore

@Suite("Reading side by side")
struct SideBySideTests {
    @Test("Order is kept, and nothing is lost or done twice", arguments: [0, 1, 7, 2_000])
    func order(count: Int) {
        let all = Array(0..<count)
        #expect(all.sideBySide { $0 * 3 } == all.map { $0 * 3 })
        #expect(all.sideBySide { $0 % 3 == 0 ? nil : $0 }.compactMap(\.self) == all.filter { $0 % 3 != 0 })
    }

    @Test("A library is read whole, newest first, without the meetings that cannot be read")
    func library() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("side-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        for n in 0..<60 { try store.save(Session(title: "\(n)", createdAt: Date(timeIntervalSince1970: Double((n * 37) % 60) * 1_000), duration: 1, tracks: [], transcript: [])) }
        let broken = UUID()
        try store.createDirectory(for: broken)
        try Data("{".utf8).write(to: root.appendingPathComponent(broken.uuidString).appendingPathComponent("session.json"))
        let all = store.loadAll()
        #expect(all.count == 60 && all.map(\.createdAt) == all.map(\.createdAt).sorted(by: >))
    }
}
