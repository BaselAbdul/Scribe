import Foundation
import Testing
@testable import ScribeCore

/// When Scribe offers to record a meeting, and — mostly — when it keeps quiet.
///
/// The offers are easy. The value of this type is entirely in the refusals: a
/// recorder that asks "shall I record this?" twice during one meeting is worse
/// than one that never asks at all, because the second prompt arrives while the
/// user is speaking.
extension MeetingPromptPolicy.Decision {
    var isPrompt: Bool { if case .prompt = self { return true }; return false }
    var isStart: Bool { if case .startRecording = self { return true }; return false }
    var app: MeetingApp? {
        switch self {
        case .prompt(let app), .startRecording(let app): return app
        case .ignore: return nil
        }
    }
}

@Suite("MeetingPromptPolicy")
struct MeetingDetectionTests {

    let zoom = "us.zoom.xos"
    let apps = [MeetingApp(bundleIdentifier: "us.zoom.xos", name: "Zoom")]
    let start = Date(timeIntervalSince1970: 1_700_000_000)

    func call(_ bundleIdentifier: String, at offset: TimeInterval = 0) -> MeetingCall {
        MeetingCall(bundleIdentifier: bundleIdentifier, startedAt: start.addingTimeInterval(offset))
    }

    @Test("A watched app opening the microphone is offered")
    func watchedAppIsOffered() {
        var policy = MeetingPromptPolicy()
        #expect(policy.decide(call: call(zoom), watchedApps: apps,
                              response: .ask, isRecording: false).isPrompt)
    }

    @Test("Automatic starts recording instead of asking")
    func automaticStarts() {
        var policy = MeetingPromptPolicy()
        #expect(policy.decide(call: call(zoom), watchedApps: apps,
                              response: .automatic, isRecording: false).isStart)
    }

    @Test("Off means off")
    func offIsOff() {
        var policy = MeetingPromptPolicy()
        #expect(policy.decide(call: call(zoom), watchedApps: apps,
                              response: .off, isRecording: false).isPrompt == false)
    }

    @Test("An app that is not on the list is ignored")
    func unwatchedAppIsIgnored() {
        var policy = MeetingPromptPolicy()
        #expect(policy.decide(call: call("com.apple.Music"), watchedApps: apps,
                              response: .ask, isRecording: false).isPrompt == false)
    }

    /// The worst possible interruption: asking whether to record the meeting
    /// that is already being recorded.
    @Test("Nothing is offered while a recording is running")
    func neverInterruptsARecording() {
        var policy = MeetingPromptPolicy()
        #expect(policy.decide(call: call(zoom), watchedApps: apps,
                              response: .ask, isRecording: true).isPrompt == false)
        #expect(policy.decide(call: call(zoom), watchedApps: apps,
                              response: .automatic, isRecording: true).isStart == false)
    }

    // MARK: Not nagging

    @Test("The same call is only ever offered once")
    func oneOfferPerCall() {
        var policy = MeetingPromptPolicy()
        #expect(policy.decide(call: call(zoom), watchedApps: apps,
                              response: .ask, isRecording: false).isPrompt)
        #expect(policy.decide(call: call(zoom), watchedApps: apps,
                              response: .ask, isRecording: false).isPrompt == false)
    }

    /// Muting and unmuting in Zoom drops and retakes the microphone. Without a
    /// gap rule, every unmute would look like a new meeting and prompt again —
    /// which is exactly the nagging this has to avoid, and it would happen
    /// during the call rather than at the start of it.
    @Test("Muting and unmuting during a call does not prompt again")
    func unmuteIsNotANewMeeting() {
        var policy = MeetingPromptPolicy()
        _ = policy.decide(call: call(zoom), watchedApps: apps,
                          response: .ask, isRecording: false)
        for offset in [5.0, 30.0, 119.0] {
            #expect(policy.decide(call: call(zoom, at: offset), watchedApps: apps,
                                  response: .ask, isRecording: false).isPrompt == false,
                    "unmute at +\(offset)s should not be a new meeting")
        }
    }

    /// The other half of the gap rule: two genuinely separate meetings each
    /// deserve their own offer. A policy that only ever asks once per app would
    /// silently miss the afternoon call.
    @Test("A later, separate call is offered again")
    func aSecondMeetingIsOffered() {
        var policy = MeetingPromptPolicy()
        _ = policy.decide(call: call(zoom), watchedApps: apps,
                          response: .ask, isRecording: false)
        #expect(policy.decide(call: call(zoom, at: 3_600), watchedApps: apps,
                              response: .ask, isRecording: false).isPrompt)
    }

    @Test("Silencing an app stops offers for it, and only for it")
    func silencingIsPerApp() {
        let both = apps + [MeetingApp(bundleIdentifier: "com.google.Chrome", name: "Chrome")]
        var policy = MeetingPromptPolicy()
        policy.silence(zoom)
        #expect(policy.isSilenced(zoom))
        #expect(policy.decide(call: call(zoom, at: 10_000), watchedApps: both,
                              response: .ask, isRecording: false).isPrompt == false)
        #expect(policy.decide(call: call("com.google.Chrome"), watchedApps: both,
                              response: .ask, isRecording: false).isPrompt)
    }

    @Test("A silenced app can be unsilenced")
    func silencingIsReversible() {
        var policy = MeetingPromptPolicy()
        policy.silence(zoom)
        policy.unsilence(zoom)
        #expect(policy.decide(call: call(zoom), watchedApps: apps,
                              response: .ask, isRecording: false).isPrompt)
    }

    /// Silencing has to beat automatic too. "Never for this app" said to a
    /// prompt is meaningless if flipping to automatic starts recording it
    /// anyway.
    @Test("Silencing an app also stops it starting a recording automatically")
    func silencingBeatsAutomatic() {
        var policy = MeetingPromptPolicy()
        policy.silence(zoom)
        #expect(policy.decide(call: call(zoom), watchedApps: apps,
                              response: .automatic, isRecording: false).isStart == false)
    }

    @Test("Every refusal says why")
    func refusalsAreExplained() {
        var policy = MeetingPromptPolicy()
        let decision = policy.decide(call: call("com.apple.Music"), watchedApps: apps,
                                     response: .ask, isRecording: false)
        guard case .ignore(let reason) = decision else {
            Issue.record("expected an explained refusal, got \(decision)")
            return
        }
        #expect(!reason.isEmpty)
    }

    // MARK: Helper processes

    /// Enumerated on this machine while Chrome was playing audio: the process
    /// holding the audio was `com.google.Chrome.helper`, and Teams appeared as
    /// three `com.microsoft.teams2.helper` processes plus a `.modulehost`. The
    /// parent bundle identifier never opens the microphone at all.
    ///
    /// Matching on equality would therefore have produced a feature that
    /// watched exactly the right list of apps and never once fired.
    @Test("The helper process that actually holds the microphone is matched")
    func helperProcessesMatchTheirApp() {
        let watched = MeetingDetection.defaultApps
        #expect(MeetingDetection.match("com.google.Chrome.helper", in: watched)?.name
                == "Google Chrome")
        #expect(MeetingDetection.match("com.microsoft.teams2.helper", in: watched)?.name
                == "Microsoft Teams")
        #expect(MeetingDetection.match("com.microsoft.teams2.modulehost", in: watched)?.name
                == "Microsoft Teams")
        #expect(MeetingDetection.match("com.google.Chrome", in: watched)?.name
                == "Google Chrome")
    }

    /// The dot in the prefix test is load-bearing: `com.microsoft.teams` must
    /// not swallow `com.microsoft.teams2`, which is a different application.
    @Test("A prefix that is not a child process is not a match")
    func prefixesDoNotOverreach() {
        let teams = [MeetingApp(bundleIdentifier: "com.microsoft.teams", name: "Teams")]
        #expect(MeetingDetection.match("com.microsoft.teams2", in: teams) == nil)
        #expect(MeetingDetection.match("com.microsoft.teamsomething", in: teams) == nil)
        #expect(MeetingDetection.match("com.microsoft.teams.helper", in: teams) != nil)
    }

    @Test("An unrelated app is still not matched")
    func unrelatedIsNotMatched() {
        #expect(MeetingDetection.match("com.apple.Music", in: MeetingDetection.defaultApps) == nil)
    }

    /// The offer has to name something the user recognises. "com.google.Chrome.
    /// helper just opened the microphone" is not a question anyone can answer.
    @Test("The offer names the app, not the helper process")
    func offersNameTheApp() {
        var policy = MeetingPromptPolicy()
        let decision = policy.decide(call: call("com.google.Chrome.helper"),
                                     watchedApps: MeetingDetection.defaultApps,
                                     response: .ask, isRecording: false)
        #expect(decision.app?.name == "Google Chrome")
    }

    /// Teams opens the microphone from several helpers at once. Each is a
    /// separate process object firing a separate notification, and without
    /// normalising to the parent app that is three prompts for one meeting.
    @Test("Several helpers of one app are one meeting")
    func siblingHelpersAreOneMeeting() {
        var policy = MeetingPromptPolicy()
        let watched = MeetingDetection.defaultApps
        #expect(policy.decide(call: call("com.microsoft.teams2.helper"),
                              watchedApps: watched, response: .ask,
                              isRecording: false).isPrompt)
        #expect(policy.decide(call: call("com.microsoft.teams2.modulehost", at: 1),
                              watchedApps: watched, response: .ask,
                              isRecording: false).isPrompt == false)
    }

    /// "Never for this app", answered to a prompt raised by a helper, has to
    /// silence the app — including its other helpers.
    @Test("Silencing an app silences its helpers too")
    func silencingCoversHelpers() {
        var policy = MeetingPromptPolicy()
        policy.silence("com.google.Chrome")
        #expect(policy.decide(call: call("com.google.Chrome.helper"),
                              watchedApps: MeetingDetection.defaultApps,
                              response: .ask, isRecording: false).isPrompt == false)
    }

    // MARK: The shipped list

    @Test("The default list covers the apps on this machine")
    func defaultsCoverTheObviousApps() {
        let identifiers = Set(MeetingDetection.defaultApps.map(\.bundleIdentifier))
        #expect(identifiers.contains("us.zoom.xos"))
        // This machine has a Microsoft Teams virtual audio device installed.
        #expect(identifiers.contains { $0.hasPrefix("com.microsoft.teams") })
        // Google Meet has no app of its own, so a browser has to stand in.
        #expect(identifiers.contains("com.google.Chrome"))
    }

    @Test("The defaults have no duplicate identifiers")
    func defaultsAreUnique() {
        let identifiers = MeetingDetection.defaultApps.map(\.bundleIdentifier)
        #expect(Set(identifiers).count == identifiers.count)
    }
}

