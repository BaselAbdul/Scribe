import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeTranscribe
import ScribeUI
import SwiftUI

/// What needs the user now, and what happened last.
@MainActor
struct TodayPane: View {
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant

    private var model: TodayModel {
        TodayModel.make(promises: assistant.promises, hasInsights: !assistant.insights.isEmpty, unread: assistant.unread.count)
    }

    private var latest: (session: Session, insights: MeetingInsights)? {
        engine.sessions.lazy.compactMap { session in assistant.insights[session.id].map { (session, $0) } }.first
    }

    var body: some View {
        let model = model
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.wide) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide))).quiet()
                    Text(engine.sessions.isEmpty && engine.hasReadSessionsFolder ? "Record your first meeting" : model.headline).headline()
                }
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)

                GetReadyCard()
                if engine.sessions.isEmpty && engine.hasReadSessionsFolder { FirstMeetingCard() } else if model.offersToRead > 0 { offer(model.offersToRead) }
                group("Late", "exclamationmark.circle", model.overdue)
                group("Today", "sun.max", model.dueToday)
                if let latest { latestMeeting(latest.session, latest.insights) }
                group("Coming up", "calendar", model.comingUp)
                group("Waiting on others", "person.2", model.waitingOn)
                if !assistant.memory.timing.quieted.isEmpty {
                    HStack {
                        Text("Scribe stopped some of its notifications, because the last few were not opened.").quiet()
                        Button("Turn On Again") { assistant.wakeNotifications() }.controlSize(.small)
                    }
                }
            }
            .frame(maxWidth: Space.readingWidth, alignment: .leading)
            .padding(Space.huge)
            .frame(maxWidth: .infinity)
        }
        .onAppear { assistant.looked(.morning); assistant.looked(.beforeMeeting) }
    }

    @ViewBuilder private func group(_ title: String, _ symbol: String, _ promises: [Promise]) -> some View {
        if !promises.isEmpty { PromiseGroup(title: title, symbol: symbol, promises: promises) }
    }

    private func offer(_ count: Int) -> some View {
        let recent = assistant.unread.prefix(count), minutes = max(1, Int((recent.reduce(0) { $0 + $1.duration } / 60 * 0.2).rounded(.up)))
        let isBusy = !assistant.thinking.pending.isEmpty || assistant.thinking.status != .idle
        return VStack(alignment: .leading, spacing: Space.medium) {
            Text("Scribe can read your last \(count == 1 ? "meeting" : "\(count) meetings") and list what you promised, what was decided and what is still open. It is done on this Mac and nothing is sent anywhere.")
                .font(.system(size: 14)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.medium) {
                Button("Read My Last \(count == 1 ? "Meeting" : "\(count) Meetings")") { assistant.understandRecent(count) }
                    .buttonStyle(.ink).controlSize(.large).disabled(isBusy)
                Text(isBusy ? "Reading now. You can carry on working." : "About \(minutes) \(minutes == 1 ? "minute" : "minutes"), in the background.").quiet()
            }
        }
        .card(isUnderstood: true, padding: Space.wide)
    }

    private func latestMeeting(_ session: Session, _ insights: MeetingInsights) -> some View {
        Button { engine.revealSession(session.id) } label: {
            VStack(alignment: .leading, spacing: Space.medium) {
                HStack {
                    Label("Your last meeting", systemImage: "sparkles").sectionTitle()
                    Spacer()
                    Text("Open").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
                }
                Text(session.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                ForEach(Array(insights.brief.prefix(3).enumerated()), id: \.offset) { _, line in
                    Text(line.text).font(.system(size: 15, design: .serif)).lineSpacing(5).foregroundStyle(.primary.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                Text("\(session.createdAt.formatted(date: .abbreviated, time: .shortened)), \(spokenLength(session.duration))").quiet()
            }
            .card(isUnderstood: true, padding: Space.wide)
            .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the meeting")
    }
}

@MainActor
struct PromiseGroup: View {
    var title: String
    var symbol: String
    var promises: [Promise]
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var isOpen = false
    private static let fold = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Label(title, systemImage: symbol).sectionTitle()
                Text("\(promises.count)").quiet().monospacedDigit()
            }
            .padding(.bottom, 4)
            let shown = isOpen ? promises : Array(promises.prefix(Self.fold))
            ForEach(shown) { promise in
                if let proof = promise.proofs.first, let session = assistant.session(proof.sessionID) {
                    PromiseRow(promise, actions: assistant.actions(for: session)) { assistant.setDone($0, promise) } open: { engine.revealSession($0.sessionID) }
                    if promise.id != shown.last?.id { Divider().opacity(0.6) }
                }
            }
            if promises.count > Self.fold {
                Button(isOpen ? "Show Fewer" : "Show \(promises.count - Self.fold) More") { isOpen.toggle() }
                    .buttonStyle(.textLink).font(.system(size: 12, weight: .medium)).frame(minHeight: 28)
            }
        }
        .card()
    }
}

/// What a new Mac does not have yet. Gone for good as soon as it has.
///
/// Without Whisper only English is written down, and without the model that reads there
/// are no summaries. Both used to be found out from a meeting that went badly.
@MainActor
struct GetReadyCard: View {
    @Environment(Assistant.self) private var assistant
    @State private var whisper = GetReadyCard.isPretendingToBeNew ? ModelFetcher(.writing, in: URL(fileURLWithPath: "/nowhere")) : ModelFetcher(.writing, store: .shared)
    /// Another size of Whisper will do as well.
    @State private var hasWhisper = GetReadyCard.hasWhisperNow
    /// For pictures of what a new user sees.
    static var isPretendingToBeNew = false
    private static var hasWhisperNow: Bool { !isPretendingToBeNew && WhisperEngine.isAvailable }

