#if os(macOS)
import Foundation
import Testing
@testable import ScribeAudio

@Suite("LoginItem")
@MainActor
struct LoginItemTests {
    final class System: LoginItem.Service {
        var state = LoginItem.State.off, refuses = false, calls: [String] = []
        func register() throws { calls.append("register"); if refuses { throw CocoaError(.featureUnsupported) }; state = .on }
        func unregister() throws { calls.append("unregister"); state = .off }
    }
    func defaults() -> UserDefaults { UserDefaults(suiteName: "\(NSTemporaryDirectory())login-\(UUID().uuidString)")! }

    @Test("The setting is what the Mac says, and not a copy of it")
    func readsTheSystem() {
        let system = System(), item = LoginItem(service: system, defaults: defaults())
        #expect(!item.isOn)
        item.set(true)
        #expect(item.isOn && system.calls == ["register"])
        // Switched off in System Settings, behind Scribe's back.
        system.state = .off; item.look()
        #expect(!item.isOn)
        system.state = .needsApproval; item.look()
        #expect(!item.isOn && item.needsApproval)
    }

    @Test("It asks once, and not somebody who has it on already")
    func asksOnce() {
        let store = defaults(), system = System()
        #expect(LoginItem(service: system, defaults: store).shouldAsk)
        LoginItem(service: system, defaults: store).answered(false)
        #expect(!LoginItem(service: system, defaults: store).shouldAsk && system.calls.isEmpty)
        system.state = .on
        #expect(!LoginItem(service: system, defaults: defaults()).shouldAsk)
    }

    @Test("When the Mac refuses, it says what to do instead")
    func refused() {
        let system = System(), item = LoginItem(service: system, defaults: defaults())
        system.refuses = true
        item.answered(true)
        #expect(!item.isOn && item.problem?.contains("System Settings") == true)
    }

    @Test("Started with the Mac means shortly after logging in, and only when it is asked to be", arguments: [(5.0, true, true), (80, true, true), (600, true, false), (5, false, false), (-3, true, false)])
    func startedAtLogin(after: Double, isOn: Bool, expected: Bool) {
        let login = Date(timeIntervalSince1970: 1_000_000)
        #expect(LoginItem.startedAtLogin(loggedIn: login, started: login.addingTimeInterval(after), isOn: isOn) == expected)
        #expect(!LoginItem.startedAtLogin(loggedIn: nil, started: login, isOn: true))
    }
}
#endif
