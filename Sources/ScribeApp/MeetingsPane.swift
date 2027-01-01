import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// Every recording on the left, and the one being read on the right.
@MainActor
struct MeetingsPane: View {
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var chosen: UUID?
    @State private var filter = ""
    @State private var toDelete: Session?
    @State private var toRename: Session?
    @State private var newTitle = ""

    private var shown: [Session] {
        let words = filter.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return engine.sessions }
        return engine.sessions.filter { session in
            let text = ([session.title] + (session.people ?? []).compactMap(\.name)).joined(separator: " ")
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    var body: some View {
        Group {
            if engine.sessions.isEmpty { nothing } else {
                // The width is shared here, or the page would ask for more than there is, and a
                // window that gets less than it asks for is cut off on both sides.
                GeometryReader { space in
                let share = ListAndPage(width: space.size.width)
                HStack(spacing: 0) {
                    list.frame(width: share.list)
                    Divider().opacity(0.5)
                    if let session = engine.sessions.first(where: { $0.id == chosen }) {
                        MeetingPage(session: session).id(session.id).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView("Choose a Meeting", systemImage: "rectangle.stack", description: Text("What was decided and promised in it will be shown here."))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .environment(\.isTight, share.isTight)
                }
            }
        }
        .onAppear {
            engine.reloadSessions()
            show(engine.sessionToReveal)
            if chosen == nil { chosen = engine.sessions.first?.id }
        }
        .onChange(of: engine.sessionToReveal) { _, id in show(id) }
        .onChange(of: engine.sessions.first?.id) { _, first in if chosen == nil { chosen = first } }
        .confirmationDialog("Delete “\(toDelete?.title ?? "")”?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible, presenting: toDelete) { session in
            Button("Delete Recording", role: .destructive) {
                if chosen == session.id { chosen = nil }
                engine.deleteSession(session.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Its sound, its transcript and everything found in it are removed from this Mac. This cannot be undone.") }
        .alert("Rename This Meeting", isPresented: Binding(get: { toRename != nil }, set: { if !$0 { toRename = nil } }), presenting: toRename) { session in
            TextField("Name", text: $newTitle)
            Button("Rename") {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { engine.renameSession(session.id, to: title) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .environment(\.meetingRequests, MeetingRequests(rename: { newTitle = $0.title; toRename = $0 }, delete: { toDelete = $0 }))
    }

    private func show(_ id: UUID?) {
        guard let id else { return }
        filter = ""
        chosen = id
        engine.clearSessionToReveal()
    }

    // MARK: The list

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(Palette.quiet).accessibilityHidden(true)
                TextField("Filter by name or person", text: $filter).textFieldStyle(.plain)
                if !filter.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { filter = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Palette.quiet).help("Clear")
                }
            }
            .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 30)
            .background(Palette.page.opacity(0.7), in: Capsule())
            .overlay { Capsule().strokeBorder(Palette.line.opacity(0.10), lineWidth: 1) }
            .padding(Space.medium)
            if shown.isEmpty {
                ContentUnavailableView("No Matches", systemImage: "line.3.horizontal.decrease", description: Text("No meeting has that in its name or its people. To search what was said, use Ask."))
            } else {
                rows
            }
        }
    }

    /// Not a `List`: that one puts each of its rows through the older layout of AppKit to find
    /// out how high it is, which was a quarter of the time this page took, and it shows what
    /// is chosen in the Mac's accent colour. The arrow keys work here as they did there.
    private var rows: some View {
        let shown = shown, days = knownDays(DaysKey(sessions: shown, today: Calendar.current.startOfDay(for: Date()))) { Self.byDay($0.sessions) }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(days, id: \.title) { day in
                        Text(day.title).sectionTitle().padding(.top, Space.medium).padding(.bottom, 4).padding(.horizontal, 12).accessibilityAddTraits(.isHeader)
                        ForEach(day.sessions) { session in
                            MeetingRow(session: session, isChosen: session.id == chosen) { chosen = session.id; hasKeys = true }.contextMenu { MeetingMenu(session: session) }
                        }
                    }
                }
                .padding(.horizontal, Space.small).padding(.bottom, Space.large)
            }
            .focusable().focusEffectDisabled().focused($hasKeys)
            .onMoveCommand { way in
                guard way == .up || way == .down, let next = Self.next(to: chosen, in: shown.map(\.id), isDown: way == .down) else { return }
                chosen = next
                proxy.scrollTo(next)
            }
            .onAppear { if let chosen, chosen != shown.first?.id { proxy.scrollTo(chosen, anchor: .center) } }
            .onChange(of: chosen) { _, id in if let id { proxy.scrollTo(id) } }
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        .accessibilityElement(children: .contain).accessibilityLabel("Meetings")
    }

    @FocusState private var hasKeys: Bool
    private struct DaysKey: Equatable { var sessions: [Session], today: Date }
    @State private var knownDays = Remembered<DaysKey, [(title: String, sessions: [Session])]>()

    static func next(to id: UUID?, in all: [UUID], isDown: Bool) -> UUID? {
        guard let id, let index = all.firstIndex(of: id) else { return all.first }
        let next = index + (isDown ? 1 : -1)
        return all.indices.contains(next) ? all[next] : nil
    }

    static func byDay(_ sessions: [Session], now: Date = Date(), calendar: Calendar = .current) -> [(title: String, sessions: [Session])] {
        var days: [(title: String, sessions: [Session])] = []
        for session in sessions {
            let title = if calendar.isDateInToday(session.createdAt) { "Today" } else if calendar.isDateInYesterday(session.createdAt) { "Yesterday" }
                else if let week = calendar.date(byAdding: .day, value: -7, to: now), session.createdAt > week { "Last 7 Days" }
                else { session.createdAt.formatted(.dateTime.month(.wide).year()) }
            if days.last?.title == title { days[days.count - 1].sessions.append(session) } else { days.append((title, [session])) }
        }
        return days
    }

    @ViewBuilder private var nothing: some View {
        if engine.hasReadSessionsFolder {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.wide) {
                    Text("Your meetings will be here").headline()
                    FirstMeetingCard()
                }
                .frame(maxWidth: Space.readingWidth).padding(Space.huge).frame(maxWidth: .infinity)
            }
        } else {
            // Said plainly, because an empty list reads as "you have no recordings",
            // and that is alarming to somebody whose only copies are here.
            ContentUnavailableView { ProgressView() } description: { Text("Opening your recordings. Ones kept in iCloud can take a moment.") }
        }
    }
}

