import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// One quiet line for a call that was not recorded.
@MainActor
struct MissedMeetingLines: View {
    @Environment(RecordingEngine.self) private var engine
    @AppStorage("missedSilenced") private var silenced = ""
    /// Nothing from before Scribe could have said so.
    @AppStorage("missedSince") private var since = 0.0
    @State private var missed: [CalendarEventSummary] = []

    private func find() {
        if since == 0 { since = Date().timeIntervalSince1970 }
        guard engine.settings.calendarNaming, engine.state == .idle else { missed = []; return }
        missed = MissedMeetings.find(events: engine.calendarTitles.lastDay(), recordings: engine.sessions.map { ($0.createdAt, $0.createdAt.addingTimeInterval(max(60, $0.duration))) },
                                     silenced: Set(silenced.components(separatedBy: "\n")), since: Date(timeIntervalSince1970: since))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(missed, id: \.start) { event in
                HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
                    Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(Palette.quiet).accessibilityHidden(true)
                    Text("You had “\(event.title)” at \(event.start.formatted(date: .omitted, time: .shortened)). Nothing was recorded.").quiet().lineLimit(2)
                    Spacer(minLength: Space.small)
                    Button("Don\u{2019}t Tell Me About These") { silenced += (silenced.isEmpty ? "" : "\n") + MissedMeetings.key(event.title); find() }.controlSize(.small)
                }
                .padding(.bottom, Space.medium)
            }
        }
        .task(id: engine.sessions.count) { find() }
    }
}
