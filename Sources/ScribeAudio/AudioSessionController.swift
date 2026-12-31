// iOS only. macOS has no AVAudioSession at all: capture there is a Core Audio
// HAL matter and nothing can take the input away mid-recording except a device
// disappearing, which `RecordingEngine` already watches for. On iOS the
// session is the whole story — the OS can and will hand the microphone to a
// phone call, to Siri, or to another app, and it expects to be asked politely
// for it back.
#if os(iOS)

import AVFoundation
import Foundation
import Observation
import ScribeCore
import os

public enum AudioSessionError: LocalizedError {
    case configurationFailed(String)
    case activationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .configurationFailed(let m): "Could not configure the audio session: \(m)"
        case .activationFailed(let m): "Could not activate the audio session: \(m)"
        }
    }
}

/// Owns the `AVAudioSession` for a recording, and everything the system can do
/// to one while it is running.
///
/// Split in two on purpose. The `static` half configures and activates the
/// shared session and is `nonisolated`, because `MicCapture.start` needs it
/// synchronously and is itself called from a detached task on the route-change
/// path — routing that through the main actor would deadlock a restart behind
/// the very notification that asked for it. The instance half observes the
/// three notifications that matter and is main-actor isolated, because
/// everything it does ends in a UI state change.
@MainActor
@Observable
public final class AudioSessionController {

    /// Where an interruption left things.
    public enum Resumption: Sendable, Equatable {
        /// The system says it is fine to start again immediately.
        case automatic
        /// The system did not say so, which is not the same as saying no. The
        /// interface has to offer the user a Resume button.
        case needsUser
    }

    public private(set) var isInterrupted = false
    /// An interruption ended without `shouldResume`. The recording is still
    /// paused and only the user can restart it.
    public private(set) var needsManualResume = false
    public private(set) var currentRouteDescription: String = "Unknown"
    /// Counters the verification harness reads, so "the route change was
    /// handled" is a measurement rather than an assertion.
    public private(set) var interruptionCount = 0
    public private(set) var routeChangeCount = 0
    public private(set) var mediaServicesResetCount = 0

    /// An interruption began. The engine stops writing; the argument is the
    /// reason in the words the user will see.
    public var onInterruptionBegan: ((String) -> Void)?
    /// An interruption ended. `.automatic` means resume now; `.needsUser`
    /// means surface a Resume button and do nothing else.
    public var onInterruptionEnded: ((Resumption) -> Void)?
    /// The input route changed and the engine has to be rebuilt around the new
    /// one. The argument describes the new route.
    public var onRouteChanged: ((String) -> Void)?
    /// The media server died and took every audio object with it. Nothing
    /// short of rebuilding the whole capture graph recovers from this.
    public var onMediaServicesReset: (() -> Void)?

    private let log = Logger(subsystem: "com.scribe.app", category: "AudioSession")
    private var observers: [NSObjectProtocol] = []

    public init() {
        currentRouteDescription = Self.describeCurrentRoute()
    }

    // MARK: - Configuration

