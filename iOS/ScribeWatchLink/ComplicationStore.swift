import Foundation

/// The one piece of state the watch app and its complication both need.
///
/// A complication is a separate process from the app that feeds it, so the
/// snapshot has to be written somewhere both can see. On watchOS that means an
/// App Group container: the widget extension has its own sandbox and cannot read
/// the watch app's `UserDefaults` without one.
///
/// The group is a capability on the App ID, and this project signs with a free
/// Apple ID, so it is entirely possible that the entitlement is refused. That is
/// why every read is optional and every failure is visible rather than silent:
/// `UserDefaults(suiteName:)` does not fail when the group is not entitled, it
/// quietly returns a store that only this process can see. A complication reading
/// through such a store would show a permanently idle recorder — which is exactly
/// the class of bug this app is trying not to ship — so `isShared` exists to make
/// the difference detectable at runtime, and the complication says "open Scribe"
/// rather than "not recording" when it cannot see the real thing.
public enum ComplicationStore {

    /// Chosen once and never changed: an App Group is part of the signing
    /// identity, and churning it means a new capability, a new profile, and on a
    /// free account another entry against a weekly limit.
    ///
    /// Read from Info.plist, because it carries the name that the app is signed with, and
    /// everybody who builds Scribe signs it with their own.
    public static let appGroup = Bundle.main.object(forInfoDictionaryKey: "ScribeAppGroup") as? String ?? "group.com.scribe.mobile.watch"

    private static let snapshotKey = "scribe.watch.snapshot"
    private static let writtenAtKey = "scribe.watch.snapshot.writtenAt"
    private static let probeKey = "scribe.watch.snapshot.probe"

    private static var store: UserDefaults? {
        UserDefaults(suiteName: appGroup)
    }

    /// What the complication has to work with.
    public struct Entry: Sendable, Equatable {
        public var snapshot: WatchLink.Snapshot
        /// When the watch app wrote this, on the *watch's* clock — which is the
        /// same clock the complication reads `Date()` from, and therefore the
        /// only sound anchor for extrapolating elapsed time.
        public var writtenAt: Date

        public init(snapshot: WatchLink.Snapshot, writtenAt: Date) {
            self.snapshot = snapshot
            self.writtenAt = writtenAt
        }
    }

    public static func write(_ snapshot: WatchLink.Snapshot) {
        guard let store, let data = try? WatchLink.encoder.encode(snapshot) else { return }
        store.set(data, forKey: snapshotKey)
        store.set(Date().timeIntervalSince1970, forKey: writtenAtKey)
    }

    public static func read() -> Entry? {
        guard let store,
              let data = store.data(forKey: snapshotKey),
              let snapshot = try? WatchLink.decoder.decode(WatchLink.Snapshot.self, from: data)
        else { return nil }
        let written = store.double(forKey: writtenAtKey)
        return Entry(snapshot: snapshot,
                     writtenAt: Date(timeIntervalSince1970: written))
    }

    /// Whether this process can actually see the shared container.
    ///
    /// A round trip through the suite, because there is no API that answers the
    /// question directly and the failure mode is silence rather than an error.
    /// Called from the watch app, which is the process that can do something
    /// about the answer — namely say so on screen instead of leaving the
    /// complication to imply the recorder is idle.
    public static var isShared: Bool {
        guard let store else { return false }
        let token = UUID().uuidString
        store.set(token, forKey: probeKey)
        // A non-entitled suite still round-trips within one process, so this
        // cannot prove sharing works. What it does prove is that the suite
        // exists and is writable, which is the half of the question that has a
        // local answer; the other half is only answerable by the complication
        // actually reading something, which is why the complication reports its
        // own emptiness rather than trusting this.
        return store.string(forKey: probeKey) == token
    }
}
