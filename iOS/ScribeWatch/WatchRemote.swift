import Foundation
import WatchConnectivity
import WidgetKit
import os

/// The watch's end of the remote.
///
/// Two responsibilities, and the second one is the reason this file is longer
/// than the UI it serves. The first is to send commands and hold the state the
/// phone reports. The second is to be honest about commands that did not land —
/// which on a watch is most of the interesting cases, because the phone can be
/// out of range, switched off, or simply slow to wake, and a remote control that
/// reports all three as success is worse than no remote control at all.
///
/// The failure vocabulary has three outcomes and not two. A command can fail
/// (nothing happened, say so), succeed (something happened, prove it), or become
/// *unknown* — the message went out and no reply came back within the system's
/// window, so the phone may have acted or may not have. That third case is real
/// and is not rare, and collapsing it into either of the others is the specific
/// mistake this app has made before.
@MainActor
@Observable
final class WatchRemote: NSObject, WCSessionDelegate {

    static let shared = WatchRemote()

    /// What the last command did.
    enum Activity: Equatable {
        case idle
        case sending(WatchLink.Command)
        case confirmed(WatchLink.Command)
        /// The command definitively did not take effect. Safe to retry.
        case failed(WatchLink.Command, String)
        /// The command was sent and its fate is genuinely unknown. Retrying
        /// might double-apply it, so the interface asks rather than assumes.
        case unresolved(WatchLink.Command, String)
    }

    /// The last state the phone reported.
    private(set) var snapshot = WatchLink.Snapshot.unknownIdle
    /// When that snapshot arrived, *on this watch's clock*. The phone's
    /// `capturedAt` is on a clock this device does not share, so it is no use as
    /// an anchor for a running timer; this is.
    private(set) var receivedAt = Date.distantPast
    /// False until the phone has said anything at all. Distinguishes "the phone
    /// is idle" from "we have no idea what the phone is doing", which look
    /// identical in the snapshot and must not look identical on screen.
    private(set) var hasHeardFromPhone = false
    private(set) var isReachable = false
    private(set) var activity = Activity.idle

    private let log = Logger(subsystem: "com.scribe.mobile.watchkitapp", category: "Remote")
    private var hasActivated = false

    private override init() {
        super.init()
        activate()
    }

    private func activate() {
        guard !hasActivated, WCSession.isSupported() else { return }
        hasActivated = true
        let session = WCSession.default
        session.delegate = self
        session.activate()
        isReachable = session.isReachable
    }

    // MARK: - Derived state

    /// Media time to draw at `now`, extrapolated from the last snapshot.
    ///
    /// The watch does not poll the phone every second — that would keep both
    /// radios up for a number the watch can work out itself. It advances the
    /// last reported media time locally, and only while the phone said
    /// `recording`: a paused recording's file stops growing, so the number has
    /// to stop with it. That is the difference between the media clock and the
    /// wall clock, and it is the same distinction the phone's own display makes.
    func mediaElapsed(at now: Date = Date()) -> TimeInterval {
        snapshot.projectedMediaElapsed(receivedAt: receivedAt, now: now)
    }

    /// Whether the state on screen is old enough that it should be labelled as
    /// such.
    ///
    /// A snapshot of a *recording* goes stale quickly, because the interesting
    /// thing about it — that audio is still arriving — was only true at the
    /// moment it was taken. An idle snapshot ages much better: nothing is
    /// happening, and nothing happening does not decay.
    var isStale: Bool {
        guard hasHeardFromPhone else { return true }
        let age = Date().timeIntervalSince(receivedAt)
        return snapshot.state == .idle ? age > 15 * 60 : age > 30
    }

    /// Whether the phone is still vouching for what is on screen.
    ///
    /// Reachability belongs in this and not just staleness. When the channel is
    /// down we already know the next refresh cannot arrive, so waiting thirty
    /// seconds before admitting it — while a counter animates as though nothing
    /// were wrong — would be choosing to look confident over being right.
    var isConfirmed: Bool { isReachable && !isStale }

    /// The elapsed time to draw, frozen once the phone stops confirming it.
    ///
    /// The recording usually *is* still running when the link drops, so the
    /// extrapolated number is rarely wrong. That is not the point. A timer
    /// ticking up second by second is a claim that this watch is in touch with
    /// the phone, and once it is not, the number has quietly changed from
    /// something observed into the watch's own arithmetic wearing the same
    /// clothes. Freezing it is what makes the difference visible, and it is the
    /// same reason a lost reply is reported as unresolved rather than guessed at.
    func displayElapsed(at now: Date) -> TimeInterval {
        isConfirmed ? mediaElapsed(at: now) : mediaElapsed(at: receivedAt)
    }

