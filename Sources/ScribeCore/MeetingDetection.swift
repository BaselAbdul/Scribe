import Foundation

/// An app whose use of the microphone is taken to mean a meeting has started.
///
/// Stored by bundle identifier and matched on that, because the display name is
/// localised and changes between releases. The name is carried alongside purely
/// so the settings list can show something a person recognises.
public struct MeetingApp: Codable, Identifiable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var name: String
    /// What to do for this app. `nil` for what was chosen for all of them.
    public var response: MeetingDetection.Response?

    public var id: String { bundleIdentifier }

    public init(bundleIdentifier: String, name: String, response: MeetingDetection.Response? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.response = response
    }
}

/// Which apps count, and what to do when one of them opens the microphone.
public enum MeetingDetection {

    /// Whether this platform can tell that another app has taken the
    /// microphone.
    ///
    /// macOS can, through the Core Audio HAL. iOS cannot, and not for want of
    /// trying: the platform does not publish what other apps are doing with the
    /// microphone, and there is no background process an app could keep alive
    /// to watch even if it did.
    ///
    /// Asked by the interface so the iOS settings screen says that plainly
    /// instead of showing a switch that could never do anything. The honest
    /// counterpart on a phone is calendar naming, which is a separate feature
    /// that does work there.
    public static var isAppDetectionSupported: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// The starting list, editable afterwards.
    ///
    /// A default rather than a hardcoding: the point of shipping a list is that
    /// it is wrong for somebody, and the two apps this user actually runs —
    /// Teams, which installs a virtual audio device on this machine, and Zoom —
    /// are no more inevitable than anyone else's. Browsers are here because
    /// Google Meet has no app of its own; that does mean a browser opening the
    /// microphone for anything at all will look like a meeting, which is a real
    /// false positive and the reason a prompt is the default rather than
    /// starting to record unasked.
    public static let defaultApps: [MeetingApp] = [
        MeetingApp(bundleIdentifier: "us.zoom.xos", name: "Zoom"),
        MeetingApp(bundleIdentifier: "com.microsoft.teams", name: "Microsoft Teams"),
        MeetingApp(bundleIdentifier: "com.microsoft.teams2", name: "Microsoft Teams"),
        MeetingApp(bundleIdentifier: "com.google.Chrome", name: "Google Chrome"),
        MeetingApp(bundleIdentifier: "com.apple.Safari", name: "Safari"),
        MeetingApp(bundleIdentifier: "com.cisco.webexmeetingsapp", name: "Webex"),
        MeetingApp(bundleIdentifier: "com.tinyspeck.slackmacgap", name: "Slack"),
        MeetingApp(bundleIdentifier: "com.hnc.Discord", name: "Discord"),
        MeetingApp(bundleIdentifier: "com.apple.FaceTime", name: "FaceTime"),
    ]

    /// The watched app a bundle identifier belongs to, or `nil`.
    ///
    /// Not equality, and this is the single most important detail in the
    /// feature. Every modern conferencing app runs its audio in a child
    /// process, and it is the child that holds the microphone. Enumerated on
    /// this machine: Chrome's audio comes from `com.google.Chrome.helper`,
    /// never from `com.google.Chrome`, and Teams appears three times as
    /// `com.microsoft.teams2.helper` and once as `com.microsoft.teams2.
    /// modulehost`. Matching on equality would have watched the right list of
    /// apps and never fired for any of them — a feature that looks implemented,
    /// passes its unit tests, and silently never works.
    ///
    /// So a call matches when the identifier is the watched one or is a child
    /// of it. The dot matters: it stops `com.microsoft.teams` claiming
    /// `com.microsoft.teams2`, which is a different app.
    public static func match(_ bundleIdentifier: String,
                             in apps: [MeetingApp]) -> MeetingApp? {
        // Longest first, so `com.microsoft.teams2` wins over `com.microsoft.
        // teams` for an identifier that could be read as a child of either.
        apps.sorted { $0.bundleIdentifier.count > $1.bundleIdentifier.count }
            .first { app in
                bundleIdentifier == app.bundleIdentifier
                || bundleIdentifier.hasPrefix(app.bundleIdentifier + ".")
            }
    }

    /// What to do when a watched app starts using the microphone.
    public enum Response: String, Codable, CaseIterable, Sendable {
        /// Do not watch at all. The default: a recorder that starts noticing
        /// what other apps are doing should be something the user turned on.
        case off
        /// Offer, and wait to be told.
        case ask
        /// Start recording immediately.
        case automatic

        public var label: String {
            switch self {
            case .off: return "Leave it alone"
            case .ask: return "Ask me"
            case .automatic: return "Record by itself"
            }
        }
    }
}

