import Foundation
import Testing
@testable import ScribeCore

/// What `Settings` stores for the appearance override.
///
/// Tested here rather than left to the interface because this is the half of
/// the feature a screenshot cannot show: a picker that applies the appearance
/// on the spot and forgets it on the next launch looks entirely correct in a
/// photograph of the screen.
@Suite("Appearance settings")
struct AppearanceSettingsTests {

    @MainActor
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe.appearance.\(UUID().uuidString)")!
    }

    @MainActor
    @Test("A fresh install follows the device")
    func freshInstallFollowsTheSystem() {
        #expect(Settings(defaults: makeDefaults()).appearance == .system)
    }

    @MainActor
    @Test("A chosen appearance survives a relaunch")
    func choiceSurvivesReload() {
        for choice in AppearancePreference.allCases {
            let defaults = makeDefaults()
            let settings = Settings(defaults: defaults)
            settings.appearance = choice
            #expect(Settings(defaults: defaults).appearance == choice)
        }
    }

    /// Going back to following the device is a choice like any other, and the
    /// one most likely to be stored as something that reads like "absent".
    @MainActor
    @Test("Returning to System is stored rather than inferred")
    func returningToSystemPersists() {
        let defaults = makeDefaults()
        let settings = Settings(defaults: defaults)
        settings.appearance = .dark
        settings.appearance = .system
        #expect(defaults.string(forKey: "appearance") == "system")
        #expect(Settings(defaults: defaults).appearance == .system)
    }

    /// A value from a build that offered something this one does not falls
    /// back to following the device, which is the answer that is never wrong.
    @MainActor
    @Test("An unrecognised stored value follows the device")
    func unrecognisedValueFallsBack() {
        let defaults = makeDefaults()
        defaults.set("sepia", forKey: "appearance")
        #expect(Settings(defaults: defaults).appearance == .system)
    }
}