    private var needsReader: Bool {
        switch assistant.health {
        case .notInstalled, .modelMissing: true
        // Later on, this is a passing thing that the meetings themselves mention.
        case .notRunning: assistant.insights.isEmpty
        default: false
        }
    }

    var body: some View {
        Group {
            if !hasWhisper || needsReader {
                VStack(alignment: .leading, spacing: Space.large) {
                    Text("Get Scribe ready").sectionTitle()
                    if !hasWhisper {
                        ModelDownloadRow(title: "To write down what is said", detail: "Whisper hears English, Urdu and Hindi. Until it is here, only English is written down.", fetcher: whisper) { hasWhisper = Self.hasWhisperNow }
                    }
                    if needsReader { reader }
                }
                .card(padding: Space.wide)
            }
        }
        .task { await assistant.checkHealth() }
        .onAppear { hasWhisper = Self.hasWhisperNow; whisper.look() }
        // They have been away to install something.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await assistant.checkHealth(); assistant.thinking.poke() } }
    }

    private var reader: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
            VStack(alignment: .leading, spacing: 3) {
                Text("To understand your meetings").font(.system(size: 14, weight: .semibold))
                if case .modelMissing(let name)? = assistant.health {
                    Text("Almost there. Open Terminal and run “ollama pull \(name)”. 7.7 GB from ollama.com, once.").quiet().fixedSize(horizontal: false, vertical: true)
                } else if assistant.health == .notRunning {
                    Text("Ollama is installed. Now open it, and come back.").quiet()
                } else {
                    Text("Ollama is a free app that runs the model which reads your meetings, on this Mac. Until it is here, there are no summaries.").quiet().fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Space.medium)
            if case .modelMissing(let name)? = assistant.health {
                Button("Copy") { Assistant.copy("ollama pull \(name)") }.accessibilityLabel("Copy the command")
            } else if assistant.health == .notRunning, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.ollama") {
                Button("Open Ollama") { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
            } else {
                Link("Get Ollama", destination: URL(string: "https://ollama.com/download")!).buttonStyle(.bordered)
            }
        }
    }
}

/// The first thing a new user sees, and the only instructions there are.
@MainActor
struct FirstMeetingCard: View {
    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            step(1, "Press Record when the meeting starts", "Scribe hears you and everyone on the call, whichever app it is in.")
            step(2, "Press Stop when it ends", "The words are written down as people speak, in English, Urdu and Hindi.")
            step(3, "Come back in a few minutes", "What was decided, and what you promised, will be waiting here with the words that prove it.")
            Button("Record", systemImage: "record.circle") { engine.start() }.buttonStyle(.ink).controlSize(.large)
        }
        .card(isUnderstood: true, padding: Space.wide)
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
            Text("\(number)").font(.system(size: 17, weight: .semibold, design: .serif)).foregroundStyle(Palette.quiet).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).quiet().fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Everything anybody promised, in every meeting.
@MainActor
struct PromisesPane: View {
    enum Shelf: String, CaseIterable, Identifiable {
        case mine = "Mine", others = "Other People's", quiet = "Gone Quiet", done = "Done"
        var id: Self { self }
    }

    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var shelf = Shelf.mine

    private func on(_ shelf: Shelf) -> [Promise] {
        assistant.promises.filter { promise in
            switch shelf {
            case .mine: promise.isMine && promise.isOpen && promise.status != .quiet
            case .others: !promise.isMine && promise.isOpen && promise.status != .quiet
            case .quiet: promise.status == .quiet
            case .done: promise.status == .done
            }
        }
    }

    var body: some View {
        let shown = on(shelf)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.wide) {
                Text(headline).headline().accessibilityAddTraits(.isHeader)
                Picker("Show", selection: $shelf) {
                    ForEach(Shelf.allCases) { shelf in Text(on(shelf).isEmpty ? shelf.rawValue : "\(shelf.rawValue) (\(on(shelf).count))").tag(shelf) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.large)
                if shown.isEmpty { empty } else { PromiseGroup(title: shelf.rawValue, symbol: "checklist", promises: shown) }
            }
            .frame(maxWidth: Space.readingWidth, alignment: .leading)
            .padding(Space.huge)
            .frame(maxWidth: .infinity)
        }
    }

    private var headline: String {
        let mine = on(.mine).count
        return assistant.insights.isEmpty ? "No promises yet" : mine == 0 ? "You have kept every promise" : "You have \(mine) open \(mine == 1 ? "promise" : "promises")"
    }

    private var empty: some View {
        Text(emptyText).font(.system(size: 14)).lineSpacing(4).foregroundStyle(Palette.quiet).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private var emptyText: String {
        if assistant.insights.isEmpty { return "When Scribe has read a meeting, everything anybody promised in it is listed here, with who said it and when it is due." }
        return switch shelf {
        case .mine: "Nothing is open. What you promise in your next meeting will appear here."
        case .others: "Nobody owes you anything that Scribe knows of."
        case .quiet: "Promises that have not come up in the last three meetings with the same people appear here."
        case .done: "Tick a promise and it moves here."
        }
    }
}
