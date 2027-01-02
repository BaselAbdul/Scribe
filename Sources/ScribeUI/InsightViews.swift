import ScribeCore
import ScribeInsight
import SwiftUI

/// What the views below can ask for. The Mac and the iPhone each supply their own.
public struct InsightActions {
    public var play: (Evidence) -> Void
    /// The proof being heard now.
    public var isPlaying: (Evidence) -> Bool
    public var setState: (Insight, InsightState) -> Void
    /// Takes a finding out of a fold again. `nil` where that cannot be done.
    public var keep: ((Insight) -> Void)?
    public var copy: (String) -> Void
    /// What is shown to add a reminder for a finding, or `nil` when it is not one to
    /// offer: somebody else's, unclear, or already answered.
    public var reminder: (UUID) -> AnyView?
    /// Why sound cannot be played just now, or `nil`.
    public var silence: String?

    public init(play: @escaping (Evidence) -> Void, isPlaying: @escaping (Evidence) -> Bool, setState: @escaping (Insight, InsightState) -> Void,
                copy: @escaping (String) -> Void, reminder: @escaping (UUID) -> AnyView? = { _ in nil }, silence: String? = nil) {
        self.play = play
        self.isPlaying = isPlaying
        self.setState = setState
        self.copy = copy
        self.reminder = reminder
        self.silence = silence
    }
}

// MARK: - Proof

/// The words something rests on, and a button that plays them.
///
/// Always on show and never behind a number to click. People hardly ever open a
/// citation, and trust an answer more for having one, which is the worst of both.
public struct ProofLine: View {
    var evidence: Evidence
    var actions: InsightActions

    public init(_ evidence: Evidence, actions: InsightActions) {
        self.evidence = evidence
        self.actions = actions
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.small) {
            if evidence.origin == .screen {
                Label("On screen, \(formatDuration(evidence.start))", systemImage: "text.viewfinder")
                    .labelStyle(.titleAndIcon).font(TextSize.strongSmall).monospacedDigit().fixedSize()
            } else {
                Button { actions.play(evidence) } label: {
                    Label(formatDuration(evidence.start), systemImage: actions.isPlaying(evidence) ? "stop.fill" : "play.fill")
                        .labelStyle(.titleAndIcon).font(TextSize.strongSmall).monospacedDigit()
                        .padding(.horizontal, 9).frame(minHeight: 24)
                        .background(Palette.ink.opacity(actions.isPlaying(evidence) ? 0.22 : 0.10), in: Capsule())
                        .contentShape(Capsule().inset(by: -4))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.ink)
                .disabled(actions.silence != nil)
                .help(actions.silence ?? "Hear this moment")
                .accessibilityLabel(actions.isPlaying(evidence) ? "Stop" : "Hear this moment, at \(formatDuration(evidence.start))")
                .fixedSize()
            }
            if let words = evidence.shown {
                ScriptText(words, size: TextSize.smallPoints).foregroundStyle(Palette.quiet).lineLimit(3)
                    .help(evidence.english == nil ? "" : "Translated from \(evidence.language). The transcript has it as it was said.")
                    .accessibilityLabel(evidence.english == nil ? "They said: \(words)" : "They said, translated from \(evidence.language): \(words)")
            } else {
                Text("Said in \(evidence.language). The English is not ready yet.").quiet()
            }
        }
    }
}

// MARK: - One finding

public struct InsightRow: View {
    var row: MeetingPageModel.Row
    var actions: InsightActions

    public init(_ row: MeetingPageModel.Row, actions: InsightActions) {
        self.row = row
        self.actions = actions
    }

    private var insight: Insight { row.insight }
    private var isDone: Bool { insight.state == .done }
    private var isPromise: Bool { insight.kind == .commitment }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
            if isPromise { tick }
            VStack(alignment: .leading, spacing: 6) {
                Text(insight.text)
                    .font(isPromise ? TextSize.strongFinding : TextSize.finding).lineSpacing(3)
                    .strikethrough(isDone).foregroundStyle(isDone ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if isPromise { facts }
                ForEach(insight.history, id: \.at) { change in
                    Label("Changed from \(MeetingPageModel.isolated(change.from)) at \(formatDuration(change.at))", systemImage: "arrow.turn.down.right").quiet()
                }
                if let evidence = insight.evidence.last { ProofLine(evidence, actions: actions) }
                if insight.certainty == .unclear {
                    Label("The words were not clear. Listen before you rely on this.", systemImage: "questionmark.circle")
                        .font(TextSize.small).foregroundStyle(Palette.attention)
                }
                if insight.author != .local && insight.author != .user {
                    Label(insight.author == .claude ? "Found by Claude" : "Found by ChatGPT", systemImage: "arrow.up.forward.app").quiet()
                }
            }
            Spacer(minLength: Space.small)
            if !isDone { ReminderButton(id: insight.id, actions: actions) }
            menu
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .contextMenu { choices }
        .accessibilityElement(children: .contain)
    }

