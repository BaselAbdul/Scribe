import AppIntents
import SwiftUI
import WidgetKit

/// Listening, from the watch face. One touch starts it.
struct ListenComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.scribe.mobile.watchkitapp.listen", provider: ListenProvider()) { entry in
            ListenComplicationView(face: entry.face)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(entry.face.isListening || entry.face.isPaused ? URL(string: "scribe-watch://open") : ListenLink.start)
        }
        .configurationDisplayName("Listen")
        .description("Starts recording with your watch in one touch.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

struct ListenEntry: TimelineEntry { var date: Date; var face: ListenFace }

struct ListenProvider: TimelineProvider {
    func placeholder(in context: Context) -> ListenEntry { ListenEntry(date: .now, face: .idle) }
    func getSnapshot(in context: Context, completion: @escaping (ListenEntry) -> Void) { completion(ListenEntry(date: .now, face: context.isPreview ? .idle : .read())) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ListenEntry>) -> Void) {
        let face = ListenFace.read()
        var entries = [ListenEntry(date: .now, face: face)]
        // If the app is ended, nobody comes to say so. A timer that is over is over.
        if let end = face.endsAt, end > .now { entries.append(ListenEntry(date: end, face: .idle)) }
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct ListenComplicationView: View {
    var face: ListenFace
    @Environment(\.widgetFamily) private var family

    private var symbol: String { face.isListening ? "waveform" : face.isPaused ? "pause.fill" : "mic.fill" }

    var body: some View {
        switch family {
        case .accessoryInline:
            if let from = face.countsFrom, face.isListening { Label { Text(timerInterval: from...Date.distantFuture, countsDown: false) } icon: { Image(systemName: symbol) } } else { Label(face.isPaused ? "Paused" : "Listen", systemImage: symbol) }
        case .accessoryCorner:
            Image(systemName: symbol).font(.system(size: 22, weight: .medium)).widgetAccentable()
                .widgetLabel { if let from = face.countsFrom, face.isListening { Text(timerInterval: from...Date.distantFuture, countsDown: false) } else { Text(face.isPaused ? "Paused" : "Listen") } }
        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 24, weight: .medium)).widgetAccentable()
                VStack(alignment: .leading, spacing: 1) {
                    Text(face.isListening ? "Listening" : face.isPaused ? "Paused" : "Listen").font(.headline)
                    if let from = face.countsFrom, face.isListening { Text(timerInterval: from...Date.distantFuture, countsDown: false).monospacedDigit() } else if !face.isPaused { Text("One touch to start").foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
        default:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: symbol).font(.system(size: face.isListening ? 14 : 20, weight: .medium)).widgetAccentable()
                    if let from = face.countsFrom, face.isListening { Text(timerInterval: from...Date.distantFuture, countsDown: false).font(.system(size: 11, design: .rounded)).monospacedDigit().multilineTextAlignment(.center) }
                }
            }
        }
    }
}

/// The same, in Control Centre, the Smart Stack and on the Action button.
struct ListenControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.scribe.mobile.watchkitapp.listen-control") {
            ControlWidgetButton(action: ListenNowIntent()) { Label("Listen", systemImage: "waveform") }
        }
        .displayName("Listen")
        .description("Starts recording with your watch.")
    }
}
