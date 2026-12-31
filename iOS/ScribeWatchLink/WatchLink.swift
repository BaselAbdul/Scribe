// The vocabulary the watch and the phone use to talk to each other.
//
// Compiled into both targets rather than shared through ScribeCore, and that is
// a deliberate choice with a cost worth naming: it means this file cannot use
// `RecordingState`, `formatDuration`, or anything else the rest of the app
// already has. The alternative was adding `.watchOS` to Package.swift's
// platforms and making ScribeCore build for the watch, which would have meant
// auditing every file in that target against a third platform — Settings and
// its UserDefaults suite, DiskGuard's statfs, SessionExport's file layout — for
// the sake of two enums and a formatter. The watch is a remote control. It
// should not need the recorder's model layer to be portable.
//
// So the wire types are declared here, standalone, and the phone translates at
// the boundary in PhoneWatchLink. If `RecordingState` ever gains a case, the
// compiler will not catch the omission here; PhoneWatchLink's switch is
// exhaustive over the real enum, which is where it will be caught instead.

import Foundation

/// Everything that crosses the WatchConnectivity boundary, in one namespace so
/// that neither side ends up with a top-level `Command` competing with
/// something in ScribeCore.
public enum WatchLink {

    /// The key `updateApplicationContext` and `sendMessage` payloads hang off.
    ///
    /// WatchConnectivity dictionaries have to be property-list types, which
    /// rules out sending a `Codable` directly. Encoding to JSON and posting a
    /// single `Data` under one key keeps the wire format in one place — here —
    /// rather than spread across hand-built dictionaries on both sides, where a
    /// key typo is a runtime surprise instead of a compile error.
    public static let payloadKey = "scribe.payload"

    // MARK: - Commands

    /// What the wrist can ask the phone to do.
    ///
    /// `refresh` is not a no-op: it is how the watch gets a current snapshot on
    /// appearing, without waiting for the phone to volunteer one. Everything
    /// else is a transport button.
    public enum Command: String, Codable, Sendable, CaseIterable {
        case start
        case pause
        case resume
        case stop
        case refresh
        /// Release the microphone that armed standby is holding.
        ///
        /// There is deliberately no `arm` to match it. Arming means activating
        /// an audio session, and iOS only permits that from the foreground —
        /// so a command to arm would work solely when the phone is already open
        /// in the user's hand, which is the one moment they do not need the
        /// watch for. Offering it would mean shipping a button that usually
        /// fails. Disarming has no such restriction: releasing hardware is
        /// always allowed, which is why this direction is the one that exists.
        case disarm
    }

    /// A command plus enough context to make the reply auditable.
    public struct Request: Codable, Sendable {
        public var command: Command
        /// The watch's clock when it sent this. Only used for logging — the
        /// watch and the phone do not share a clock and this code never assumes
        /// they do.
        public var sentAt: Date

        public init(command: Command, sentAt: Date = Date()) {
            self.command = command
            self.sentAt = sentAt
        }
    }

    // MARK: - Outcomes

    /// What the phone did about a command.
    ///
    /// The distinction between `refused` and `couldNotConfirmAudio` is the
    /// whole reason this type is not a `Bool`. A refusal means nothing started
    /// and the user should stop waiting. `couldNotConfirmAudio` means the
    /// recorder says it is running but no microphone buffers arrived in the
    /// window we waited — which is exactly the shape a background-start
    /// restriction takes, and it must not be allowed to look like success.
    public enum Outcome: Codable, Sendable, Equatable {
        /// Done, and the snapshot alongside proves it.
        case applied
        /// The phone understood and declined. The string is the reason, already
        /// written for a human.
        case refused(String)
        /// The command did not apply to the state the phone was actually in —
        /// pause when nothing is recording, start when already recording. Not
        /// an error, but not something to claim as success either.
        case notApplicable(String)
        /// The recorder entered the recording state but no audio arrived while
        /// the phone waited. Treated as a failure by the interface, because a
        /// recording of silence is worse than no recording.
        case couldNotConfirmAudio(String)
    }

    /// The state the watch draws.
    ///
    /// A flat snapshot rather than a stream of deltas, because the watch is
    /// asleep for most of the recording and any delta it missed would leave it
    /// permanently wrong. Every message carries the whole picture.
    public struct Snapshot: Codable, Sendable, Equatable {

        /// Mirrors `RecordingState`, translated at the boundary.
        public enum State: String, Codable, Sendable {
            case idle
            case recording
            case paused
            case stopping
        }

        /// Armed standby on the phone: the microphone held open so that a start
        /// from the wrist does not need an audio session iOS would refuse it.
        ///
        /// Armed is **not** recording, and this type is separate from `State`
        /// precisely so the two cannot be confused at a glance in either the
        /// wire format or the interface. A phone can be armed and idle, armed
        /// and recording, or recording without ever having been armed.
        public struct Armed: Codable, Sendable, Equatable {
            /// The microphone is being held. The orange indicator is lit on the
            /// phone for as long as this is true.
            public var isArmed: Bool
            /// Seconds until standby releases the microphone by itself, or nil
            /// when there is no timeout or a recording is running (which
            /// suspends the countdown).
            public var idleRemaining: TimeInterval?
            /// The level the standby microphone is seeing, so the watch can show
            /// that "armed" is a live claim rather than a label.
            public var level: Float

            public init(isArmed: Bool, idleRemaining: TimeInterval?, level: Float) {
                self.isArmed = isArmed
                self.idleRemaining = idleRemaining
                self.level = level
            }
        }

