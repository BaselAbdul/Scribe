import ScribeAudio
import Foundation
import ScribeCore
import ScribeUI

/// The objects there is exactly one of per process.
///
/// These used to be `@State` on `ScribeMobileApp`, which was right while the
/// only thing that could create them was a window appearing. The watch changed
/// that: a `sendMessage` from the wrist launches this app into the *background*,
/// where there is no window, no scene, and no guarantee that anything in the
/// SwiftUI tree has been asked for yet — but there is a message that has to be
/// answered by the same recorder the foreground would have used.
///
/// A lazily-initialised `static let` is the shape that satisfies both callers
/// without either having to know about the other. Swift creates it exactly once,
/// on whichever access comes first, so a background wake gets a real engine and
/// a later foreground launch gets the same one rather than a second instance
/// fighting it for the microphone.
@MainActor
enum AppObjects {

    /// One `RecordingEngine` for the whole process, because the engine owns the
    /// `AVAudioSession` and a second one would fight the first over the
    /// microphone.
    static let engine: RecordingEngine = {
        #if DEBUG
        // Screens can be looked at without anybody's meetings on them.
        if UserDefaults.standard.bool(forKey: "InventedMeetings") {
            let store = SessionStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("Invented"))
            try? FileManager.default.removeItem(at: store.root)
            _ = try? Invented.fill(store)
            return RecordingEngine(store: store, support: store.root)
        }
        #endif
        return RecordingEngine()
    }()

    /// One hand-off presenter, because three screens start hand-offs and they
    /// all end in a share sheet, and iOS presents one sheet at a time.
    /// `Settings.shared` is the instance the engine takes by default, so this is
    /// the same object the rest of the app is reading.
    static let handoff = HandoffPresenter(settings: .shared)
}