    private var tick: some View {
        Button { actions.setState(insight, isDone ? .open : .done) } label: {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .font(.sized(TextSize.target > 40 ? 24 : 18)).foregroundStyle(isDone ? AnyShapeStyle(Palette.ink) : AnyShapeStyle(Palette.quiet))
                .frame(width: TextSize.target, height: TextSize.target).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isDone ? "Mark as not done" : "Mark as done")
        .accessibilityLabel("\(isDone ? "Done. Mark as not done" : "Mark as done"): \(insight.text)")
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
    }

    private var facts: some View {
        // Beside each other when they fit, under each other when they do not.
        SideBySide { owner; when }
        .font(TextSize.small).foregroundStyle(Palette.quiet)
    }

    @ViewBuilder private var owner: some View {
        // Under "You promised" there is no need to say who.
        if let owner = row.owner, owner != "You" { Label(owner, systemImage: insight.ownerID == nil ? "person.crop.circle.badge.questionmark" : "person.crop.circle") }
    }

    @ViewBuilder private var when: some View {
        if let when = row.when {
            Label(when, systemImage: "calendar").foregroundStyle(isLate ? AnyShapeStyle(Palette.attention) : AnyShapeStyle(Palette.quiet))
        }
    }

    private var isLate: Bool { !isDone && insight.dueDate.map { $0 < Calendar.current.startOfDay(for: Date()) } == true }

    private var menu: some View {
        Menu { choices } label: {
            Image(systemName: "ellipsis").frame(width: TextSize.target, height: TextSize.target).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(Palette.quiet)
        .help("More for: \(insight.text)").accessibilityLabel("More for: \(insight.text)")
    }

    @ViewBuilder private var choices: some View {
        if isPromise {
            Button(isDone ? "Mark as Not Done" : "Mark as Done", systemImage: isDone ? "circle" : "checkmark.circle") { actions.setState(insight, isDone ? .open : .done) }
            Divider()
        }
        Button("Copy", systemImage: "doc.on.doc") { actions.copy(insight.text) }
        Divider()
        if !insight.isProminent, let keep = actions.keep { Button("This Matters", systemImage: "arrow.up.circle") { keep(insight) } }
        Button("This Is Wrong", systemImage: "hand.thumbsdown") { actions.setState(insight, .dismissed(.wrong)) }
        Button("Not Important", systemImage: "minus.circle") { actions.setState(insight, .dismissed(.notImportant)) }
        Button("Already Listed", systemImage: "square.on.square") { actions.setState(insight, .dismissed(.duplicate)) }
    }
}

/// Offers a reminder on the promise it is about, so the same promise is never listed
/// twice.
struct ReminderButton: View {
    var id: UUID
    var actions: InsightActions
    @State private var isOpen = false

    var body: some View {
        if let form = actions.reminder(id) {
            Button("Add Reminder…", systemImage: "bell") { isOpen = true }
                .labelStyle(.roomy).controlSize(.small).buttonStyle(.bordered).fixedSize().help("Add a reminder for this")
                .popover(isPresented: $isOpen, arrowEdge: .bottom) { form }
        }
    }
}

// MARK: - A group of findings

public struct InsightSection: View {
    var section: MeetingPageModel.Section
    var actions: InsightActions
    @State private var isOpen = false

    public init(_ section: MeetingPageModel.Section, actions: InsightActions) {
        self.section = section
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Label(section.title, systemImage: section.symbol).sectionTitle()
                Text("\(section.rows.count)").quiet().monospacedDigit()
            }
            .padding(.bottom, 4)
            let rows = isOpen ? section.rows : Array(section.rows.prefix(section.shown))
            ForEach(rows) { row in
                InsightRow(row, actions: actions)
                if row.id != rows.last?.id { Divider().opacity(0.6) }
            }
            if let title = section.foldedTitle {
                Button(isOpen ? "Show Fewer" : title) { isOpen.toggle() }
                    .buttonStyle(.textLink).font(TextSize.strongSmall).frame(minHeight: 28)
            }
        }
        .card()
    }
}

/// Findings that were put aside, closed until somebody wants them.
public struct FoldedSection: View {
    var section: MeetingPageModel.Section
    var actions: InsightActions
    @State private var isOpen = false

    public init(_ section: MeetingPageModel.Section, actions: InsightActions) {
        self.section = section
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Label(section.title, systemImage: section.symbol).sectionTitle()
                    Text("\(section.rows.count)").quiet().monospacedDigit()
                    Spacer()
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down").foregroundStyle(Palette.quiet).accessibilityHidden(true)
                }
                .frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("\(section.title), \(section.rows.count)").accessibilityValue(isOpen ? "open" : "closed")
            if isOpen {
                ForEach(section.rows) { row in
                    Divider().opacity(0.6)
                    InsightRow(row, actions: actions)
                }
            }
        }
        .card()
    }
}