        public var state: State
        /// Media time — the length of the file — not wall-clock time. Scribe
        /// distinguishes the two everywhere else and the watch must not be the
        /// place that quietly conflates them, so this is the same number the
        /// phone's big timer shows.
        public var mediaElapsed: TimeInterval
        /// Time spent paused, so the watch can show the same divergence the
        /// phone does rather than implying a recording lost nothing.
        public var pausedDuration: TimeInterval
        /// Microphone buffer count since the recording began. The watch does
        /// not display it; it is the evidence behind
        /// `Outcome.couldNotConfirmAudio`, and it is carried in the snapshot so
        /// that a stale "recording" state with a frozen counter is diagnosable
        /// from the wrist.
        public var micCallbacks: Int
        /// Current input level, 0…1. Drawn as a meter, and the only thing on
        /// the watch that says the microphone is hearing a room rather than a
        /// pocket.
        public var micLevel: Float
        /// An interruption ended without the system's blessing to resume. The
        /// recording is paused and intact but only the user can restart it, so
        /// the watch has to say "Resume" and mean it rather than showing a
        /// recording that looks live.
        public var awaitingManualResume: Bool
        /// The phone's own error text, passed through unedited.
        public var lastError: String?
        public var statusMessage: String?
        /// The phone's clock when this was taken. Not used to compute elapsed
        /// time on the watch — see `WatchLink.Snapshot.projectedMediaElapsed` —
        /// but useful for telling a fresh snapshot from a stale one in a log.
        public var capturedAt: Date
        /// Whether the phone was in the foreground when it took this snapshot.
        /// Recorded for the background-start investigation and kept afterwards
        /// because it is the first thing worth knowing when a command behaves
        /// differently than it did in testing.
        public var phoneWasForeground: Bool
        /// Armed standby, when the phone reports on it.
        ///
        /// Optional, and that is what makes it safe to add. Synthesised
        /// `Codable` decodes a missing optional key as nil rather than throwing,
        /// so a watch running yesterday's build still decodes today's snapshot
        /// instead of failing the whole thing and leaving the wrist with no
        /// state at all. Nil means "the phone did not say", which is treated as
        /// not armed — the safe reading, since it makes the watch promise less
        /// rather than more.
        public var armed: Armed?

        /// Whether the phone is holding the microphone ready.
        public var isArmed: Bool { armed?.isArmed == true }

        public init(state: State,
                    mediaElapsed: TimeInterval,
                    pausedDuration: TimeInterval,
                    micCallbacks: Int,
                    micLevel: Float,
                    awaitingManualResume: Bool,
                    lastError: String?,
                    statusMessage: String?,
                    capturedAt: Date,
                    phoneWasForeground: Bool,
                    armed: Armed? = nil) {
            self.state = state
            self.mediaElapsed = mediaElapsed
            self.pausedDuration = pausedDuration
            self.micCallbacks = micCallbacks
            self.micLevel = micLevel
            self.awaitingManualResume = awaitingManualResume
            self.lastError = lastError
            self.statusMessage = statusMessage
            self.capturedAt = capturedAt
            self.phoneWasForeground = phoneWasForeground
            self.armed = armed
        }

        public static let unknownIdle = Snapshot(
            state: .idle, mediaElapsed: 0, pausedDuration: 0, micCallbacks: 0,
            micLevel: 0, awaitingManualResume: false, lastError: nil,
            statusMessage: nil, capturedAt: .distantPast, phoneWasForeground: false)

        /// Media time as of `now`, given that this snapshot was received at
        /// `receivedAt` *on the receiver's clock*.
        ///
        /// The extrapolation is anchored on the receiver's own clock rather
        /// than on `capturedAt`, because the watch and the phone do not agree
        /// on the time and the difference is routinely seconds. Anchoring on
        /// `capturedAt` would show a timer that jumps backwards on the first
        /// update, which looks exactly like a recording that lost audio.
        ///
        /// Only `recording` advances. That is what makes this the media clock
        /// and not the wall clock: a paused recording's file stops growing, so
        /// the number the watch shows has to stop too.
        public func projectedMediaElapsed(receivedAt: Date, now: Date = Date()) -> TimeInterval {
            guard state == .recording else { return mediaElapsed }
            return mediaElapsed + max(0, now.timeIntervalSince(receivedAt))
        }
    }

    /// The phone's answer to a command.
    public struct Reply: Codable, Sendable {
        public var outcome: Outcome
        public var snapshot: Snapshot

        public init(outcome: Outcome, snapshot: Snapshot) {
            self.outcome = outcome
            self.snapshot = snapshot
        }
    }

    // MARK: - Coding

    /// One coder for both directions, with dates as a fixed numeric format.
    ///
    /// `.iso8601` would have been friendlier to read in a log but the default
    /// `.deferredToDate` is what both ends get if this is forgotten, and
    /// mismatched date strategies decode as a garbage `Date` rather than as an
    /// error. Stating it explicitly in one place is the cheap way to make that
    /// impossible.
    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    public static func encode<T: Encodable>(_ value: T) -> [String: Any] {
        guard let data = try? encoder.encode(value) else { return [:] }
        return [payloadKey: data]
    }

    public static func decode<T: Decodable>(_ type: T.Type,
                                            from message: [String: Any]) -> T? {
        guard let data = message[payloadKey] as? Data else { return nil }
        return try? decoder.decode(type, from: data)
    }
}

// MARK: - Formatting

extension WatchLink {

    /// `H:MM:SS`, hours dropped when zero.
    ///
    /// A deliberate duplicate of ScribeCore's `formatDuration`, for the reason
    /// at the top of this file. Kept behind the namespace so that the copy
    /// compiled into the phone target cannot shadow the real one.
    public static func formatDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%d:%02d", m, s)
    }
}
