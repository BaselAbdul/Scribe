import Foundation

/// Something that has happened to the microphone while a recording is running.
///
/// Every one of these is routed through `MicrophoneLifeline` and nowhere else.
/// The list is meant to be exhaustive over the ways a microphone can go wrong
/// or be turned off mid-recording, so that adding a new one is a compile error
/// in the switch below rather than a path that quietly does something else.
public enum MicrophoneEvent: Equatable, Sendable, Hashable, CaseIterable {

    /// Stop writing the microphone. Either the user pressed Scribe's own mute,
    /// or a conferencing app's mute was mirrored.
    case muted
    /// Start writing it again.
    case unmuted
    /// The default input device changed under a recording that follows it —
    /// a headset plugged in, a dock connected, Continuity taking over.
    case deviceChanged
    /// There is no input device at all. A USB interface unplugged, or the only
    /// microphone removed.
    case deviceLost
    /// An input device is present again after `deviceLost`.
    case deviceReturned
    /// Rebuilding the capture around a new device threw.
    case captureFailed
    /// A rebuild succeeded and frames are arriving again.
    case captureRestored
    /// The microphone grant was taken away in System Settings while recording.
    case permissionRevoked
}

/// What a recording is allowed to do about a microphone event.
///
/// **There is no case here that stops a recording, and that absence is the
/// entire point of this type.** A muted microphone, an unplugged interface, a
/// capture rebuild that failed, a permission revoked in System Settings — none
/// of them may end a recording that is in progress, because on a Mac recording
/// a meeting the microphone is one of two sources and system audio is still
/// arriving. Losing half a recording is bad; losing all of it because half went
/// missing is unforgivable, and it is the failure a user cannot undo.
///
/// Written as a value returned from a pure function rather than as a set of
/// `if` statements inside the engine so that the guarantee is testable without
/// audio hardware: `MicrophoneLifelineTests` drives every case of
/// `MicrophoneEvent` through it and there is nothing any of them could return
/// that would reach `stop()`.
public struct MicrophoneVerdict: Equatable, Sendable {

    /// Whether microphone frames should be written to the recording from here.
    ///
    /// False does not mean the capture stops. The `AVAudioEngine` and its tap
    /// keep running and the frames keep arriving; they are simply not written.
    /// That distinction is load-bearing — see `RecordingEngine.setMicrophoneMuted`.
    public var writesMicrophone: Bool

    /// Whether the engine should try to rebuild microphone capture now.
    public var rebuildsCapture: Bool

    /// Whether the engine should keep trying on a timer if the rebuild fails.
    ///
    /// Separate from `rebuildsCapture` because the two differ exactly where it
    /// matters: a device that has gone away cannot be rebuilt onto right now,
    /// but it is the case most likely to come back on its own.
    public var retriesUntilItWorks: Bool

    /// What to tell the user, in their words, or `nil` to say nothing.
    ///
    /// `nil` for the ordinary mute and unmute: those are shown continuously in
    /// the interface as a state, and a banner for each one would be noise. The
    /// failures get a sentence because nothing else on screen would explain a
    /// microphone that has gone quiet.
    public var note: String?

    /// Whether the note is a problem rather than an ordinary state change.
    public var isProblem: Bool
}

/// The one place that decides what a microphone event does to a recording.
///
/// Named for what it protects. Everything here exists to keep a recording
/// running through microphone trouble, and the type is deliberately shaped so
/// that it has no vocabulary for doing anything else.
public enum MicrophoneLifeline {

    /// The single most important sentence in this feature, kept as a value so
    /// it can be asserted on: no microphone event ends a recording.
    public static let guarantee =
        "A muted, failed or disconnected microphone never stops a recording."