// MARK: - What it was about

/// The parts of a meeting, each a place to jump to.
public struct OutlineCard: View {
    var parts: [Outline.Part]
    var jump: ((TimeInterval) -> Void)?

    public init(_ parts: [Outline.Part], jump: ((TimeInterval) -> Void)? = nil) {
        self.parts = parts
        self.jump = jump
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("What it was about", systemImage: "list.bullet.indent").sectionTitle().padding(.bottom, 4)
            ForEach(parts) { part in
                if let jump {
                    Button { jump(part.start) } label: { line(part).contentShape(Rectangle()) }.buttonStyle(.plain).help("Read from here")
                } else { line(part) }
                if part.id != parts.last?.id { Divider().opacity(0.4) }
            }
        }
        .card(isUnderstood: true)
    }

    private func line(_ part: Outline.Part) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
            Text(formatDuration(part.start)).font(TextSize.small).monospacedDigit().foregroundStyle(Palette.quiet).frame(minWidth: 44, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(part.title).font(TextSize.strongFinding)
                if !part.isChat, !part.gist.isEmpty { Text(part.gist).font(TextSize.small).foregroundStyle(Palette.quiet).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .opacity(part.isChat ? 0.55 : 1)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The brief

public struct BriefCard: View {
    var lines: [BriefLine]
    var note: String
    var coverage: [CoverageSpan]
    var jump: ((TimeInterval) -> Void)?

    public init(lines: [BriefLine], note: String, coverage: [CoverageSpan], jump: ((TimeInterval) -> Void)? = nil) {
        self.lines = lines
        self.note = note
        self.coverage = coverage
        self.jump = jump
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            Label("In short", systemImage: "sparkles").sectionTitle()
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text).font(TextSize.brief).lineSpacing(6).fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            if !coverage.isEmpty { CoverageStrip(coverage, jump: jump) }
            Text(note).quiet()
        }
        .card(isUnderstood: true, padding: Space.wide)
    }
}

/// Every minute of a meeting and what became of it.
///
/// The five states differ in height and pattern as well as colour, so that it can be
/// read without seeing colour at all.
public struct CoverageStrip: View {
    var spans: [CoverageSpan]
    var jump: ((TimeInterval) -> Void)?
    @State private var showsLegend = false

    public init(_ spans: [CoverageSpan], jump: ((TimeInterval) -> Void)? = nil) {
        self.spans = spans
        self.jump = jump
    }

    private var total: TimeInterval { max(1, spans.last?.end ?? 1) }