/// A single continuous stretch of one app holding the microphone.
///
/// Identity is the app plus when it started, which is what makes "the same
/// call" a well-defined thing to have already asked about. Two Zoom calls
/// twenty minutes apart are different calls and each deserves its own prompt;
/// one Zoom call whose microphone state flickers as somebody mutes and unmutes
/// is one call and deserves one.
public struct MeetingCall: Hashable, Sendable {
    public let bundleIdentifier: String
    public let startedAt: Date

    public init(bundleIdentifier: String, startedAt: Date) {
        self.bundleIdentifier = bundleIdentifier
        self.startedAt = startedAt
    }
}

/// Decides whether a detected call is worth interrupting the user about.
///
/// Separate from the Core Audio watching so it can be tested without any audio
/// hardware, and so the same rules apply wherever detection comes from — this
/// is Mac-only today because macOS is the only platform that will tell you what
/// another app is doing with the microphone, but a calendar-driven equivalent
/// on the phone would want exactly these rules about not asking twice.
///
/// The whole value of this type is in what it refuses to do. A recorder that
/// asks "shall I record this?" twice during one meeting is worse than one that
/// never asks, because the second prompt arrives while the user is talking.
public struct MeetingPromptPolicy: Sendable {

    public enum Decision: Equatable, Sendable {
        case ignore(String)
        /// Carries the watched app rather than the process that fired, so the
        /// offer says "Google Chrome" and not "com.google.Chrome.helper".
        case prompt(MeetingApp)
        case startRecording(MeetingApp)
    }

    /// Calls already offered, so the same one is never offered twice — whether
    /// it was accepted, declined or simply left on screen.
    private var handled: Set<MeetingCall> = []
    /// Apps the user has told to stop asking, for the rest of the session.
    private var silenced: Set<String> = []

    /// How close together two stretches of microphone use have to be to count
    /// as one call. Mute and unmute in Zoom drops and retakes the microphone,
    /// and without this each unmute would be a new meeting.
    public static let sameCallGap: TimeInterval = 120

    public init() {}

    public mutating func decide(call: MeetingCall,
                                watchedApps: [MeetingApp],
                                response: MeetingDetection.Response,
                                isRecording: Bool,
                                hasOffer: Bool = false,
                                now: Date = Date()) -> Decision {
        guard response != .off else { return .ignore("Meeting detection is off") }
        guard let app = MeetingDetection.match(call.bundleIdentifier, in: watchedApps) else {
            return .ignore("\(call.bundleIdentifier) is not on the watched list")
        }
        let response = app.response ?? response
        guard response != .off else { return .ignore("\(app.name) is to be left alone") }
        // One question at a time.
        guard !hasOffer else { return .ignore("Another app is being asked about") }
        // The most important case, and the easiest to get wrong: never
        // interrupt a recording that is already running to ask whether to
        // record.
        guard !isRecording else { return .ignore("Already recording") }
        guard !silenced.contains(app.bundleIdentifier) else {
            return .ignore("Asked not to offer for \(app.name) again")
        }
        // Keyed to the app rather than the process, so Teams opening the
        // microphone from three helpers at once is one meeting and one offer.
        let normalised = MeetingCall(bundleIdentifier: app.bundleIdentifier,
                                     startedAt: call.startedAt)
        guard !hasHandled(normalised) else { return .ignore("Already offered for this call") }

        handled.insert(normalised)
        return response == .automatic ? .startRecording(app) : .prompt(app)
    }

    /// True when this call, or one close enough in time to be the same one, has
    /// already been put to the user.
    public func hasHandled(_ call: MeetingCall) -> Bool {
        handled.contains { previous in
            previous.bundleIdentifier == call.bundleIdentifier
            && abs(previous.startedAt.timeIntervalSince(call.startedAt)) < Self.sameCallGap
        }
    }

    /// "Don't ask again for this app", which is the answer a user gives when
    /// the app on the list is a browser and the microphone was for something
    /// else entirely.
    public mutating func silence(_ bundleIdentifier: String) {
        silenced.insert(bundleIdentifier)
    }

    public mutating func unsilence(_ bundleIdentifier: String) {
        silenced.remove(bundleIdentifier)
    }

    public func isSilenced(_ bundleIdentifier: String) -> Bool {
        silenced.contains(bundleIdentifier)
    }

    /// Forgets everything. Deliberately not called on a timer: silences last
    /// for the run of the app, and clearing them is something the user does.
    public mutating func reset() {
        handled.removeAll()
        silenced.removeAll()
    }
}
