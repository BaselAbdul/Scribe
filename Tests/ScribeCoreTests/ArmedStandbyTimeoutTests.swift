import Foundation
import Testing
@testable import ScribeCore

/// The range and the wording of the standby idle timeout.
@Suite("Armed standby timeout")
struct ArmedStandbyTimeoutTests {

    @Test("The offered presets are all inside the supported range")
    func presetsAreValid() {
        for preset in ArmedStandbyTimeout.presets {
            #expect(preset >= ArmedStandbyTimeout.minimum)
            #expect(preset <= ArmedStandbyTimeout.maximum)
            #expect(ArmedStandbyTimeout.clamp(preset) == preset)
        }
        #expect(ArmedStandbyTimeout.presets.contains(ArmedStandbyTimeout.default))
        #expect(ArmedStandbyTimeout.presets.contains(ArmedStandbyTimeout.maximum))
    }

    @Test("Out-of-range values come back inside it")
    func clampingTheRange() {
        #expect(ArmedStandbyTimeout.clamp(30) == ArmedStandbyTimeout.minimum)
        #expect(ArmedStandbyTimeout.clamp(24 * 60 * 60) == ArmedStandbyTimeout.maximum)
        #expect(ArmedStandbyTimeout.clamp(90 * 60) == 90 * 60)
    }

    /// Zero is the user saying "never", and it is the one value that must pass
    /// through untouched — raising it to the minimum would silently replace a
    /// deliberate choice, and it is also what an old build's storage never
    /// contained, so it can only have come from this one.
    @Test("Zero means never and survives clamping")
    func zeroIsNever() {
        #expect(ArmedStandbyTimeout.clamp(0) == ArmedStandbyTimeout.never)
        #expect(ArmedStandbyTimeout.never == 0)
    }

    /// A negative or NaN timeout is a damaged preferences file rather than a
    /// choice, and reading it as "never" would turn that into a microphone
    /// that never closes.
    @Test("Nonsense falls back to the default rather than to never")
    func nonsenseIsNotNever() {
        #expect(ArmedStandbyTimeout.clamp(-1) == ArmedStandbyTimeout.default)
        #expect(ArmedStandbyTimeout.clamp(.nan) == ArmedStandbyTimeout.default)
        #expect(ArmedStandbyTimeout.clamp(.infinity) == ArmedStandbyTimeout.default)
    }

    /// The property's `didSet` corrects itself by assigning, which re-enters
    /// the observer. That only terminates because clamping twice is the same
    /// as clamping once.
    @Test("Clamping is idempotent")
    func clampingIsIdempotent() {
        for value in [-1, 0, 5, 60, 90 * 60, 43_200, 999_999] as [TimeInterval] {
            #expect(ArmedStandbyTimeout.clamp(ArmedStandbyTimeout.clamp(value))
                    == ArmedStandbyTimeout.clamp(value))
        }
    }

    @Test("Durations read as sentences")
    func labels() {
        #expect(ArmedStandbyTimeout.label(0) == "Never")
        #expect(ArmedStandbyTimeout.label(60) == "1 minute")
        #expect(ArmedStandbyTimeout.label(15 * 60) == "15 minutes")
        #expect(ArmedStandbyTimeout.label(60 * 60) == "1 hour")
        #expect(ArmedStandbyTimeout.label(2 * 60 * 60) == "2 hours")
        #expect(ArmedStandbyTimeout.label(90 * 60) == "1 hour 30 minutes")
        #expect(ArmedStandbyTimeout.label(8 * 60 * 60 + 60) == "8 hours 1 minute")
        // Above the ceiling it describes what will actually happen, not what
        // was asked for.
        #expect(ArmedStandbyTimeout.label(48 * 60 * 60) == "12 hours")
    }

    @Test("Only the long settings get the louder warning")
    func longnessThreshold() {
        #expect(ArmedStandbyTimeout.isLong(ArmedStandbyTimeout.never))
        #expect(ArmedStandbyTimeout.isLong(12 * 60 * 60))
        #expect(ArmedStandbyTimeout.isLong(6 * 60 * 60))
        #expect(!ArmedStandbyTimeout.isLong(4 * 60 * 60))
        #expect(!ArmedStandbyTimeout.isLong(15 * 60))
    }

    @Test("A custom value is recognised as not being a preset")
    func customValuesAreNotPresets() {
        #expect(ArmedStandbyTimeout.isPreset(60 * 60))
        #expect(!ArmedStandbyTimeout.isPreset(90 * 60))
        #expect(!ArmedStandbyTimeout.isPreset(ArmedStandbyTimeout.never))
    }
}

