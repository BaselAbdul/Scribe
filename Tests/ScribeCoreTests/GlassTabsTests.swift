import Foundation
import ScribeUI
import Testing

/// A row of tabs was given up once, because the names were cut to stubs. This is what keeps
/// that from coming back.
@Suite("Glass tabs")
struct GlassTabsTests {
    private let names: [CGFloat] = [64, 31, 56, 92, 94, 38, 73, 61, 49, 43, 66]
    private let stacked: [CGFloat] = [64, 31, 56, 46, 50, 38, 73, 61, 49, 43, 66]

    private func plan(_ width: CGFloat, chosen: Int = 0) -> TabPlan { TabPlan(names: names, stacked: stacked, chosen: chosen, chosenName: names[chosen] * 1.15, width: width) }

    @Test("Names stand on one line where there is room, then on two, and then only the chosen one is named")
    func gives() {
        #expect(plan(1_000).look == .names)
        #expect(plan(754).look == .stacked)
        #expect(plan(600).look == .icons)
    }

    @Test("No name is ever cut, and the row is never wider than its place", arguments: Array(stride(from: CGFloat(560), through: 1_600, by: 7)))
    func neverCut(width: CGFloat) {
        for chosen in names.indices {
            let plan = plan(width, chosen: chosen)
            #expect(plan.total <= width)
            switch plan.look {
            case .names: for (cell, name) in zip(plan.cells, names) { #expect(cell >= name + 8) }
            case .stacked: for (cell, name) in zip(plan.cells, stacked) { #expect(cell >= name + 8) }
            case .icons: #expect(plan.cells[chosen] >= names[chosen] * 1.15 + 30)
            }
        }
    }

    @Test("The lens lies exactly over the chosen tab")
    func lens() {
        let plan = plan(754, chosen: 3)
        #expect(plan.start(of: 0) == 0)
        #expect(plan.start(of: 3) == plan.cells[0] + plan.cells[1] + plan.cells[2] + 3 * TabPlan.gap)
        #expect(plan.start(of: 10) + plan.cells[10] + 2 * TabPlan.inset == plan.total)
    }
}

@Suite("The list and the meeting share the window")
struct ListAndPageTests {
    @Test("There is always room for a meeting beside the list", arguments: [638, 774, 718, 854, 1_018, 1_400] as [CGFloat])
    func shares(width: CGFloat) {
        let share = ListAndPage(width: width)
        #expect(share.list >= 228 && share.list <= 288)
        #expect(width - share.list >= 400)
        #expect(share.isTight == (width - share.list < 530))
    }
}
