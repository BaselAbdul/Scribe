import Foundation
import Testing
@testable import ScribeCore

/// Recording by itself, for the apps somebody chose, and with time to say no.
@Suite("AutoStart")
struct AutoStartTests {
    static let zoom = MeetingApp(bundleIdentifier: "us.zoom.xos", name: "Zoom", response: .automatic)
    static let chrome = MeetingApp(bundleIdentifier: "com.google.Chrome", name: "Google Chrome", response: .automatic)
    static let start = Date(timeIntervalSince1970: 1_000_000)
    static func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    @Test("Five seconds to say no, and then it records")
    func countdown() {
        var auto = AutoStart(app: Self.zoom, at: Self.start)
        #expect(auto.step(now: Self.at(0), isUsingMicrophone: true) == .countdown(5))
        #expect(auto.step(now: Self.at(3.2), isUsingMicrophone: true) == .countdown(2))
        #expect(auto.step(now: Self.at(5), isUsingMicrophone: true) == .record)
    }

    @Test("In a browser it waits first, because a page may only be testing the microphone")
    func browser() {
        var auto = AutoStart(app: Self.chrome, at: Self.start)
        #expect(auto.step(now: Self.at(1), isUsingMicrophone: true) == .wait)
        #expect(auto.step(now: Self.at(19), isUsingMicrophone: true) == .wait)
        #expect(auto.step(now: Self.at(20), isUsingMicrophone: true) == .countdown(5))
        #expect(auto.step(now: Self.at(25), isUsingMicrophone: true) == .record)
        var test = AutoStart(app: Self.chrome, at: Self.start)
        _ = test.step(now: Self.at(1), isUsingMicrophone: true)
        #expect(test.step(now: Self.at(12), isUsingMicrophone: false) == .giveUp)
    }

    @Test("A call that ends during the countdown is not recorded")
    func hungUp() {
        var auto = AutoStart(app: Self.zoom, at: Self.start)
        _ = auto.step(now: Self.at(1), isUsingMicrophone: true)
        // Muting lets go of the microphone for a moment.
        #expect(auto.step(now: Self.at(2), isUsingMicrophone: false) == .countdown(3))
        #expect(auto.step(now: Self.at(5), isUsingMicrophone: false) == .giveUp)
    }

    @Test("What was chosen for one app counts for that app only")
    func perApp() {
        var apps = [MeetingApp(bundleIdentifier: "a", name: "A", response: .automatic), MeetingApp(bundleIdentifier: "b", name: "B", response: .off), MeetingApp(bundleIdentifier: "c", name: "C")]
        func decide(_ id: String, _ response: MeetingDetection.Response = .ask) -> MeetingPromptPolicy.Decision {
            var policy = MeetingPromptPolicy()
            return policy.decide(call: MeetingCall(bundleIdentifier: id, startedAt: Self.start), watchedApps: apps, response: response, isRecording: false)
        }
        #expect(decide("a") == .startRecording(apps[0]))
        #expect(decide("c") == .prompt(apps[2]))
        if case .ignore = decide("b") {} else { Issue.record("B was to be left alone") }
        if case .ignore = decide("a", .off) {} else { Issue.record("Off is off for everybody") }
        apps[2].response = .ask
        #expect(decide("c", .automatic) == .prompt(apps[2]))
    }

    @Test("Two apps at once ask once")
    func once() {
        var policy = MeetingPromptPolicy()
        let apps = [Self.zoom, MeetingApp(bundleIdentifier: "b", name: "B")]
        #expect(policy.decide(call: MeetingCall(bundleIdentifier: "b", startedAt: Self.start), watchedApps: apps, response: .ask, isRecording: false, hasOffer: false) == .prompt(apps[1]))
        if case .ignore = policy.decide(call: MeetingCall(bundleIdentifier: "us.zoom.xos", startedAt: Self.at(1)), watchedApps: apps, response: .ask, isRecording: false, hasOffer: true) {} else { Issue.record("One question at a time") }
        // It was not put to the user, so it may be later.
        #expect(policy.decide(call: MeetingCall(bundleIdentifier: "us.zoom.xos", startedAt: Self.at(2)), watchedApps: apps, response: .ask, isRecording: false, hasOffer: false) == .startRecording(Self.zoom))
    }

    @Test("A list of apps from an older Scribe still opens")
    func older() throws {
        let old = Data(#"[{"bundleIdentifier":"us.zoom.xos","name":"Zoom"}]"#.utf8)
        #expect(try JSONDecoder().decode([MeetingApp].self, from: old) == [MeetingApp(bundleIdentifier: "us.zoom.xos", name: "Zoom")])
    }
}