/// Settings has to remember an edited list exactly, including an empty one.
@Suite("Meeting app settings")
struct MeetingAppSettingsTests {

    @MainActor
    func makeSettings() -> (Settings, UserDefaults) {
        let suite = "\(NSTemporaryDirectory())scribe.meeting.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (Settings(defaults: defaults), defaults)
    }

    @MainActor
    @Test("A new install watches the shipped list")
    func defaultsOutOfTheBox() {
        let (settings, _) = makeSettings()
        #expect(settings.meetingApps.count == MeetingDetection.defaultApps.count)
        #expect(settings.meetingDetection == .off)
    }

    @MainActor
    @Test("Adding is idempotent and keeps a usable name")
    func addingAnApp() {
        let (settings, _) = makeSettings()
        settings.restoreDefaultMeetingApps()
        let before = settings.meetingApps.count
        settings.addMeetingApp(bundleIdentifier: "com.example.Huddle", name: "Huddle")
        settings.addMeetingApp(bundleIdentifier: "com.example.Huddle", name: "Huddle again")
        #expect(settings.meetingApps.count == before + 1)
        #expect(settings.meetingApps.last?.name == "Huddle")
        // A blank name would leave an unidentifiable row in the settings list.
        settings.addMeetingApp(bundleIdentifier: "com.example.Nameless", name: "  ")
        #expect(settings.meetingApps.last?.name == "com.example.Nameless")
    }

    /// A user who removes Safari must not find it back after a relaunch — which
    /// is what would happen if the defaults were re-applied whenever the stored
    /// list looked "empty enough".
    @MainActor
    @Test("An emptied list stays empty across a reload")
    func removalSurvivesReload() {
        let (settings, defaults) = makeSettings()
        for app in MeetingDetection.defaultApps { settings.removeMeetingApp(app.bundleIdentifier) }
        #expect(settings.meetingApps.isEmpty)
        let reloaded = Settings(defaults: defaults)
        #expect(reloaded.meetingApps.isEmpty)
    }

    @MainActor
    @Test("The chosen response survives a reload")
    func responseSurvivesReload() {
        let (settings, defaults) = makeSettings()
        settings.meetingDetection = .automatic
        #expect(Settings(defaults: defaults).meetingDetection == .automatic)
    }
}
