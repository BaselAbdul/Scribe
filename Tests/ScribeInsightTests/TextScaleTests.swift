import Foundation
import Testing
@testable import ScribeUI

@Suite("Text size")
struct TextScaleTests {
    @Test("It goes up and down in steps, stops at both ends, and is remembered")
    func steps() throws {
        let name = "\(NSTemporaryDirectory())scale-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let scale = TextScale(defaults: defaults)
        #expect(scale.factor == 1)
        for _ in 0..<9 { scale.grow() }
        #expect(scale.factor == 1.5 && !scale.canGrow && TextScale(defaults: defaults).factor == 1.5)
        for _ in 0..<9 { scale.shrink() }
        #expect(scale.factor == 0.9 && !scale.canShrink)
        scale.reset()
        #expect(TextScale(defaults: defaults).factor == 1)
        defaults.set(7.0, forKey: "textScale")
        #expect(TextScale(defaults: defaults).factor == 1.5)
    }
}
