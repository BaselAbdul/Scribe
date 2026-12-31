import AppKit
import Carbon.HIToolbox
import OSLog
import ScribeAudio

/// A system-wide key for marking the moment, so the meeting does not have to
/// be interrupted to do it.
///
/// This has to work while Scribe is in the background — that is the entire
/// point, because the moment worth marking happens while the user is looking at
/// Zoom. A SwiftUI `keyboardShortcut` only fires when the app is frontmost, so
/// this registers with the window server instead.
///
/// `RegisterEventHotKey` rather than `NSEvent.addGlobalMonitorForEvents`,
/// deliberately: the monitor approach needs Accessibility permission, which is
/// a heavy thing to ask for and something this app has gone out of its way to
/// avoid needing. Registering a hot key needs no permission at all.
///
/// ⌥⌘M — chosen because it is unclaimed by macOS, and because ⌘M is minimise
/// and near enough to be memorable.
@MainActor
final class MarkerHotKey {

    private let log = Logger(subsystem: "com.scribe.app", category: "marker-hotkey")
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private weak var engine: RecordingEngine?

    /// Arbitrary, but must be distinct from any other hot key this app signs up
    /// for; the Carbon API identifies the registration by it.
    private static let signature: OSType = 0x5343_524D  // 'SCRM'
    private static let identifier: UInt32 = 1

    /// Set before the handler is installed and read from inside it. The Carbon
    /// callback is a C function pointer with no context of its own, so there is
    /// nowhere else for this to live.
    private static weak var active: MarkerHotKey?

    func install(engine: RecordingEngine) {
        guard hotKeyRef == nil else { return }
        self.engine = engine
        Self.active = self

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: OSType(kEventHotKeyPressed))
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var identifier = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                  EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &identifier)
                guard identifier.signature == MarkerHotKey.signature else { return noErr }
                // Hops to the main actor: the Carbon handler runs on the main
                // thread but the compiler cannot know that from a C callback.
                Task { @MainActor in MarkerHotKey.active?.fire() }
                return noErr
            },
            1, &eventType, nil, &handlerRef)
        guard handlerStatus == noErr else {
            log.error("could not install the hot key handler: \(handlerStatus, privacy: .public)")
            return
        }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.identifier)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_M),
                                         UInt32(optionKey | cmdKey),
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &hotKeyRef)
        if status == noErr {
            log.notice("marker hot key registered (⌥⌘M)")
        } else {
            // Another app owning the combination is a normal outcome, not a
            // failure worth a banner: the menu bar action still works.
            log.error("could not register ⌥⌘M, another app may own it: \(status, privacy: .public)")
        }
    }

    func uninstall() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil
        handlerRef = nil
        Self.active = nil
    }

    private func fire() {
        guard let engine else { return }
        // Marking when nothing is recording is a plausible mistake — the user
        // thought they had started. The engine says so rather than doing
        // nothing, because silence here reads as a broken key.
        engine.markCurrentMoment(source: .mac)
    }
}
