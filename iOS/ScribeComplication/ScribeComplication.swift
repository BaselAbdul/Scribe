import SwiftUI
import WidgetKit

/// The complication: is a recording running, without opening anything.
///
/// This is the part of the feature that justifies the rest. A remote control you
/// have to launch to consult is barely better than taking the phone out; a dot
/// on the watch face that says "recording" is the thing the user actually wanted.
///
/// It runs in its own process and cannot talk to the phone, so everything it
/// knows comes out of the App Group container that the watch app writes to. That
/// means it is always looking at the past, and the interesting design problem
/// here is not the layout — it is refusing to imply more confidence than the age
/// of that data supports. See `getTimeline`.
///
/// One oddity worth explaining rather than leaving to be discovered: this target
/// ships with the bundle identifier `com.scribe.mobile.watchkitapp.status`, not
/// `…​.complication`, which is what everything else here is called. The obvious
/// identifier is registered to somebody else's team and Apple refuses it with
/// "cannot be registered to your development team because it is not available".
/// An extension's identifier has to be prefixed by its containing app's, so
/// there was no way around it but a different last component. It is fixed now
/// and must stay fixed: changing it costs an App ID against a free account's
/// allowance of ten per seven days.
@main
struct ScribeComplicationBundle: WidgetBundle {
    var body: some Widget {
        ListenComplication()
        ListenControl()
        RecordingStatusComplication()
    }
}

struct RecordingStatusComplication: Widget {

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.scribe.mobile.watchkitapp.recording-status",
                            provider: RecordingStatusProvider()) { entry in
            RecordingStatusView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("iPhone Recording")
        .description("Whether Scribe is recording on your iPhone.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner,
                            .accessoryInline, .accessoryRectangular])
    }
}

// MARK: - Timeline

struct RecordingStatusEntry: TimelineEntry {
    var date: Date
    /// The last state the watch app saw, or `nil` if it has never seen one — or
    /// if the App Group is unreadable, which is indistinguishable from here and
    /// is treated the same way, because both mean "this complication does not
    /// know" and neither means "not recording".
    var snapshot: WatchLink.Snapshot?
    /// When the watch app wrote that snapshot, on this watch's clock.
    var anchor: Date
    /// False once the snapshot is too old for its claim to be worth repeating.
    var confirmed: Bool
}

struct RecordingStatusProvider: TimelineProvider {

    /// How long a `recording` claim is repeated before it is qualified.
    ///
    /// A recording is a claim that decays: the interesting thing about it is that
    /// audio was still arriving when the snapshot was taken. If the phone goes
    /// out of range, or is switched off, the complication has no way to learn
    /// that — so a face that kept showing a confident red dot and a rising timer
    /// would be asserting something it stopped knowing an hour ago. After this
    /// long it says so instead.
    private static let confidenceWindow: TimeInterval = 10 * 60

    func placeholder(in context: Context) -> RecordingStatusEntry {
        RecordingStatusEntry(date: Date(), snapshot: nil, anchor: Date(), confirmed: false)
    }

    func getSnapshot(in context: Context,
                     completion: @escaping (RecordingStatusEntry) -> Void) {
        completion(currentEntry(at: Date(), confirmed: true))
    }

    /// One entry now, and — while recording — a second one at the moment the
    /// first stops being trustworthy.
    ///
    /// The second entry is the whole point. WidgetKit will not wake this provider
    /// on its own when the phone goes quiet, and the watch app cannot ask it to
    /// because the watch app is asleep too. Scheduling the qualification in
    /// advance is the only way the face degrades honestly without anything having
    /// to notice that contact was lost.
    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<RecordingStatusEntry>) -> Void) {
        let now = Date()
        let entry = currentEntry(at: now, confirmed: true)
        guard let snapshot = entry.snapshot, snapshot.state != .idle else {
            // Nothing is happening, and nothing happening does not decay. The
            // next reload comes from the watch app when the phone says otherwise.
            completion(Timeline(entries: [entry], policy: .never))
            return
        }
        let expiry = entry.anchor.addingTimeInterval(Self.confidenceWindow)
        guard expiry > now else {
            completion(Timeline(entries: [currentEntry(at: now, confirmed: false)],
                                policy: .never))
            return
        }
        var stale = entry
        stale.date = expiry
        stale.confirmed = false
        completion(Timeline(entries: [entry, stale], policy: .never))
    }

    private func currentEntry(at date: Date, confirmed: Bool) -> RecordingStatusEntry {
        guard let stored = ComplicationStore.read() else {
            return RecordingStatusEntry(date: date, snapshot: nil,
                                        anchor: date, confirmed: false)
        }
        let fresh = confirmed
            && date.timeIntervalSince(stored.writtenAt) < Self.confidenceWindow
        return RecordingStatusEntry(date: date,
                                    snapshot: stored.snapshot,
                                    anchor: stored.writtenAt,
                                    confirmed: fresh)
    }
}

