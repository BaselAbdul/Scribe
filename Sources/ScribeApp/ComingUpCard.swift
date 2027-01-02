import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// The next meeting, when something is still open with the people in it.
@MainActor
struct ComingUpCard: View {
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var next: (title: String, start: Date, card: BeforeMeeting)?

    /// Early enough to do something about it.
    private static let ahead: TimeInterval = 3_600

    private func look() {
        guard engine.settings.calendarNaming, engine.state == .idle, let event = engine.calendarTitles.next(within: Self.ahead, from: Date()), let card = assistant.before(event.title, event.people) else { next = nil; return }
        next = (event.title, event.start, card)
    }

    var body: some View {
        Slot {
            if let next {
                VStack(alignment: .leading, spacing: Space.medium) {
                    HStack {
                        Label("At \(next.start.formatted(date: .omitted, time: .shortened)): \(next.title)", systemImage: "calendar").sectionTitle()
                        Spacer()
                    }
                    if let last = next.card.lastTime {
                        VStack(alignment: .leading, spacing: 4) {
                            Button("Last time, \(last.date.formatted(.dateTime.day().month(.wide)))") { engine.revealSession(last.sessionID) }.buttonStyle(.textLink).font(.sized(13, weight: .medium))
                            ForEach(last.lines, id: \.self) { Text($0).font(.sized(15, design: .serif)).lineSpacing(4).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                    list("You still owe them", next.card.yours)
                    list("They still owe you", next.card.theirs)
                }
                .card(isUnderstood: true, padding: Space.wide)
            }
        }
        .task {
            while !Task.isCancelled { look(); try? await Task.sleep(for: .seconds(60)) }
        }
    }

    @ViewBuilder private func list(_ title: String, _ promises: [BeforeMeeting.Open]) -> some View {
        if !promises.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.sized(13, weight: .semibold)).foregroundStyle(Palette.quiet)
                ForEach(promises) { one in
                    HStack(alignment: .firstTextBaseline, spacing: Space.small) {
                        Text("•").foregroundStyle(Palette.quiet).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(one.owner == "You" ? one.text : "\(one.owner): \(one.text)").font(.sized(14)).fixedSize(horizontal: false, vertical: true)
                            Button([one.when.map { "By \($0)" }, one.meeting].compactMap(\.self).joined(separator: ", ")) { engine.revealSession(one.sessionID) }.buttonStyle(.textLink).font(.sized(12))
                        }
                    }
                }
            }
        }
    }
}
