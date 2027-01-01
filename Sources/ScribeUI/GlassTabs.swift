#if os(macOS)
import AppKit
import SwiftUI

/// How a row of tabs makes itself fit.
public struct TabPlan: Equatable, Sendable {
    public enum Look: Sendable {
        /// Every name under its picture, on one line.
        case names
        /// The same, with the long names on two lines.
        case stacked
        /// Pictures, and the name of the chosen one beside it.
        case icons
    }

    public static let gap: CGFloat = 2, inset: CGFloat = 6

    public var look: Look
    public var cells: [CGFloat]

    public init(names: [CGFloat], stacked: [CGFloat], chosen: Int, chosenName: CGFloat, width: CGFloat) {
        let room = width - 2 * Self.inset - Self.gap * CGFloat(max(0, names.count - 1))
        /// The names with the same air on both sides of each, or nothing when they do not fit.
        func airy(_ names: [CGFloat]) -> [CGFloat]? {
            let least = names.map { max(44, $0 + 10) }, left = room - least.reduce(0, +)
            guard left >= 0, !names.isEmpty else { return nil }
            let more = min(14, (left / CGFloat(names.count)).rounded(.down))
            return least.map { $0 + more }
        }
        if let cells = airy(names) { self.look = .names; self.cells = cells } else if let cells = airy(stacked) { self.look = .stacked; self.cells = cells } else {
            look = .icons
            let wide = chosenName + 48, others = CGFloat(max(1, names.count - 1))
            let each = min(44, max(26, ((room - wide) / others).rounded(.down)))
            cells = names.indices.map { $0 == chosen ? wide : each }
        }
    }

    public var total: CGFloat { cells.reduce(0, +) + Self.gap * CGFloat(max(0, cells.count - 1)) + 2 * Self.inset }

    /// Where a tab begins, from the first one.
    public func start(of index: Int) -> CGFloat { cells.prefix(index).reduce(0, +) + Self.gap * CGFloat(index) }

    public var height: CGFloat { switch look { case .names: 46; case .stacked: 60; case .icons: 36 } }
}

public struct GlassTab<ID: Hashable>: Identifiable {
    public var id: ID
    var title: String
    var symbol: String

    public init(_ id: ID, title: String, symbol: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
    }
}

/// The sidebar, lying down: a row of pages on a floating pane of clear glass, with a lens that
/// glides to the chosen one.
public struct GlassTabs<ID: Hashable>: View {
    var tabs: [GlassTab<ID>]
    var chosen: ID
    var choose: (ID) -> Void
    private let names: [CGFloat], stacked: [CGFloat]
    @State private var under: ID?
    @FocusState private var hasKeys: Bool
    @Environment(\.accessibilityReduceMotion) private var isStill

    public init(_ tabs: [GlassTab<ID>], chosen: ID, choose: @escaping (ID) -> Void) {
        self.tabs = tabs
        self.chosen = chosen
        self.choose = choose
        names = tabs.map { Self.width($0.title, 11) }
        stacked = tabs.map { tab in tab.title.split(separator: " ").map { Self.width(String($0), 11) }.max() ?? 0 }
    }

    private static func width(_ text: String, _ size: CGFloat) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)]).width.rounded(.up)
    }

    private var index: Int { tabs.firstIndex { $0.id == chosen } ?? 0 }

    public var body: some View {
        // The width decides, and it is only known here.
        GeometryReader { space in
            let index = index, plan = TabPlan(names: names, stacked: stacked, chosen: index, chosenName: tabs.isEmpty ? 0 : Self.width(tabs[index].title, 13), width: space.size.width)
            HStack(spacing: TabPlan.gap) {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { place, tab in cell(tab, plan).frame(width: plan.cells[place], height: plan.height) }
            }
            .background(alignment: .leading) {
                // Only the lens moves, as in the sidebar.
                GlassLens(radius: 14).frame(width: plan.cells.isEmpty ? 0 : plan.cells[index], height: plan.height).offset(x: plan.start(of: index))
                    .animation(isStill ? nil : .snappy(duration: 0.26, extraBounce: 0.06), value: chosen)
            }
            .padding(TabPlan.inset)
            .floatingPane(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .focusable().focusEffectDisabled().focused($hasKeys)
            .onMoveCommand { way in
                let next = index + (way == .right ? 1 : way == .left ? -1 : 0)
                if next != index, tabs.indices.contains(next) { choose(tabs[next].id) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(height: 60 + 2 * TabPlan.inset)
        .accessibilityElement(children: .contain).accessibilityLabel("Settings pages")
    }

    private func cell(_ tab: GlassTab<ID>, _ plan: TabPlan) -> some View {
        let isChosen = tab.id == chosen
        return Button { choose(tab.id); hasKeys = true } label: {
            Group {
                if plan.look == .icons {
                    HStack(spacing: 7) {
                        Image(systemName: tab.symbol).font(.system(size: 15, weight: isChosen ? .semibold : .medium)).frame(width: 22)
                        if isChosen { Text(tab.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize() }
                    }
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbol).font(.system(size: 15, weight: isChosen ? .semibold : .medium)).frame(height: 20)
                        Text(plan.look == .stacked ? tab.title.replacingOccurrences(of: " ", with: "\n") : tab.title)
                            .font(.system(size: 11, weight: isChosen ? .semibold : .medium)).multilineTextAlignment(.center).lineSpacing(-1).fixedSize()
                        if plan.look == .stacked { Spacer(minLength: 0) }
                    }
                    .padding(.top, plan.look == .stacked ? 6 : 0)
                }
            }
            .foregroundStyle(isChosen || under == tab.id ? Palette.ink : Palette.quiet)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if under == tab.id, !isChosen { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.line.opacity(0.07)) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.atOnce { choose(tab.id) })
        .onHover { isUnder in if isUnder { under = tab.id } else if under == tab.id { under = nil } }
        .help(plan.look == .icons && !isChosen ? tab.title : "")
        .accessibilityLabel(tab.title).accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// Answers when it is pressed, as a list does, and not when it is let go.
public struct AtOnceButtonStyle: ButtonStyle {
    var action: () -> Void

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, isPressed in if isPressed { action() } }
    }
}

extension ButtonStyle where Self == AtOnceButtonStyle {
    public static func atOnce(_ action: @escaping () -> Void) -> AtOnceButtonStyle { AtOnceButtonStyle(action: action) }
}
#endif