    // MARK: - Sending

    func send(_ command: WatchLink.Command) {
        let session = WCSession.default
        guard session.activationState == .activated else {
            activate()
            receiveFailure(to: command,
                           .notYetReachable("The watch is still connecting to your iPhone."))
            return
        }
        guard session.isCompanionAppInstalled else {
            fail(command, "Scribe is not installed on your iPhone.")
            return
        }

        if command != .refresh { activity = .sending(command) }
        log.info("sending \(command.rawValue, privacy: .public)")

        // Both handlers are `@Sendable` deliberately, and leaving it off crashed
        // the app on the wrist every single launch.
        //
        // `sendMessage(_:replyHandler:errorHandler:)` takes plain Objective-C
        // blocks with no `NS_SWIFT_SENDABLE` on them. This method is on a
        // `@MainActor` type, so Swift infers those closures as main-actor
        // isolated, and then emits a runtime isolation check in their prologue.
        // WatchConnectivity calls them on a private `NSOperationQueue`, the check
        // fails, and `dispatch_assert_queue` raises SIGTRAP before a line of the
        // body runs. It crashes with no message at all — `EXC_BREAKPOINT` with
        // libdispatch at frame 0 and nothing in the report to say why.
        //
        // Marking them `@Sendable` makes them nonisolated, which is what they
        // actually are, so no check is emitted. The bodies were already written
        // for it: nothing touches this object off the main actor, and only
        // `Sendable` values cross into the `Task`.
        session.sendMessage(WatchLink.encode(WatchLink.Request(command: command))) {
            @Sendable [weak self] response in
            // Delivered on a background queue. Only the decoded value crosses
            // to the main actor; the dictionary itself is not `Sendable`.
            let payload = response[WatchLink.payloadKey] as? Data
            Task { @MainActor [weak self] in
                self?.receiveReply(to: command, payload: payload)
            }
        } errorHandler: { @Sendable [weak self] error in
            let described = Self.describe(error, command: command)
            Task { @MainActor [weak self] in
                self?.receiveFailure(to: command, described)
            }
        }
    }

    private func receiveReply(to command: WatchLink.Command, payload: Data?) {
        // The phone answered, so whatever the answer says, this command is no
        // longer mid-retry. Cleared here so that a failure later in the session
        // still gets its own retry rather than inheriting this one's.
        awaitingLink.remove(command)
        guard let payload,
              let reply = try? WatchLink.decoder.decode(WatchLink.Reply.self, from: payload)
        else {
            receiveFailure(to: command,
                           .failed("Your iPhone sent an answer the watch could not read."))
            return
        }

        adopt(reply.snapshot)

        switch reply.outcome {
        case .applied:
            // Refreshes are not commands the user pressed, so a successful one
            // must not clear the message left by a command that failed. That
            // message is the only record the user has of it.
            if command != .refresh { activity = .confirmed(command) }
        case .refused(let reason), .notApplicable(let reason):
            activity = .failed(command, reason)
        case .couldNotConfirmAudio(let reason):
            // Deliberately `failed` and not `confirmed`. The phone's state
            // variable says recording; its microphone says otherwise, and the
            // microphone is the one that decides whether there will be a file
            // worth having.
            activity = .failed(command, reason)
        }
        log.info("""
            \(command.rawValue, privacy: .public) -> \
            \(String(describing: reply.outcome), privacy: .public)
            """)
    }

    /// How a send failed, split by whether the command's fate is knowable.
    private enum Failure {
        case failed(String)
        case unresolved(String)
        /// The channel was down, which is not the same as the phone being away.
        /// Worth one bounded retry before saying anything to the user.
        case notYetReachable(String)
    }

    /// Commands already given their one retry after finding the channel down.
    ///
    /// Bounded on purpose: a phone that is genuinely absent must produce one
    /// honest failure rather than a spinner that never resolves.
    private var awaitingLink: Set<WatchLink.Command> = []

