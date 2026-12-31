import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

@MainActor
struct MainWindowView: View {

    enum Pane: String, Hashable, Identifiable, CaseIterable {
        case today, meetings, promises, ask, live, settings

        var id: String { rawValue }

        var title: String {
            switch self {
            case .today: "Today"
            case .meetings: "Meetings"
            case .promises: "Promises"
            case .ask: "Ask"
            case .live: "Live"
            case .settings: "Settings"
            }
        }

        var systemImage: String {
            switch self {
            case .today: "sun.max"
            case .meetings: "rectangle.stack"
            case .promises: "checklist"
            case .ask: "questionmark.bubble"
            case .live: "waveform"
            case .settings: "gearshape"
            }
        }
    }

    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var pane: Pane?

    /// - Parameter saved: the last choice, so the window reopens where it was left.
    init(startingAt saved: String = Settings.shared.selectedPane) {
        _pane = State(initialValue: Pane(rawValue: saved) ?? .today)
    }

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 176, ideal: 196, max: 240)
        } detail: {
            // Banners are laid out above the pane inside one stack, and the pane takes
            // the rest. A `List` asked for its ideal height answers with every row it
            // has, which once pushed the window's own chrome off the screen, so each
            // pane is given a floor of zero and the stack is pinned to the top.
            VStack(spacing: 0) {
                BannerStack()
                detail.frame(minHeight: 0, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background { Wash(engine.state.isActive ? .listening : .calm) }
            .background { ClearTitlebar() }
            .navigationTitle(pane?.title ?? "Scribe")
            .toolbar { RecorderToolbar(engine: engine) }
            .modifier(SoftToolbarEdge())
        }
        .onChange(of: pane) { _, new in
            if let new { engine.settings.selectedPane = new.rawValue }
        }
        .onChange(of: engine.settings.selectedPane) { _, new in
            // The control channel and the menus choose a pane this way too.
            if let requested = Pane(rawValue: new), requested != pane { pane = requested }
        }
        .onChange(of: engine.state) { old, new in
            // Seeing the words arrive is how somebody knows that it is working.
            if old == .idle, new == .recording, pane == .today || pane == .meetings { pane = .live }
        }
    }

    // Rows are tagged rather than linked. `NavigationLink` inside a selectable list
    // has nothing to navigate to here, and once drew an empty sidebar.
    private var sidebar: some View {
        List(selection: $pane) {
            Section {
                row(.today).badge(due)
                row(.meetings)
                row(.promises)
                row(.ask)
            }
            Section {
                Label { Text("Live") } icon: {
                    Image(systemName: "waveform").foregroundStyle(engine.state.isActive || pane == .live ? Palette.ink : Palette.quiet).symbolEffect(.variableColor.iterative, isActive: engine.state == .recording)
                }
                .badge(engine.state.isActive ? Text("On") : nil)
                .tag(Pane.live)
                row(.settings)
            }
        }
        // The same ground as the page, and not the system's own grey beside it.
        .scrollContentBackground(.hidden)
        .background(Palette.ground.opacity(0.75))
        .safeAreaInset(edge: .bottom) { ThinkingStatus() }
    }

    /// The picture is given its own ink. A sidebar otherwise takes the Mac's accent colour,
    /// whatever the window is tinted.
    private func row(_ pane: Pane) -> some View {
        Label { Text(pane.title) } icon: { Image(systemName: pane.systemImage).foregroundStyle(self.pane == pane ? Palette.ink : Palette.quiet) }.tag(pane)
    }

    private var due: Int {
        let today = TodayModel.make(promises: assistant.promises, hasInsights: true, unread: 0)
        return today.overdue.count + today.dueToday.count
    }

    @ViewBuilder
    private var detail: some View {
        switch pane ?? .today {
        case .today: TodayPane()
        case .meetings: MeetingsPane()
        case .promises: PromisesPane()
        case .ask: AskPane()
        case .live: TranscriptPane()
        case .settings: SettingsView(presentation: .embedded).toggleStyle(.ink).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// Without this, a pane that does not begin with something that scrolls gets a white
/// band across its top where the light should come through.
private struct ClearTitlebar: NSViewRepresentable {
    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titlebarAppearsTransparent = true
            window?.titlebarSeparatorStyle = .none
        }
    }
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.window?.titlebarAppearsTransparent = true }
}

/// Lets the page fade out under the toolbar instead of stopping at a line.
private struct SoftToolbarEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { 
            // Every page has its own headline, and a title in the bar would only say
            // it twice and put a hard edge under itself.
            content.toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar).scrollEdgeEffectStyle(.soft, for: .top)
        } else { content }
    }
}

/// What is being read just now, at the foot of the sidebar where it bothers nobody.
@MainActor
struct ThinkingStatus: View {
    @Environment(Assistant.self) private var assistant

    var body: some View {
        if let text {
            VStack(alignment: .leading, spacing: 4) {
                Text(text).font(.system(size: 11)).foregroundStyle(Palette.quiet).lineLimit(2)
                if case .reading(_, let fraction, _) = assistant.thinking.status { ProgressView(value: fraction).controlSize(.small) }
            }
            .padding(.horizontal, Space.large).padding(.bottom, Space.medium)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var text: String? {
        switch assistant.thinking.status {
        case .reading(let id, _, _): "Reading “\(assistant.session(id)?.title ?? "a meeting")”"
        case .waitingForPower: "Meetings will be read when this Mac is charging."
        case .unavailable: "Meetings are waiting. See Settings, Intelligence."
        case .idle, .failed: nil
        }
    }
}

/// Everything that may need saying at the top of the window, worst first.
@MainActor
struct BannerStack: View {
    var body: some View {
        VStack(spacing: Space.small) {
            RecoveryBanner()
            ProblemBanner()
            MeetingOfferBanner()
            MeetingEndBanner()
            FinalisingBanner()
            BulkTranscriptionBanner()
            DeepTranscriptBanner()
            UndoBanner()
        }
    }
}

/// Undo, where the eye already is. It stays until it is used or put away, because a
/// message that leaves on a timer leaves before some people have read it.
@MainActor
struct UndoBanner: View {
    @Environment(Assistant.self) private var assistant

    var body: some View {
        if let undo = assistant.undo {
            Banner(symbol: "arrow.uturn.backward.circle", text: undo.label) {
                Button("Undo") { undo.action() }.keyboardShortcut("z", modifiers: .command)
                Button("Dismiss") { assistant.dismissUndo() }
            }
        }
    }
}

/// One line that says something, with what can be done about it.
struct Banner<Buttons: View>: View {
    var symbol: String
    var tint: Color = Palette.ink
    var text: String
    var detail: String?
    /// How far something has got. Shown in place of the picture.
    var progress: Double?
    @ViewBuilder var buttons: Buttons

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
            if let progress { ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 } } else {
                Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.system(size: 13, weight: .medium)).lineLimit(3).textSelection(.enabled)
                if let detail { Text(detail).quiet().lineLimit(4) }
            }
            Spacer(minLength: Space.medium)
            HStack(spacing: Space.small) { buttons }.controlSize(.regular)
        }
        .padding(.horizontal, Space.large).padding(.vertical, 10)
        .background(Palette.page.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { GlassRim(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
        .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
        .padding(.horizontal, Space.large).padding(.top, Space.small)
        .accessibilityElement(children: .contain)
    }
}
