import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// What was promised, in every meeting on this phone.
struct TodayTab: View {
    @Environment(RecordingEngine.self) private var engine
    @Environment(PhoneLibrary.self) private var library
    @Binding var open: UUID?

    var body: some View {
        let today = TodayModel.make(promises: library.promises, hasInsights: !library.insights.isEmpty, unread: 0)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.card) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.subheadline).foregroundStyle(Palette.quiet)
                        Text(library.insights.isEmpty ? "Nothing to do yet" : today.headline).font(.system(.title, design: .serif, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                    if library.insights.isEmpty {
                        Text("When your Mac has read a meeting, what you promised in it is listed here, with the words that prove it.").font(.body).foregroundStyle(Palette.quiet).card()
                        MacStatusCard()
                    }
                    group("Late", "exclamationmark.circle", today.overdue)
                    group("Today", "sun.max", today.dueToday)
                    group("Coming up", "calendar", today.comingUp)
                    group("No day was said", "circle.dotted", library.promises.filter { $0.isMine && $0.isOpen && $0.dueDate == nil })
                    group("Waiting on others", "person.2", today.waitingOn)
                }
                .frame(maxWidth: Space.readingWidth, alignment: .leading)
                .padding(.horizontal, Space.card).padding(.bottom, Space.huge)
                .frame(maxWidth: .infinity)
            }
            .background { Wash() }
            .toolbarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private func group(_ title: String, _ symbol: String, _ promises: [Promise]) -> some View {
        if !promises.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Label("\(title)  \(promises.count)", systemImage: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.quiet).padding(.bottom, 4)
                ForEach(promises) { promise in
                    if let proof = promise.proofs.first, let session = engine.sessions.first(where: { $0.id == proof.sessionID }) {
                        PromiseRow(promise, actions: library.actions(for: session)) { library.setDone($0, promise) } open: { open = $0.sessionID }
                        if promise.id != promises.last?.id { Divider().opacity(0.6) }
                    }
                }
            }
            .card(padding: Space.large)
        }
    }
}