    private func receiveFailure(to command: WatchLink.Command, _ failure: Failure) {
        switch failure {
        case .failed(let reason):
            log.error("\(command.rawValue, privacy: .public) failed: \(reason, privacy: .public)")
            awaitingLink.remove(command)
            if command != .refresh { activity = .failed(command, reason) }
        case .unresolved(let reason):
            log.error("""
                \(command.rawValue, privacy: .public) unresolved: \(reason, privacy: .public)
                """)
            if command != .refresh { activity = .unresolved(command, reason) }
            // The one case where asking again is the right move rather than a
            // retry of the original: a refresh is idempotent, so if the phone is
            // merely slow this resolves the ambiguity by itself and the user
            // never has to act on it.
            if command != .refresh {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    self?.send(.refresh)
                }
            }

        case .notYetReachable(let reason):
            // The first command of a session almost always found the channel
            // down, and the user learned to tap everything twice. The channel is
            // brought up lazily, and the attempt that fails is itself what wakes
            // it — so "your iPhone is out of range" was being said about a phone
            // lying inches away, which is exactly the kind of confident wrong
            // answer the rest of this type exists to avoid.
            //
            // Retrying is safe rather than merely convenient, for a specific
            // reason: every error mapped here means the message was never
            // delivered, so there is nothing on the phone to apply twice. That
            // is the same reasoning `describe` already leans on to call these
            // failures rather than unresolved, and it is why this cannot turn a
            // false negative into a false positive — a retry that also fails
            // still reports the original words, and success is still only ever
            // claimed from a reply the phone actually sent.
            guard command != .refresh, !awaitingLink.contains(command) else {
                // Already had its retry, and the channel still is not there.
                awaitingLink.remove(command)
                if command != .refresh { activity = .failed(command, reason) }
                return
            }
            awaitingLink.insert(command)
            activity = .sending(command)
            log.info("channel down for \(command.rawValue, privacy: .public); waiting for it")
            Task { @MainActor [weak self] in
                guard let self else { return }
                // The mark is deliberately left in place across the retry: it is
                // what makes this one retry rather than a loop against a phone
                // that is switched off.
                if await self.waitForReachability(within: .seconds(3)) {
                    self.send(command)
                } else {
                    self.awaitingLink.remove(command)
                    // Genuinely not there. The original wording was right all
                    // along; it was only ever wrong about *when* to say it.
                    self.activity = .failed(command, reason)
                }
            }
        }
    }

    /// Waits briefly for the channel to come up.
    ///
    /// Polled rather than driven by `sessionReachabilityDidChange`, because that
    /// callback is not guaranteed to fire for a channel that was already on its
    /// way up when the command was sent, and a missed edge would leave the
    /// command hanging instead of failing it honestly.
    private func waitForReachability(within timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if WCSession.default.isReachable { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return WCSession.default.isReachable
    }

    private func fail(_ command: WatchLink.Command, _ reason: String) {
        receiveFailure(to: command, .failed(reason))
    }

    /// Turns a `WCError` into a sentence, and decides whether it is knowable.
    ///
    /// The split matters more than the wording. `notReachable` and
    /// `deliveryFailed` mean the message did not arrive, so nothing changed on
    /// the phone and a retry is safe. `messageReplyFailed` and
    /// `messageReplyTimedOut` mean it may well have arrived and been acted on,
    /// with only the answer lost — telling the user "that didn't work" would be
    /// a guess, and the wrong guess leaves them believing a running recording
    /// was stopped.
    private nonisolated static func describe(_ error: any Error,
                                             command: WatchLink.Command) -> Failure {
        let nsError = error as NSError
        // The domain is checked and not just the code. `WCErrorDomain`'s numbers
        // start at 7001 and mean nothing outside it, so mapping a code from some
        // other domain onto "your iPhone is out of range" would be inventing a
        // diagnosis — which is the failure mode this whole type exists to avoid.
        guard nsError.domain == WCErrorDomain,
              let code = WCError.Code(rawValue: nsError.code) else {
            return .failed(error.localizedDescription)
        }
        switch code {
        // The four that mean "not delivered", and therefore the four worth one
        // retry: nothing on the phone changed, so nothing can be applied twice.
        // A phone that is really out of range fails the retry too and ends up
        // saying exactly this.
        case .notReachable:
            return .notYetReachable("Your iPhone is out of range, so nothing on it changed.")
        case .sessionNotActivated, .sessionInactive:
            return .notYetReachable("The watch is not connected to your iPhone yet.")
        case .deliveryFailed:
            return .notYetReachable("The command did not reach your iPhone.")
        case .deviceNotPaired:
            return .failed("This watch is not paired with an iPhone.")
        case .companionAppNotInstalled, .watchAppNotInstalled:
            return .failed("Scribe is not installed on your iPhone.")
        // Not retried: these are settled facts about the device rather than a
        // channel that has yet to wake up.
        case .sessionMissingDelegate, .sessionNotSupported:
            return .failed("The watch is not connected to your iPhone yet.")
        // The two genuinely unknowable ones. The message was accepted for
        // delivery and the *answer* was lost, which is not the same as the
        // command being lost: the phone may well have started or stopped a
        // recording. Reporting either outcome would be a guess, and the wrong
        // guess leaves the user believing a running recording was stopped.
        case .messageReplyTimedOut, .messageReplyFailed:
            return .unresolved("Your iPhone did not answer in time. It may have "
                               + "acted on this — checking.")
        case .payloadTooLarge, .payloadUnsupportedTypes, .invalidParameter:
            return .failed("The watch could not send that command.")
        default:
            return .failed(error.localizedDescription)
        }
    }

    /// Clears a finished message so it does not sit on screen after the user has
    /// read it. Failures are left alone — the whole point of them is that they
    /// persist until acknowledged.
    func acknowledge() {
        if case .confirmed = activity { activity = .idle }
        if case .failed = activity { activity = .idle }
        if case .unresolved = activity { activity = .idle }
    }

    /// Asks the phone for current truth.
    ///
    /// Called when the app appears and when the phone becomes reachable, because
    /// the application context the watch was holding could be from yesterday and
    /// the difference between "idle since yesterday" and "recording right now" is
    /// the only thing this app is for.
    func refresh() { send(.refresh) }

    // MARK: - Receiving

    private var lastReloadedState: WatchLink.Snapshot.State?
    private var lastReloadedAt = Date.distantPast

    private func adopt(_ new: WatchLink.Snapshot) {
        let previousState = snapshot.state
        snapshot = new
        receivedAt = Date()
        hasHeardFromPhone = true
        // The complication reads the same snapshot from the shared store, so the
        // write has to come before the reload, not alongside it.
        ComplicationStore.write(new)

        // Reloaded on a state change, or once a minute, and not on every
        // snapshot. While this app is on screen it polls every couple of seconds
        // for a live level meter, and asking WidgetKit to rebuild the face thirty
        // times a minute would be both throttled and pointless — the complication
        // shows a state and a timer it advances by itself, neither of which
        // changes between polls.
        let stateChanged = new.state != lastReloadedState || previousState != new.state
        if stateChanged || Date().timeIntervalSince(lastReloadedAt) > 60 {
            lastReloadedState = new.state
            lastReloadedAt = Date()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Keeps the state fresh while the user is actually looking at it.
    ///
    /// Without this the level meter is a lie of a particular kind: the phone
    /// pushes application context on *state* changes, so between the start of a
    /// recording and the end of it nothing arrives, and a meter drawn from the
    /// last snapshot would sit frozen at whatever level the room happened to be
    /// at that moment. A frozen meter and a live one look identical, and the
    /// whole reason to show one is to reveal a microphone that is not hearing
    /// anything.
    ///
    /// Polling is affordable precisely because it is scoped to the screen being
    /// up: the watch app in the foreground already has the radio awake and the
    /// user is waiting for the number. It stops the moment the wrist drops.
    func pollWhileVisible() async {
        while !Task.isCancelled {
            refresh()
            // Two seconds is fast enough that the meter reads as live and slow
            // enough that a round trip has comfortably finished before the next
            // one starts.
            try? await Task.sleep(for: .seconds(2))
        }
    }

    // MARK: - WCSessionDelegate

    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            self?.isReachable = reachable
            self?.refresh()
            WatchDelivery.shared.pump()
        }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: (any Error)?) {
        let part = fileTransfer.file.metadata.flatMap { ListenWire.unpack(ListenPart.self, ListenWire.part, from: $0) }, words = error?.localizedDescription
        Task { @MainActor in WatchDelivery.shared.finished(part, error: words) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        // Only the data crosses over. The dictionary itself may not.
        let packed = userInfo.compactMapValues { $0 as? Data }
        Task { @MainActor in WatchDelivery.shared.received(packed) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let packed = message.compactMapValues { $0 as? Data }
        Task { @MainActor in WatchDelivery.shared.received(packed) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            self?.isReachable = reachable
            if reachable { self?.refresh(); WatchDelivery.shared.pump() }
        }
    }

    nonisolated func session(_ session: WCSession,
                             didReceiveApplicationContext applicationContext: [String: Any]) {
        let payload = applicationContext[WatchLink.payloadKey] as? Data
        Task { @MainActor [weak self] in
            guard let payload,
                  let snapshot = try? WatchLink.decoder.decode(WatchLink.Snapshot.self,
                                                               from: payload)
            else { return }
            self?.adopt(snapshot)
        }
    }
}
