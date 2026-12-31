import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct ScribeWidgets: WidgetBundle {
    var body: some Widget {
        ListenControl()
        ListenWidget()
        ListeningLiveActivity()
    }
}

/// For Control Centre, the Lock Screen's corner and the Action button.
struct ListenControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.scribe.mobile.listen") {
            ControlWidgetButton(action: ListenOnPhoneIntent()) { Label("Listen", systemImage: "waveform") }
        }
        .displayName("Listen")
        .description("Starts recording without opening Scribe.")
    }
}

/// One touch on the Lock Screen or the Home Screen.
struct ListenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.scribe.mobile.listen-widget", provider: Still()) { _ in ListenWidgetView() }
            .configurationDisplayName("Listen")
            .description("Starts recording in one touch.")
            .supportedFamilies([.accessoryCircular, .accessoryRectangular, .systemSmall])
    }

    struct Entry: TimelineEntry { var date: Date }
    struct Still: TimelineProvider {
        func placeholder(in context: Context) -> Entry { Entry(date: .now) }
        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) { completion(Timeline(entries: [Entry(date: .now)], policy: .never)) }
    }
}

struct ListenWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(intent: ListenOnPhoneIntent()) {
            switch family {
            case .accessoryCircular: ZStack { AccessoryWidgetBackground(); Image(systemName: "waveform").font(.system(size: 24, weight: .medium)).widgetAccentable() }
            case .accessoryRectangular: Label("Listen", systemImage: "waveform").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            default:
                VStack(alignment: .leading) {
                    Image(systemName: "waveform").font(.system(size: 34, weight: .medium)).foregroundStyle(scheme == .dark ? WatchPalette.eigengrau : WatchPalette.porcelain).frame(width: 60, height: 60).background(scheme == .dark ? WatchPalette.porcelain : WatchPalette.eigengrau, in: Circle())
                    Spacer()
                    Text("Listen").font(.title3.weight(.semibold))
                    Text("Starts at once").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .containerBackground(for: .widget) {
            ZStack {
                scheme == .dark ? WatchPalette.eigengrau : WatchPalette.porcelain
                Ribbon().frame(width: 130, height: 250).rotationEffect(.degrees(14)).offset(x: 44).blur(radius: 4).opacity(0.14)
            }
        }
    }
}

struct ListeningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivity.self) { context in
            HStack(spacing: 14) {
                Image(systemName: context.state.isPaused ? "pause.fill" : "waveform").font(.system(size: 24, weight: .medium)).foregroundStyle(context.state.isPaused ? .secondary : .primary)
                    .symbolEffect(.variableColor.iterative, isActive: !context.state.isPaused)
                VStack(alignment: .leading, spacing: 1) {
                    Text(context.state.isPaused ? "Paused" : "Listening").font(.headline)
                    Elapsed(state: context.state).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button(intent: MarkOnPhoneIntent()) { Image(systemName: "bookmark").frame(width: 24, height: 24) }.accessibilityLabel("Mark this moment")
                Button(intent: PauseOnPhoneIntent()) { Image(systemName: context.state.isPaused ? "play.fill" : "pause.fill").frame(width: 24, height: 24) }.accessibilityLabel(context.state.isPaused ? "Resume" : "Pause")
                Button(intent: StopOnPhoneIntent()) { Image(systemName: "stop.fill").frame(width: 24, height: 24) }.accessibilityLabel("Stop")
            }
            .padding(16)
            .foregroundStyle(WatchPalette.porcelain).activityBackgroundTint(WatchPalette.eigengrau).activitySystemActionForegroundColor(WatchPalette.porcelain)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label(context.state.isPaused ? "Paused" : "Listening", systemImage: context.state.isPaused ? "pause.fill" : "waveform").font(.headline).foregroundStyle(context.state.isPaused ? .secondary : .primary) }
                DynamicIslandExpandedRegion(.trailing) { Elapsed(state: context.state).font(.title3) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Button(intent: MarkOnPhoneIntent()) { Label("Mark", systemImage: "bookmark").frame(maxWidth: .infinity) }
                        Button(intent: PauseOnPhoneIntent()) { Label(context.state.isPaused ? "Resume" : "Pause", systemImage: context.state.isPaused ? "play.fill" : "pause.fill").frame(maxWidth: .infinity) }
                        Button(intent: StopOnPhoneIntent()) { Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                    }
                }
            } compactLeading: { Image(systemName: context.state.isPaused ? "pause.fill" : "waveform").foregroundStyle(context.state.isPaused ? .secondary : .primary) } compactTrailing: { Elapsed(state: context.state).font(.caption).frame(maxWidth: 52) } minimal: {
                Image(systemName: "waveform").foregroundStyle(context.state.isPaused ? .secondary : .primary)
            }
        }
    }
}

/// Counted by the system, so it is right while the app is asleep.
private struct Elapsed: View {
    var state: ListeningActivity.ContentState

    var body: some View {
        if state.isPaused { Text(Duration.seconds(state.elapsed), format: .time(pattern: state.elapsed >= 3_600 ? .hourMinuteSecond : .minuteSecond)).monospacedDigit() } else {
            Text(timerInterval: state.countsFrom...Date.distantFuture, countsDown: false).monospacedDigit().multilineTextAlignment(.trailing)
        }
    }
}
