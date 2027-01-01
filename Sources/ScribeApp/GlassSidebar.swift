import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// The pages, on a pane of glass that floats over the ribbon.
///
/// Buttons and not a `List`. A list shows what is chosen in the Mac's accent colour as soon as
/// it has the keyboard, and it dropped the one row whose number was put on after its tag: for
/// three versions nobody could click Today.
@MainActor
struct GlassSidebar: View {
    typealias Pane = MainWindowView.Pane

    var chosen: Pane
    var isNarrow: Bool
    var choose: (Pane) -> Void
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @Environment(\.accessibilityReduceMotion) private var isStill

    static let wide: CGFloat = 212, narrow: CGFloat = 76, gap: CGFloat = 10

    /// Made from all of them, so that a new page cannot be left out.
    private static let shelves = [Pane.allCases.filter { $0 != .live && $0 != .settings }, Pane.allCases.filter { $0 == .live || $0 == .settings }]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Self.shelfGap) {
                ForEach(Self.shelves, id: \.self) { shelf in
                    VStack(spacing: Self.rowGap) { ForEach(shelf) { row($0) } }
                }
            }
            // One lens, which glides to what is chosen. Nothing else moves: letters that
            // change their weight slowly are drawn again for every frame, and the window
            // waits for each of them.
            .background(alignment: .top) {
                GlassLens().frame(height: Self.rowHeight).offset(y: Self.place(of: chosen))
                    .animation(isStill ? nil : .snappy(duration: 0.26, extraBounce: 0.06), value: chosen)
            }
            Spacer(minLength: 0)
            if !isNarrow { ThinkingStatus() }
        }
        // The window's own buttons are on this pane, above the first row.
        .padding(.top, 56).padding(.horizontal, 9).padding(.bottom, 9)
        .frame(width: isNarrow ? Self.narrow : Self.wide, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .floatingPane(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding([.leading, .vertical], Self.gap)
        .accessibilityElement(children: .contain).accessibilityLabel("Pages")
    }

    static let rowHeight: CGFloat = 40, rowGap: CGFloat = 3, shelfGap: CGFloat = Space.large

    /// How far down a page's row is.
    static func place(of pane: Pane) -> CGFloat {
        var y: CGFloat = 0
        for shelf in shelves {
            if let index = shelf.firstIndex(of: pane) { return y + CGFloat(index) * (rowHeight + rowGap) }
            y += CGFloat(shelf.count) * (rowHeight + rowGap) - rowGap + shelfGap
        }
        return 0
    }

    private func row(_ pane: Pane) -> some View {
        SidebarRow(pane: pane, isChosen: pane == chosen, isNarrow: isNarrow, mark: mark(pane), isListening: pane == .live && engine.state == .recording) { choose(pane) }
    }

    private func mark(_ pane: Pane) -> String? {
        switch pane {
        case .today: due > 0 ? "\(due)" : nil
        case .live: engine.state.isActive ? "On" : nil
        default: nil
        }
    }

    private var due: Int {
        let today = TodayModel.make(promises: assistant.promises, hasInsights: true, unread: 0)
        return today.overdue.count + today.dueToday.count
    }
}

private struct SidebarRow: View {
    var pane: MainWindowView.Pane
    var isChosen: Bool
    var isNarrow: Bool
    var mark: String?
    var isListening: Bool
    var choose: () -> Void
    @State private var isUnder = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 11) {
                Image(systemName: pane.systemImage).font(.system(size: isNarrow ? 18 : 15, weight: isChosen ? .semibold : .medium)).frame(width: 24)
                    .symbolEffect(.variableColor.iterative, isActive: isListening)
                    .overlay(alignment: .topTrailing) { if isNarrow, mark != nil { Circle().fill(Palette.ink).frame(width: 7, height: 7).offset(x: 4, y: -3) } }
                if !isNarrow {
                    Text(pane.title).font(.system(size: 14, weight: isChosen ? .semibold : .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let mark {
                        Text(mark).font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(Palette.paper)
                            .padding(.horizontal, 7).frame(minWidth: 20, minHeight: 19)
                            .background(LinearGradient(colors: [Palette.slate, Palette.ink], startPoint: .top, endPoint: .bottom), in: Capsule())
                    }
                }
            }
            .foregroundStyle(isChosen || isUnder ? Palette.ink : Palette.quiet)
            .padding(.horizontal, isNarrow ? 0 : 12).frame(maxWidth: .infinity, alignment: isNarrow ? .center : .leading).frame(height: GlassSidebar.rowHeight)
            .background {
                if isUnder, !isChosen { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Palette.line.opacity(0.07)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(OnPress(action: choose))
        .onHover { isUnder = $0 }
        .help(isNarrow ? pane.title : "")
        .accessibilityLabel(pane.title).accessibilityValue(mark ?? "").accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    /// Answers when it is pressed, as a list does, and not when it is let go.
    private struct OnPress: ButtonStyle {
        var action: () -> Void
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onChange(of: configuration.isPressed) { _, isPressed in if isPressed { action() } }
        }
    }
}
