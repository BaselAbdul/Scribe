import Testing
@testable import ScribeCore

/// The window was reorganised, and a saved choice from before it has to land
/// somewhere sensible.
@Suite("PaneMigration")
struct PaneMigrationTests {

    @Test("Old panes lead to what replaced them", arguments: [
        ("sessions", "meetings"), ("search", "ask"), ("transcript", "live"), ("permissions", "settings"), ("settings", "settings"),
        ("today", "today"), ("meetings", "meetings"), ("promises", "promises"), ("ask", "ask"), ("live", "live"), ("nonsense", "today"), ("", "today"),
    ])
    func mapping(_ stored: String, _ expected: String) {
        #expect(PaneMigration.pane(for: stored) == expected)
    }
}