struct MeetingRequests {
    var rename: (Session) -> Void = { _ in }
    var delete: (Session) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var meetingRequests = MeetingRequests()
}

@MainActor
struct MeetingRow: View {
    var session: Session
    var isChosen = false
    var choose: () -> Void = {}
    @State private var isUnder = false
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(session.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
            Text("\(session.createdAt.formatted(date: .omitted, time: .shortened)), \(spokenLength(session.duration))").font(.system(size: 12)).foregroundStyle(Palette.quiet)
            Label(state.text, systemImage: state.symbol).font(.system(size: 11)).foregroundStyle(Palette.quiet).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background {
            if isChosen { GlassLens(radius: 12) } else if isUnder { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.line.opacity(0.06)) }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
        .onHover { isUnder = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton).accessibilityAction(.default, choose)
    }

    private var state: (text: String, symbol: String) {
        if engine.finalisingSessionID == session.id { return ("Finishing the transcript", "ellipsis") }
        if engine.transcription.reprocessingSessionID == session.id, let progress = engine.transcription.reprocessingProgress {
            return ("Writing it down, \(Int(progress * 100))%", "ellipsis")
        }
        switch assistant.stage(of: session.id) {
        case .reading(let fraction, _): return ("Reading, \(Int(fraction * 100))%", "sparkles")
        case .waiting: return ("Next to be read", "clock")
        default: break
        }
        guard let insights = assistant.insights[session.id] else {
            return session.transcript.isEmpty ? ("No transcript", "text.badge.xmark") : ("Not read yet", "circle.dotted")
        }
        let open = insights.insights.filter { $0.state == .open }
        let promises = open.count { $0.kind == .commitment }, decisions = open.count { $0.kind == .decision }
        let parts = [promises > 0 ? "\(promises) \(promises == 1 ? "promise" : "promises")" : nil, decisions > 0 ? "\(decisions) \(decisions == 1 ? "decision" : "decisions")" : nil].compactMap(\.self)
        return (parts.isEmpty ? "Nothing to do" : parts.joined(separator: ", "), "sparkles")
    }
}
