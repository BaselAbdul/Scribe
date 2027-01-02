import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeTranscribe
import ScribeUI
import SwiftUI

/// Room for something that is not always there.
///
/// It exists even while it is empty. What looks for its content would otherwise never run,
/// because to SwiftUI an empty group is no view at all.
struct Slot<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { VStack(alignment: .leading, spacing: 0) { Group { content }.padding(.bottom, Space.wide) }.frame(maxWidth: .infinity, alignment: .leading) }
}

/// What needs the user now, and what happened last.
@MainActor
struct TodayPane: View {
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant

    private var model: TodayModel {
        TodayModel.make(promises: assistant.promises, hasInsights: !assistant.insights.isEmpty, unread: assistant.unread.count)
    }

    /// In the last meeting, worth a listen. Never more than two: nobody checks twenty.
    @State private var toCheck = 0

    private var latest: (session: Session, insights: MeetingInsights)? {
        engine.sessions.lazy.compactMap { session in assistant.insights[session.id].map { (session, $0) } }.first
    }

    var body: some View {
        let model = model
        ScrollView {
            // Each part brings the space under it, so that one with nothing to say leaves none.
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide))).quiet()
                    Text(engine.sessions.isEmpty && engine.hasReadSessionsFolder ? "Record your first meeting" : model.headline).headline()
                }
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                .padding(.bottom, Space.wide)

                GetReadyCard()
                ComingUpCard()
                Slot { if engine.sessions.isEmpty && engine.hasReadSessionsFolder { FirstMeetingCard() } else if model.offersToRead > 0 { offer(model.offersToRead) } }
                group("Late", "exclamationmark.circle", model.overdue)
                group("Today", "sun.max", model.dueToday)
                Slot { if let latest { latestMeeting(latest.session, latest.insights) } }
                group("Coming up", "calendar", model.comingUp)
                group("Waiting on others", "person.2", model.waitingOn)
                // What Scribe would like comes after what the user needs.
                EarTestCard()
                CatchUpCard()
                MissedMeetingLines()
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
        .task(id: latest?.insights.createdAt) { toCheck = latest.map { min(2, assistant.moments(in: $0.session).count) } ?? 0 }
        .onAppear { assistant.looked(.morning); assistant.looked(.beforeMeeting) }
    }

    @ViewBuilder private func group(_ title: String, _ symbol: String, _ promises: [Promise]) -> some View {
        Slot { if !promises.isEmpty { PromiseGroup(title: title, symbol: symbol, promises: promises) } }
    }

    private func offer(_ count: Int) -> some View {
        let recent = assistant.unread.prefix(count), minutes = max(1, Int((recent.reduce(0) { $0 + $1.duration } / 60 * 0.2).rounded(.up)))
        let isBusy = !assistant.thinking.pending.isEmpty || assistant.thinking.status != .idle
        return VStack(alignment: .leading, spacing: Space.medium) {
            Text("Scribe can read your last \(count == 1 ? "meeting" : "\(count) meetings") and list what you promised, what was decided and what is still open. It is done on this Mac and nothing is sent anywhere.")
                .font(.sized(14)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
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
                    Text("Open").font(.sized(12, weight: .medium)).foregroundStyle(Palette.ink)
                }
                Text(session.title).font(.sized(15, weight: .semibold)).lineLimit(2)
                ForEach(Array(insights.brief.prefix(3).enumerated()), id: \.offset) { _, line in
                    Text(line.text).font(.sized(15, design: .serif)).lineSpacing(5).foregroundStyle(.primary.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                let mine = insights.insights.filter { one in one.kind == .commitment && one.state == .open && one.isProminent && !one.isDismissed && session.people?.first { $0.id == one.ownerID }?.isUser == true }.prefix(3)
                if !mine.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("You promised").font(.sized(12, weight: .semibold)).foregroundStyle(Palette.quiet)
                        ForEach(Array(mine)) { Label($0.text, systemImage: "circle").font(.sized(14)).labelStyle(.roomy).lineLimit(2) }
                    }
                }
                HStack(spacing: Space.small) {
                    Text("\(session.createdAt.formatted(date: .abbreviated, time: .shortened)), \(spokenLength(session.duration))").quiet()
                    if toCheck > 0 { Text("\(toCheck) \(toCheck == 1 ? "moment" : "moments") to check").font(.sized(12, weight: .medium)).foregroundStyle(Palette.ink) }
                }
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
                    .buttonStyle(.textLink).font(.sized(12, weight: .medium)).frame(minHeight: 28)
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
    @Environment(RecordingEngine.self) private var engine
    @State private var careful = ModelFetcher(.improving, in: GetReadyCard.isPretendingToBeNew ? URL(fileURLWithPath: "/nowhere") : WhisperModelStore.standardDirectory)
    @State private var hearing = ModelSet.hearing.map { ModelFetcher($0, in: GetReadyCard.isPretendingToBeNew ? URL(fileURLWithPath: "/nowhere") : WhisperModelStore.standardDirectory) }
    @AppStorage("skippedCareful") private var skipsCareful = false
    @AppStorage("skippedHearing") private var skipsHearing = false
    @State private var whisper = GetReadyCard.isPretendingToBeNew ? ModelFetcher(.writing, in: URL(fileURLWithPath: "/nowhere")) : ModelFetcher(.writing, store: .shared)
    /// Another size of Whisper will do as well.
    @State private var hasWhisper = GetReadyCard.hasWhisperNow
    /// For pictures of what a new user sees.
    static var isPretendingToBeNew = false
    private static var hasWhisperNow: Bool { !isPretendingToBeNew && WhisperEngine.isAvailable }

    /// Listening a second time is what makes transcripts good, and needs macOS 26.
    private var canListenTwice: Bool { Self.isPretendingToBeNew || engine.deepTranscripts.map { $0.isAvailable || $0.canBeMadeAvailable } == true }
    private var needsCareful: Bool { canListenTwice && !skipsCareful && !careful.isInstalled }
    private var needsHearing: Bool { canListenTwice && !skipsHearing && hearing.map { !$0.isInstalled } == true }

    private var needsReader: Bool {
        switch assistant.health {
        case .notInstalled, .modelMissing: true
        // Later on, this is a passing thing that the meetings themselves mention.
        case .notRunning: assistant.insights.isEmpty
        default: false
        }
    }

    var body: some View {
        Slot {
            if !hasWhisper || needsReader || needsCareful || needsHearing {
                VStack(alignment: .leading, spacing: Space.large) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Get Scribe ready").sectionTitle()
                        Spacer()
                        if waiting.count > 1 { Button("Get Everything (\(Self.size(waiting)))") { getEverything() }.buttonStyle(.ink).help("Downloads all of it, once. You can go on working.") }
                    }
                    if !hasWhisper {
                        ModelDownloadRow(title: "To write down what is said", detail: "Whisper hears English, Urdu and Hindi. Until it is here, only English is written down.", fetcher: whisper) { hasWhisper = Self.hasWhisperNow }
                    }
                    if needsCareful {
                        ModelDownloadRow(title: "To listen twice", detail: "After each meeting Scribe listens again, carefully, and tells people apart. This is what makes a transcript good.", fetcher: careful, then: { engine.deepTranscripts?.lookForModels() }, skip: { skipsCareful = true })
                    }
                    if needsHearing, let hearing {
                        ModelDownloadRow(title: "To hear two languages at once", detail: "For Urdu or Hindi mixed with English in one sentence.", fetcher: hearing, skip: { skipsHearing = true })
                    }
                    if needsReader { reader }
                }
                .card(padding: Space.wide)
            }
        }
        .task { await assistant.checkHealth() }
        .onAppear { hasWhisper = Self.hasWhisperNow; if !Self.isPretendingToBeNew { whisper.look(); careful.look(); hearing?.look() } }
        // They have been away to install something.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await assistant.checkHealth(); assistant.thinking.poke() } }
    }

    /// What can be downloaded from here and is not on its way yet.
    private var waiting: [ModelFetcher] {
        ((hasWhisper ? [] : [whisper]) + (needsCareful ? [careful] : []) + (needsHearing ? [hearing].compactMap { $0 } : [])).filter { !$0.isInstalled && $0.fraction == nil }
    }

    private static func size(_ fetchers: [ModelFetcher]) -> String { ByteCountFormatter.string(fromByteCount: fetchers.reduce(0) { $0 + $1.set.byteCount }, countStyle: .file) }

    private func getEverything() {
        let needed = waiting
        for one in needed {
            one.start {
                hasWhisper = Self.hasWhisperNow
                engine.deepTranscripts?.lookForModels()
            }
        }
        if case .modelMissing? = assistant.health { assistant.downloadReader() }
    }

    private var reader: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
            VStack(alignment: .leading, spacing: 3) {
                Text("To understand your meetings").font(.sized(14, weight: .semibold))
                if case .modelMissing? = assistant.health {
                    Text("Gemma reads each meeting on this Mac, and finds what was decided and promised. 7.7 GB from ollama.com, once.").quiet().fixedSize(horizontal: false, vertical: true)
                    if let progress = assistant.readerProgress { HStack { ProgressView(value: progress).tint(Palette.ink); Text("\(Int(progress * 100))%").quiet().monospacedDigit() } }
                    if let problem = assistant.readerProblem { Text(problem).font(.sized(12, weight: .medium)).fixedSize(horizontal: false, vertical: true) }
                } else if assistant.health == .notRunning {
                    Text("Ollama is installed. Now open it, and come back.").quiet()
                } else {
                    Text("Ollama is a free app that runs the model which reads your meetings, on this Mac. Until it is here, there are no summaries.").quiet().fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Space.medium)
            if case .modelMissing? = assistant.health {
                if assistant.readerProgress == nil { Button("Download") { assistant.downloadReader() }.accessibilityLabel("Download for understanding your meetings") } else { Button("Cancel") { assistant.cancelReader() } }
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
            HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
                Button("Record", systemImage: "record.circle") { engine.start() }.buttonStyle(.ink).controlSize(.large)
                SampleMeetingButton()
            }
        }
        .card(padding: Space.wide)
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
            Text("\(number)").font(.sized(17, weight: .semibold, design: .serif)).foregroundStyle(Palette.quiet).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.sized(14, weight: .semibold))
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
        Text(emptyText).font(.sized(14)).lineSpacing(4).foregroundStyle(Palette.quiet).frame(maxWidth: .infinity, alignment: .leading).card()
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