    /// Category, mode and options for a meeting recorder.
    ///
    /// Each option is here for a reason worth stating, because the defaults are
    /// wrong for this app in ways that only show up in a real meeting:
    ///
    ///   * `.playAndRecord` rather than `.record`, so playing a finished
    ///     recording back does not need a category switch — and a switch is not
    ///     free, it deactivates the session and drops the input route.
    ///   * `.spokenAudio` tunes the input processing for speech rather than
    ///     music, which is what is being recorded.
    ///   * `.mixWithOthers` so starting a recording does not silence whatever
    ///     the user was already listening to. A recorder that stops the
    ///     conference call it is recording is worse than useless.
    ///   * `.allowBluetoothHFP` and `.bluetoothHighQualityRecording` together:
    ///     HFP is what makes a Bluetooth headset's microphone selectable at
    ///     all, and it is narrowband, which is audible and bad. The second
    ///     option, new in iOS 26, lets a capable headset record at full
    ///     bandwidth instead of being dragged down to telephone quality.
    ///   * `.allowBluetoothA2DP` so playback of a saved recording still goes to
    ///     speakers or headphones the user expects, which `.playAndRecord`
    ///     otherwise excludes.
    ///   * `.defaultToSpeaker` because `.playAndRecord` otherwise routes output
    ///     to the earpiece, which for a recorder on a table reads as a broken
    ///     app rather than a routing decision.
    ///   * `.overrideMutedMicrophoneInterruption` so a hardware mute — a
    ///     headset button, a case — pauses rather than ends the recording. The
    ///     default is to interrupt the session outright.
    nonisolated public static func configureForRecording() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord,
                                    mode: .spokenAudio,
                                    options: [.mixWithOthers,
                                              .allowBluetoothHFP,
                                              .allowBluetoothA2DP,
                                              .defaultToSpeaker,
                                              .overrideMutedMicrophoneInterruption,
                                              .bluetoothHighQualityRecording])
        } catch {
            throw AudioSessionError.configurationFailed(error.localizedDescription)
        }
        // Asks the system not to let a calendar alert or a timer chime
        // interrupt a recording in progress. Advisory — a phone call still
        // wins, and it should — but it removes the most common avoidable
        // interruption, which is a notification sound the user did not choose.
        // Failure is logged rather than thrown: it is a preference, and a
        // recording that cannot be started because a preference was refused
        // would be the worse outcome.
        do {
            try session.setPrefersNoInterruptionsFromSystemAlerts(true)
        } catch {
            Logger(subsystem: "com.scribe.app", category: "AudioSession")
                .error("could not suppress system alert interruptions: \(error.localizedDescription)")
        }
    }

    /// Configures if needed and activates. Idempotent, and safe to call from
    /// any thread.
    nonisolated public static func activateForRecording() throws {
        try configureForRecording()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            throw AudioSessionError.activationFailed(error.localizedDescription)
        }
    }

    /// Hands the session back. `.notifyOthersOnDeactivation` is what lets
    /// whatever was mixed alongside — a music app, a call — return to full
    /// volume rather than staying ducked after the recording stops.
    nonisolated public static func deactivate() {
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: [.notifyOthersOnDeactivation])
    }

    nonisolated public static func describeCurrentRoute() -> String {
        let route = AVAudioSession.sharedInstance().currentRoute
        let inputs = route.inputs.map(\.portName)
        return inputs.isEmpty ? "No input" : inputs.joined(separator: " + ")
    }

    /// Sample rate the hardware is actually running at, which after a route
    /// change is not necessarily what it was before.
    nonisolated public static var inputSampleRate: Double {
        AVAudioSession.sharedInstance().sampleRate
    }

    // MARK: - Observation

    public func startObserving() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        // The payload is unpacked here, on the delivering thread, rather than
        // inside the main-actor hop. `Notification` is not `Sendable` and its
        // `userInfo` is an untyped dictionary, so carrying one across an
        // isolation boundary is a data race the compiler is right to reject;
        // the raw integers below are values and cross safely.
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session, queue: .main) { [weak self] note in
                let event = InterruptionEvent(
                    type: note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                    reason: note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt,
                    options: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                MainActor.assumeIsolated { self?.handleInterruption(event) }
            })

        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session, queue: .main) { [weak self] note in
                let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                MainActor.assumeIsolated { self?.handleRouteChange(raw) }
            })

        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleMediaServicesReset() }
            })

        currentRouteDescription = Self.describeCurrentRoute()
    }

    public func stopObserving() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    /// Clears the manual-resume flag once the user has acted on it.
    public func acknowledgeManualResume() {
        needsManualResume = false
    }

    // MARK: - Interruptions

    /// The parts of an interruption notification that matter, as plain values.
    private struct InterruptionEvent: Sendable {
        let type: UInt?
        let reason: UInt?
        let options: UInt?
    }

    private func handleInterruption(_ event: InterruptionEvent) {
        guard let raw = event.type,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

        switch type {
        case .began:
            isInterrupted = true
            interruptionCount += 1
            let reason = Self.describe(
                reason: event.reason
                    .flatMap(AVAudioSession.InterruptionReason.init(rawValue:)))
            log.info("audio session interrupted: \(reason, privacy: .public)")
            onInterruptionBegan?(reason)

        case .ended:
            isInterrupted = false
            let options = event.options
                .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            // `.shouldResume` present means the system is inviting us back.
            // Absent, it is not refusing — it is declining to promise, which
            // happens routinely when a call ends while the app is in the
            // background. Resuming anyway throws, and worse, silently produces
            // a running engine with a dead input. So the recording stays
            // paused and the user is given a button; doing nothing at all
            // would leave a recording that looks live and is not.
            if options.contains(.shouldResume) {
                log.info("interruption ended, system says resume")
                onInterruptionEnded?(.automatic)
            } else {
                needsManualResume = true
                log.info("interruption ended without shouldResume; awaiting the user")
                onInterruptionEnded?(.needsUser)
            }

        @unknown default:
            break
        }
    }

    private static func describe(reason: AVAudioSession.InterruptionReason?) -> String {
        guard let reason else { return "another app or a call took the microphone" }
        switch reason {
        case .default: return "another app or a call took the microphone"
        case .builtInMicMuted: return "the microphone was muted"
        case .routeDisconnected: return "the input device was disconnected"
        case .appWasSuspended:
            // Deprecated, and not delivered by any OS this app runs on: the
            // header records that it stopped appearing in iOS 16. Handled
            // rather than left to `@unknown default` only because the Swift
            // importer still counts it towards exhaustiveness, and the iOS 27
            // SDK started warning about it. The string is deliberately vague
            // because there is no way to see it and therefore no way to check
            // that a more specific one would be true.
            return "the system suspended Scribe"
        @unknown default: return "the system interrupted recording"
        }
    }

    // MARK: - Route changes

    /// A route change is the iOS equivalent of the Mac's default-input-device
    /// notification, and it needs the same treatment: the engine is bound to
    /// the old route's format and has to be torn down and rebuilt around the
    /// new one.
    ///
    /// Crucially the `SegmentedRecorder` is *not* rebuilt. It writes at the
    /// canonical mono 48 kHz format with its own converter in front, so a
    /// hardware format change is absorbed before it reaches the file and the
    /// same segment keeps being written across the change. Rolling a new
    /// segment here would put a container boundary — and the AAC encoder
    /// priming that comes with it — in the middle of a sentence.
    private func handleRouteChange(_ rawReason: UInt?) {
        let reason = rawReason
            .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) ?? .unknown
        let previous = currentRouteDescription
        currentRouteDescription = Self.describeCurrentRoute()

        switch reason {
        case .oldDeviceUnavailable, .newDeviceAvailable:
            routeChangeCount += 1
            log.info("""
                route changed (\(Self.describe(routeChange: reason), privacy: .public)): \
                \(previous, privacy: .public) -> \(self.currentRouteDescription, privacy: .public)
                """)
            onRouteChanged?(Self.describe(routeChange: reason))
        default:
            // Category changes, wake from sleep, and the no-op
            // "configuration changed" reason do not invalidate the engine's
            // input format, and rebuilding on them would cost a second of
            // audio for nothing.
            break
        }
    }

    private static func describe(routeChange reason: AVAudioSession.RouteChangeReason) -> String {
        switch reason {
        case .newDeviceAvailable: "a microphone was connected"
        case .oldDeviceUnavailable: "the microphone was disconnected"
        default: "the audio route changed"
        }
    }

    // MARK: - Media services reset

    /// The rarest and the most total of the three: `mediaserverd` died and
    /// every audio object in the process is now a stale handle. Apple's
    /// guidance is to discard and recreate everything, which is what the
    /// callback does — there is no partial recovery from this.
    private func handleMediaServicesReset() {
        mediaServicesResetCount += 1
        isInterrupted = false
        log.error("media services were reset; rebuilding the capture graph")
        onMediaServicesReset?()
    }
}

#endif
