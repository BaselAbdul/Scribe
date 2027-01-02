import AppKit
import CoreSpotlight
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
    @State private var pane: Pane

    /// - Parameter saved: the last choice, so the window reopens where it was left.
    init(startingAt saved: String = Settings.shared.selectedPane) {
        _pane = State(initialValue: Pane(rawValue: saved) ?? .today)
    }

    /// The smallest the window can be made. Every page has to fit into it: see `Scribe --stress --fits`.
    static let smallest = CGSize(width: 860, height: 540)

    /// Only the icons, for somebody who wants the room.
    @AppStorage("sidebarIsNarrow") private var wantsIcons = false
    /// In a small window the icons are shown without being asked for, and the names when they
    /// are. What was chosen for a large window is kept for when it is large again.
    @State private var isSmall = false
    @State private var wantsNames = false
    private var isNarrow: Binding<Bool> {
        Binding(get: { isSmall ? !wantsNames : wantsIcons }, set: { if isSmall { wantsNames = !$0 } else { wantsIcons = $0 } })
    }

    var body: some View {
        HStack(spacing: 0) {
            GlassSidebar(chosen: pane, isNarrow: isNarrow.wrappedValue) { pane = $0 }
                .ignoresSafeArea(.container, edges: .top)
            // Banners are laid out above the pane inside one stack, and the pane takes
            // the rest. A `List` asked for its ideal height answers with every row it
            // has, which once pushed the window's own chrome off the screen, so each
            // pane is given a floor of zero and the stack is pinned to the top.
            VStack(spacing: 0) {
                BannerStack()
                detail.frame(minHeight: 0, maxHeight: .infinity)
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // Should a page ever ask for more than there is, it is cut on its right, and the
        // sidebar stays where it is.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width < 940 } action: { small in
            isSmall = small
            wantsNames = false
        }
        // Behind all of it, so that there is something for the glass to bend.
        .background { Wash(engine.state.isActive ? .listening : .calm) }
        .background { ClearTitlebar() }
        .navigationTitle(pane.title)
        .toolbar {
            SidebarToggle(isNarrow: isNarrow)
            RecorderToolbar(engine: engine)
        }
        .modifier(SoftToolbarEdge())
        .onChange(of: pane) { _, new in
            if engine.settings.selectedPane != new.rawValue { engine.settings.selectedPane = new.rawValue }
        }
        .onChange(of: engine.settings.selectedPane) { _, new in
            // The control channel and the menus choose a pane this way too.
            if let requested = Pane(rawValue: new), requested != pane { pane = requested }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { _ = assistant.openFromSpotlight($0) }
        .onChange(of: engine.state) { old, new in
            // Seeing the words arrive is how somebody knows that it is working.
            if old == .idle, new == .recording, pane == .today || pane == .meetings { pane = .live }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch pane {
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
                Text(text).font(.sized(11)).foregroundStyle(Palette.quiet).lineLimit(2)
                if case .reading(_, let fraction, _) = assistant.thinking.status { ProgressView(value: fraction).controlSize(.small) }
            }
            .padding(.horizontal, Space.medium).padding(.bottom, Space.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var text: String? {
        switch assistant.thinking.status {
        case .reading(let id, _, _): "Reading “\(assistant.session(id)?.title ?? "a meeting")”"
        case .waitingForPower: "Meetings will be read when this Mac is charging."
        case .waitingForMemory: "Meetings will be read when other apps need less memory."
        case .unavailable: "Meetings are waiting. See Settings, Intelligence."
        case .idle, .failed: nil
        }
    }
}

/// On the sidebar's own glass, and so without a piece of glass of its own.
@MainActor
struct SidebarToggle: ToolbarContent {
    @Binding var isNarrow: Bool

    var body: some ToolbarContent {
        if #available(macOS 26, *) { item.sharedBackgroundVisibility(.hidden) } else { item }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(isNarrow ? "Show Names" : "Show Only Icons", systemImage: "sidebar.left") { gently(.snappy(duration: 0.28)) { isNarrow.toggle() } }
                .help(isNarrow ? "Show the names of the pages" : "Show only the icons of the pages")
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
            TrackNoticeBanner()
            LoginItemBanner()
            UpdateBanner()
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
                Text(text).font(.sized(13, weight: .medium)).lineLimit(3).textSelection(.enabled)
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
