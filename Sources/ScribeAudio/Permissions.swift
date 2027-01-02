import AVFoundation
import Foundation
import Observation

#if os(macOS)
import AppKit
import CoreAudio
#else
import UIKit
#endif

public enum PermissionStatus: Sendable, Equatable {
    case granted
    case denied
    case notDetermined
    case unknown

    public var isGranted: Bool { self == .granted }
}

/// Which System Settings pane a missing grant lives in.
public enum PrivacyPane: String, Sendable, CaseIterable {
    case microphone
    #if os(macOS)
    /// System audio capture shows up under Screen & System Audio Recording,
    /// which is a different TCC category from the microphone.
    ///
    /// macOS only, and not merely because the pane is named differently on
    /// iOS: there is no iOS grant to ask for, because there is no iOS API that
    /// could use one.
    case screenAndSystemAudio
    #endif
    case speechRecognition
    /// Calendar, for naming a recording after the meeting it belongs to. On
    /// both platforms, unlike system audio: EventKit exists everywhere.
    case calendars

    public var title: String {
        switch self {
        case .microphone: "Microphone"
        #if os(macOS)
        case .screenAndSystemAudio: "Screen & System Audio Recording"
        #endif
        case .speechRecognition: "Speech Recognition"
        case .calendars: "Calendars"
        }
    }

    var settingsURL: URL? {
        #if os(macOS)
        let anchor: String
        switch self {
        case .microphone: anchor = "Privacy_Microphone"
        case .screenAndSystemAudio: anchor = "Privacy_ScreenCapture"
        case .speechRecognition: anchor = "Privacy_SpeechRecognition"
        case .calendars: anchor = "Privacy_Calendars"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
        #else
        // iOS has no per-pane deep link. `openSettingsURLString` lands on this
        // app's own Settings page, which is where both grants are listed, so
        // the destination is right even though the anchor is not available.
        return URL(string: UIApplication.openSettingsURLString)
        #endif
    }
}

/// Live view of the grants Scribe needs, with deep links for the missing ones.
@MainActor
@Observable
public final class Permissions {

    public private(set) var microphone: PermissionStatus = .unknown
    #if os(macOS)
    public private(set) var systemAudio: PermissionStatus = .unknown
    #endif

    /// Deliberately does not probe anything. `probeSystemAudio()` creates a
    /// real process tap, which took over 20 seconds on first call after login
    /// and made app launch feel broken. Probing is now explicit and off the
    /// startup path.
    public init() {
        microphone = Self.microphoneStatus()
    }

    /// Cheap: reads the cached authorization status, no I/O.
    public func refreshMicrophone() {
        microphone = Self.microphoneStatus()
    }

    /// Full refresh, including the system-audio tap probe on macOS. Can block
    /// for seconds, so call it from the permissions pane, not from startup.
    public func refresh() {
        microphone = Self.microphoneStatus()
        #if os(macOS)
        systemAudio = Self.probeSystemAudio()
        #endif
    }

    /// Non-blocking full refresh for UI use.
    public func refreshInBackground() {
        microphone = Self.microphoneStatus()
        #if os(macOS)
        Task.detached(priority: .utility) {
            let probed = Self.probeSystemAudio()
            await MainActor.run { self.systemAudio = probed }
        }
        #endif
    }

    #if os(macOS)
    public static func microphoneStatus() -> PermissionStatus {
        // A test that plays a file opens no microphone, and nobody is there to answer a question.
        if PlayedSound.microphone != nil { return .granted }
        return switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .denied, .restricted: .denied
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }
    #else
    /// `AVAudioApplication` rather than `AVCaptureDevice`.
    ///
    /// Both read the same TCC microphone grant, but this is the one that
    /// belongs to an `AVAudioSession` recorder: `AVCaptureDevice`'s status is
    /// about capture sessions, and asking through it on iOS would prompt in
    /// the name of a subsystem this app never starts.
    public static func microphoneStatus() -> PermissionStatus {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        case .undetermined: .notDetermined
        @unknown default: .unknown
        }
    }
    #endif

    #if os(macOS)
    /// There is no API to query the system-audio grant, so probe it: create a
    /// process tap and immediately destroy it. Creation is cheap and this is
    /// the same call the recorder makes, so the answer is authoritative rather
    /// than inferred.
    nonisolated public static func probeSystemAudio() -> PermissionStatus {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "Scribe Permission Probe"
        description.muteBehavior = .unmuted
        description.isPrivate = true

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        defer {
            if tapID != AudioObjectID(kAudioObjectUnknown) {
                AudioHardwareDestroyProcessTap(tapID)
            }
        }
        if status == noErr && tapID != AudioObjectID(kAudioObjectUnknown) { return .granted }
        // kAudioHardwareIllegalOperationError / -4 is what a denial looks like.
        return status == kAudioHardwareIllegalOperationError ? .denied : .unknown
    }
    #endif

    @discardableResult
    public func requestMicrophone() async -> Bool {
        let granted = await MicCapture.requestAccess()
        microphone = Self.microphoneStatus()
        return granted
    }

    #if os(macOS)
    /// Requesting the system-audio grant is implicit: the first
    /// `AudioHardwareCreateProcessTap` is what prompts, if the OS prompts at
    /// all. Probing therefore doubles as the request.
    public func requestSystemAudio() {
        systemAudio = Self.probeSystemAudio()
    }
    #endif

    public static func openSettings(_ pane: PrivacyPane) {
        guard let url = pane.settingsURL else { return }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    /// Everything needed to record is in place.
    public var allGranted: Bool {
        #if os(macOS)
        microphone.isGranted && systemAudio != .denied
        #else
        // The microphone is the only grant the iOS build can want.
        microphone.isGranted
        #endif
    }
}