    public var summary: String {
        let sum = spans.reduce(into: [CoverageSpan.Status: TimeInterval]()) { $0[$1.status, default: 0] += $1.end - $1.start }
        let lost = (sum[.unclear] ?? 0) + (sum[.notAnalysed] ?? 0), whole = Int((total / 60).rounded(.up))
        let of = whole == 1 ? "1 minute" : "\(whole) minutes"
        return lost < 1 ? "All \(of) accounted for" : "\(max(0, min(whole - 1, Int(((total - lost) / 60).rounded())))) of \(of) accounted for"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { space in
                HStack(alignment: .bottom, spacing: 1) {
                    ForEach(Array(spans.enumerated()), id: \.offset) { _, span in
                        let width = max(1.5, (space.size.width - CGFloat(spans.count - 1)) * (span.end - span.start) / total)
                        Button { jump?(span.start) } label: { bar(span.status).frame(width: width, height: 18, alignment: .bottom).contentShape(Rectangle()) }
                            .buttonStyle(.plain).allowsHitTesting(jump != nil)
                            .help("\(formatDuration(span.start)) to \(formatDuration(span.end)): \(Self.name(span.status))")
                            .accessibilityLabel("\(formatDuration(span.start)) to \(formatDuration(span.end)), \(Self.name(span.status))")
                    }
                }
            }
            .frame(height: 18)
            HStack {
                Text(summary).quiet()
                Spacer()
                Button(showsLegend ? "Hide Key" : "What Is This?") { showsLegend.toggle() }
                    .buttonStyle(.textLink).font(TextSize.small).frame(minHeight: 24)
            }
            if showsLegend {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(CoverageSpan.Status.allCases, id: \.self) { status in
                        HStack(spacing: Space.small) {
                            bar(status).frame(width: 18, height: 14, alignment: .bottom)
                            Text(Self.explanation(status)).quiet()
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func bar(_ status: CoverageSpan.Status) -> some View {
        let shape = RoundedRectangle(cornerRadius: 1.5)
        switch status {
        case .used: shape.fill(LinearGradient(colors: [Palette.slate, Palette.ink], startPoint: .top, endPoint: .bottom)).frame(height: 14)
        case .smallTalk: shape.fill(Palette.silver).frame(height: 7)
        case .noSpeech: shape.fill(Palette.silver.opacity(0.7)).frame(height: 2)
        case .unclear: shape.fill(Palette.ink.opacity(0.10)).frame(height: 14).overlay { shape.strokeBorder(Palette.ink, style: StrokeStyle(lineWidth: 1, dash: [2, 1.5])) }
        case .notAnalysed: shape.strokeBorder(Palette.ink, lineWidth: 1).frame(height: 14)
        }
    }

    static func name(_ status: CoverageSpan.Status) -> String {
        switch status {
        case .used: "understood"
        case .smallTalk: "small talk"
        case .noSpeech: "nobody speaking"
        case .unclear: "not clear"
        case .notAnalysed: "not read"
        }
    }

    static func explanation(_ status: CoverageSpan.Status) -> String {
        switch status {
        case .used: "Understood. It is in this summary, or about something that is."
        case .smallTalk: "Small talk, left out."
        case .noSpeech: "Nobody was speaking."
        case .unclear: "Speech that was not clear enough to rely on. Click to hear it."
        case .notAnalysed: "Not read. Something here may be missing from the summary."
        }
    }
}

// MARK: - Promises

public struct PromiseRow: View {
    var promise: Promise
    var actions: InsightActions
    var setDone: (Bool) -> Void
    var open: (Promise.Proof) -> Void

    public init(_ promise: Promise, actions: InsightActions, setDone: @escaping (Bool) -> Void, open: @escaping (Promise.Proof) -> Void) {
        self.promise = promise
        self.actions = actions
        self.setDone = setDone
        self.open = open
    }

    private var isDone: Bool { promise.status == .done }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
            Button { setDone(!isDone) } label: {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle").font(.sized(TextSize.target > 40 ? 24 : 18))
                    .foregroundStyle(isDone ? AnyShapeStyle(Palette.ink) : AnyShapeStyle(Palette.quiet)).frame(width: TextSize.target, height: TextSize.target).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(isDone ? "Mark as not done" : "Mark as done").accessibilityLabel("\(isDone ? "Done. Mark as not done" : "Mark as done"): \(promise.text)")
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 6) {
                Text(promise.text).font(TextSize.strongFinding).lineSpacing(3).strikethrough(isDone)
                    .foregroundStyle(isDone ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
                SideBySide { facts }
                .font(TextSize.small).foregroundStyle(Palette.quiet)
                if let proof = promise.proofs.first { ProofLine(proof.evidence, actions: actions) }
                if let done = promise.maybeDone, !isDone {
                    HStack(spacing: Space.small) {
                        Text("Sounds done\(done.shown.map { ": \(MeetingPageModel.isolated($0))" } ?? "")").quiet().lineLimit(2)
                        Button("Mark as Done") { setDone(true) }.controlSize(.small)
                    }
                }
            }
            Spacer(minLength: 0)
            if !isDone, let proof = promise.proofs.first { ReminderButton(id: proof.insightID, actions: actions) }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var facts: some View {
        if !promise.isMine { Label(promise.owner, systemImage: "person.crop.circle") }
        Label(Self.when(promise), systemImage: "calendar").foregroundStyle(Self.isLate(promise) ? AnyShapeStyle(Palette.attention) : AnyShapeStyle(Palette.quiet))
        if let proof = promise.proofs.first {
            Button { open(proof) } label: {
                Label("\(proof.title), \(proof.date.formatted(.dateTime.day().month()))\(promise.proofs.count > 1 ? " and \(promise.proofs.count - 1) more" : "")", systemImage: "rectangle.stack").lineLimit(1)
            }
            .buttonStyle(.textLink).help("Open this meeting")
        }
        if promise.status == .moved { Label("Moved", systemImage: "arrow.turn.down.right") }
        if promise.status == .quiet { Label("Not mentioned lately", systemImage: "moon.zzz") }
    }

    static func isLate(_ promise: Promise) -> Bool {
        promise.isOpen && promise.dueDate.map { $0 < Calendar.current.startOfDay(for: Date()) } == true
    }

    /// Said in words, so that late does not depend on noticing a colour.
    static func when(_ promise: Promise, now: Date = Date()) -> String {
        guard promise.isOpen, let due = promise.dueDate else { return MeetingPageModel.when(promise.dueDate, phrase: promise.duePhrase) }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: due).day ?? 0
        return switch days {
        case ..<(-1): "\(-days) days late"
        case -1: "1 day late"
        case 0: "Today"
        case 1: "Tomorrow"
        default: MeetingPageModel.when(due, phrase: promise.duePhrase)
        }
    }
}
