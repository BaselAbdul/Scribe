import AppKit
import Carbon.HIToolbox
import OSLog

/// Keys that work in every app, so that a meeting does not have to be left to use Scribe.
///
/// `RegisterEventHotKey` rather than `NSEvent.addGlobalMonitorForEvents`, deliberately: the
/// monitor needs Accessibility permission, which is a heavy thing to ask for and something this
/// app has gone out of its way to avoid needing. Registering a key needs no permission at all.
@MainActor
final class GlobalKeys {
    enum Key: UInt32 {
        /// ⌥⌘M, because macOS does not use it, and because it is near enough to ⌘M to be remembered.
        case mark = 1
        /// ⌃⌥⌘R. Three keys to hold, because it also ends a recording. Off until it is asked for.
        case record = 2

        fileprivate var code: UInt32 { UInt32(self == .mark ? kVK_ANSI_M : kVK_ANSI_R) }
        fileprivate var modifiers: UInt32 { UInt32(self == .mark ? optionKey | cmdKey : controlKey | optionKey | cmdKey) }
    }

    private let log = Logger(subsystem: "com.scribe.app", category: "global-keys")
    private var held: [Key: EventHotKeyRef] = [:]
    private var actions: [Key: () -> Void] = [:]
    private var handler: EventHandlerRef?

    /// Arbitrary, but must be distinct from any other app's; the Carbon API identifies the
    /// registration by it.
    private static let signature: OSType = 0x5343_524D  // 'SCRM'
    /// The Carbon callback is a C function pointer with no context of its own, so there is nowhere
    /// else for this to live.
    private static weak var active: GlobalKeys?

    func hold(_ key: Key, _ action: @escaping () -> Void) {
        actions[key] = action
        guard held[key] == nil, listen() else { return }
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(key.code, key.modifiers, EventHotKeyID(signature: Self.signature, id: key.rawValue), GetApplicationEventTarget(), 0, &reference)
        // Another app owning the combination is a normal outcome, not a failure worth a banner: the
        // menu bar does the same.
        if status == noErr { held[key] = reference; log.notice("key \(key.rawValue) is held") } else { log.error("key \(key.rawValue) could not be had, another app may own it: \(status, privacy: .public)") }
    }

    func letGo(_ key: Key) {
        if let reference = held.removeValue(forKey: key) { UnregisterEventHotKey(reference) }
        actions[key] = nil
    }

    private func listen() -> Bool {
        guard handler == nil else { return true }
        Self.active = self
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard pressed.signature == GlobalKeys.signature, let key = Key(rawValue: pressed.id) else { return noErr }
            // It runs on the main thread, which the compiler cannot know from a C callback.
            Task { @MainActor in GlobalKeys.active?.actions[key]?() }
            return noErr
        }, 1, &kind, nil, &handler)
        if status != noErr { log.error("could not listen for keys: \(status, privacy: .public)") }
        return status == noErr
    }
}