    public static func verdict(for event: MicrophoneEvent) -> MicrophoneVerdict {
        switch event {
        case .muted:
            // The capture is left running on purpose. Stopping an
            // `AVAudioEngine` and starting it again is the operation that can
            // be refused — by a device that has gone away in between, by a
            // route that changed, by TCC — and a mute that could fail to
            // un-mute would be worse than no mute at all. So mute is a gate on
            // the writers, which cannot fail.
            MicrophoneVerdict(writesMicrophone: false,
                              rebuildsCapture: false,
                              retriesUntilItWorks: false,
                              note: nil,
                              isProblem: false)

        case .unmuted:
            MicrophoneVerdict(writesMicrophone: true,
                              rebuildsCapture: false,
                              retriesUntilItWorks: false,
                              note: nil,
                              isProblem: false)

        case .deviceChanged:
            // Writes stay enabled through the rebuild. The couple of hundred
            // milliseconds where no frames arrive is a hole in the microphone
            // track, not a reason to gate it — and gating it would mean an
            // un-gate that has to be remembered on a path that has just proved
            // it can fail.
            MicrophoneVerdict(writesMicrophone: true,
                              rebuildsCapture: true,
                              retriesUntilItWorks: true,
                              note: nil,
                              isProblem: false)

        case .deviceLost:
            MicrophoneVerdict(writesMicrophone: true,
                              rebuildsCapture: false,
                              retriesUntilItWorks: true,
                              note: "The microphone was disconnected. Recording continues, "
                                  + "and the microphone will be picked up again when it "
                                  + "comes back.",
                              isProblem: false)

        case .deviceReturned:
            MicrophoneVerdict(writesMicrophone: true,
                              rebuildsCapture: true,
                              retriesUntilItWorks: true,
                              note: nil,
                              isProblem: false)

        case .captureFailed:
            // Retries rather than gives up, because the common cause is a
            // device that is still settling. Before this existed a single
            // failed rebuild left the microphone off for the rest of the
            // recording with no way back short of stopping.
            MicrophoneVerdict(writesMicrophone: true,
                              rebuildsCapture: false,
                              retriesUntilItWorks: true,
                              note: "The microphone could not be reopened. Recording "
                                  + "continues and Scribe keeps trying; system audio is "
                                  + "unaffected.",
                              isProblem: true)

        case .captureRestored:
            MicrophoneVerdict(writesMicrophone: true,
                              rebuildsCapture: false,
                              retriesUntilItWorks: false,
                              note: "The microphone is back.",
                              isProblem: false)

        case .permissionRevoked:
            // Nothing to rebuild onto: a revoked grant fails every start until
            // the user changes it back, and retrying on a timer would be a
            // loop that never terminates. The recording carries on with system
            // audio, which is the whole reason this is not fatal.
            MicrophoneVerdict(writesMicrophone: false,
                              rebuildsCapture: false,
                              retriesUntilItWorks: false,
                              note: "Microphone access was turned off. Recording continues "
                                  + "with system audio only.",
                              isProblem: true)
        }
    }

    /// How a gap that opens on each event is described on the session.
    ///
    /// Whether a gap opens at all is not decided here, and deliberately so. The
    /// engine derives that from whether microphone audio is actually reaching
    /// the file, because the alternative — a flag per event — cannot compose:
    /// a device returning while the user is muted would close a gap that is
    /// still very much open. This only supplies the wording.
    public static func gapReason(for event: MicrophoneEvent) -> String {
        switch event {
        case .muted: "the microphone was muted"
        case .deviceLost: "the microphone was disconnected"
        case .captureFailed: "the microphone could not be reopened"
        case .permissionRevoked: "microphone access was turned off"
        case .unmuted, .deviceChanged, .deviceReturned, .captureRestored:
            "the microphone was unavailable"
        }
    }
}

/// Why the microphone is muted, which decides what the interface says and
/// whether an automatic change is allowed to override the user.
public enum MuteSource: String, Codable, Sendable, Equatable, CaseIterable {
    /// The user pressed Scribe's own mute button.
    case manual
    /// Mirrored from a conferencing app that was observed to stop using the
    /// microphone.
    case mirrored

    public var displayName: String {
        switch self {
        case .manual: "muted in Scribe"
        case .mirrored: "muted in the meeting"
        }
    }
}