/// What `Settings` stores, and what it makes of what it finds on disk.
@Suite("Armed standby timeout settings")
struct ArmedStandbyTimeoutSettingsTests {

    @MainActor
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe.standby.\(UUID().uuidString)")!
    }

    @MainActor
    @Test("A fresh install gets an hour")
    func freshInstall() {
        let settings = Settings(defaults: makeDefaults())
        #expect(settings.armedStandbyIdleTimeout == ArmedStandbyTimeout.default)
    }

    @MainActor
    @Test("A custom duration survives a relaunch")
    func customSurvivesReload() {
        let defaults = makeDefaults()
        let settings = Settings(defaults: defaults)
        settings.armedStandbyIdleTimeout = 7 * 60 * 60 + 25 * 60
        #expect(Settings(defaults: defaults).armedStandbyIdleTimeout == 7 * 60 * 60 + 25 * 60)
    }

    /// The mistake `autoStopAfter` already made once: a stored zero read as an
    /// absent value gives a user who chose Never an hour instead, on every
    /// launch, with nothing to indicate their choice was discarded.
    @MainActor
    @Test("Never survives a relaunch")
    func neverSurvivesReload() {
        let defaults = makeDefaults()
        let settings = Settings(defaults: defaults)
        settings.armedStandbyIdleTimeout = ArmedStandbyTimeout.never
        #expect(settings.armedStandbyIdleTimeout == ArmedStandbyTimeout.never)
        #expect(Settings(defaults: defaults).armedStandbyIdleTimeout == ArmedStandbyTimeout.never)
    }

    /// Assigning out of range has to be corrected at the property rather than
    /// at each call site, because the phone now lets the user enter a number.
    @MainActor
    @Test("An out-of-range assignment is clamped as it is stored")
    func assignmentIsClamped() {
        let defaults = makeDefaults()
        let settings = Settings(defaults: defaults)
        settings.armedStandbyIdleTimeout = 72 * 60 * 60
        #expect(settings.armedStandbyIdleTimeout == ArmedStandbyTimeout.maximum)
        #expect(Settings(defaults: defaults).armedStandbyIdleTimeout == ArmedStandbyTimeout.maximum)
        settings.armedStandbyIdleTimeout = 5
        #expect(settings.armedStandbyIdleTimeout == ArmedStandbyTimeout.minimum)
    }

    /// Whatever an older build left behind still has to load. The ceiling was
    /// six hours and the floor a minute, so every value one could have written
    /// is inside the new range and must arrive unchanged.
    @MainActor
    @Test("A value stored by an older build loads unchanged")
    func legacyValuesLoad() {
        for stored in [60.0, 900.0, 3600.0, 21_600.0] {
            let defaults = makeDefaults()
            defaults.set(stored, forKey: "armedStandbyIdleTimeout")
            #expect(Settings(defaults: defaults).armedStandbyIdleTimeout == stored)
        }
    }

    @MainActor
    @Test("A corrupted value loads as the default rather than as never")
    func corruptedValueLoads() {
        let defaults = makeDefaults()
        defaults.set(-500.0, forKey: "armedStandbyIdleTimeout")
        #expect(Settings(defaults: defaults).armedStandbyIdleTimeout == ArmedStandbyTimeout.default)
    }
}
