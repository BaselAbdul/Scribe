#if os(macOS)
import Foundation
import Observation
import ServiceManagement

/// Whether Scribe opens with the Mac.
///
/// A recorder that is not running notices no meeting. Whoever restarts a Mac on Monday and
/// forgets to open it has nothing of that day.
@MainActor
@Observable
public final class LoginItem {
    public enum State: Sendable, Equatable { case on, off, needsApproval }

    @MainActor public protocol Service: AnyObject {
        var state: State { get }
        func register() throws
        func unregister() throws
    }

    public static let shared = LoginItem(service: System())

    private(set) public var state: State
    private(set) public var problem: String?
    public var isOn: Bool { state == .on }
    public var needsApproval: Bool { state == .needsApproval }
    /// Once, and never somebody who has it on.
    public private(set) var shouldAsk: Bool

    @ObservationIgnored private let service: any Service
    @ObservationIgnored private let defaults: UserDefaults

    init(service: any Service, defaults: UserDefaults = .standard) {
        self.service = service
        self.defaults = defaults
        state = service.state
        shouldAsk = service.state == .off && !defaults.bool(forKey: "askedToOpenAtLogin")
    }

    /// It can be switched off in System Settings at any time.
    public func look() { state = service.state }

    public func set(_ wanted: Bool) {
        problem = nil
        do { try wanted ? service.register() : service.unregister() } catch {
            problem = "Your Mac did not accept that. You can add Scribe by hand in System Settings, General, Login Items."
        }
        look()
    }

    public func answered(_ yes: Bool) {
        defaults.set(true, forKey: "askedToOpenAtLogin")
        shouldAsk = false
        if yes { set(true) }
    }

    public func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    // MARK: Started by the Mac

    /// Whether the Mac opened Scribe, and not the user. Then no window is shown.
    public static let isLoginStart: Bool = {
        #if DEBUG
        if CommandLine.arguments.contains("--as-login") { return true }
        #endif
        return startedAtLogin(loggedIn: lastLogin(), started: Date(), isOn: SMAppService.mainApp.status == .enabled)
    }()

    /// Nothing tells an app who started it. But with this on it is always running by the time
    /// somebody could open it, so a start right after logging in is the Mac's.
    nonisolated static func startedAtLogin(loggedIn: Date?, started: Date, isOn: Bool) -> Bool {
        guard isOn, let loggedIn else { return false }
        return (0..<120).contains(started.timeIntervalSince(loggedIn))
    }

    private nonisolated static func lastLogin() -> Date? {
        setutxent()
        defer { endutxent() }
        var last: Date?
        while let entry = getutxent() {
            guard entry.pointee.ut_type == USER_PROCESS else { continue }
            let line = withUnsafeBytes(of: entry.pointee.ut_line) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if line == "console" { last = Date(timeIntervalSince1970: Double(entry.pointee.ut_tv.tv_sec)) }
        }
        return last
    }

    private final class System: Service {
        var state: State {
            switch SMAppService.mainApp.status {
            case .enabled: .on
            case .requiresApproval: .needsApproval
            default: .off
            }
        }
        func register() throws { try SMAppService.mainApp.register() }
        func unregister() throws { try SMAppService.mainApp.unregister() }
    }
}
#endif