// MARK: - Views

struct RecordingStatusView: View {

    var entry: RecordingStatusEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            // One line, no colour, no icon of its own choosing: the inline slot
            // renders whatever it is given as plain text, so the state has to be
            // carried by the words.
            Text(inlineText)
        case .accessoryCorner:
            Image(systemName: symbol)
                .font(.title2)
                .widgetLabel { Text(shortText) }
        case .accessoryRectangular:
            rectangular
        default:
            circular
        }
    }

    // MARK: Words

    /// The state in as few characters as will still be unambiguous.
    ///
    /// `.recording` is the only one that gets the elapsed time, because it is the
    /// only one where the number is still moving and therefore the only one where
    /// it says something a glance cannot get from the state alone.
    private var state: WatchLink.Snapshot.State? { entry.snapshot?.state }

    private var shortText: String {
        guard let state else { return "—" }
        if !entry.confirmed { return "?" }
        switch state {
        case .idle: return "Off"
        case .recording: return WatchLink.formatDuration(projectedElapsed)
        case .paused: return "Paused"
        case .stopping: return "Saving"
        }
    }

    private var inlineText: String {
        guard let state else { return "Scribe — no data" }
        if !entry.confirmed {
            return state == .idle ? "Scribe — not recording" : "Scribe — unconfirmed"
        }
        switch state {
        case .idle: return "Scribe — not recording"
        case .recording: return "Scribe — \(WatchLink.formatDuration(projectedElapsed))"
        case .paused: return "Scribe — paused"
        case .stopping: return "Scribe — saving"
        }
    }

    private var longText: String {
        guard let state else { return "Open Scribe" }
        if !entry.confirmed {
            return state == .idle ? "Not recording" : "Unconfirmed — open Scribe"
        }
        switch state {
        case .idle: return "Not recording"
        case .recording: return "Recording"
        case .paused: return "Paused"
        case .stopping: return "Saving"
        }
    }

    private var symbol: String {
        guard let state else { return "questionmark" }
        if !entry.confirmed && state != .idle { return "questionmark.circle" }
        switch state {
        case .idle: return "mic.slash"
        case .recording: return "mic.fill"
        case .paused: return "pause.circle"
        case .stopping: return "arrow.down.circle"
        }
    }

    private var tint: Color {
        guard let state, entry.confirmed else { return .secondary }
        switch state {
        case .idle: return .secondary
        case .recording: return .primary
        case .paused: return .secondary
        case .stopping: return .secondary
        }
    }

    /// Media time as of the entry's own date, not as of now.
    ///
    /// A widget view is rendered for a timeline entry that may be in the future,
    /// so `Date()` here would be the wrong clock. Only advanced while recording,
    /// for the same reason the watch app only advances it while recording: this
    /// is the media clock, and a paused recording's file is not growing.
    private var projectedElapsed: TimeInterval {
        guard let snapshot = entry.snapshot else { return 0 }
        return snapshot.projectedMediaElapsed(receivedAt: entry.anchor, now: entry.date)
    }

    // MARK: Layouts

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(tint)
                if state == .recording, entry.confirmed {
                    // A widget cannot redraw every second, but it can hand the
                    // system a running timer and let it do the counting. The
                    // virtual start is placed so that the timer reads the media
                    // elapsed time now and keeps going from there.
                    Text(timerInterval: timerStart...Date.distantFuture,
                         countsDown: false)
                        .font(.system(size: 11, design: .rounded))
                        .monospacedDigit()
                } else {
                    Text(shortText)
                        .font(.system(size: 11))
                        .minimumScaleFactor(0.7)
                }
            }
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text("Scribe").font(.headline)
            }
            Text(longText)
                .font(.caption)
                .foregroundStyle(tint)
            if state == .recording, entry.confirmed {
                Text(timerInterval: timerStart...Date.distantFuture, countsDown: false)
                    .font(.caption2)
                    .monospacedDigit()
            } else if let snapshot = entry.snapshot,
                      snapshot.state != .idle,
                      !entry.confirmed {
                Text("last seen \(entry.anchor, style: .relative) ago")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The instant a timer would have to have started for it to read
    /// `projectedElapsed` at this entry's date.
    private var timerStart: Date {
        entry.date.addingTimeInterval(-projectedElapsed)
    }
}
