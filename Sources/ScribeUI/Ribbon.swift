import SwiftUI

/// The S of the logo, in its three folds.
///
/// In a file of its own because the Watch and the widgets, which do not have the rest of this
/// library, draw the very same one.
public struct RibbonFold: Shape {
    public enum Part: CaseIterable, Sendable { case top, middle, bottom }
    var part: Part

    public init(_ part: Part) { self.part = part }

    public func path(in box: CGRect) -> Path {
        // Drawn over the logo, in thousandths of its height, and moved to where it is
        // wanted.
        let scale = min(box.width / 326, box.height / 628), left = box.midX - 163 * scale, top = box.midY - 314 * scale
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: left + (x - 326) * scale, y: top + (y - 195) * scale) }
        return Path { path in
            switch part {
            case .top:
                path.move(to: at(652, 195))
                path.addLine(to: at(478, 262))
                path.addCurve(to: at(385, 345), control1: at(420, 285), control2: at(388, 310))
                path.addCurve(to: at(458, 430), control1: at(385, 382), control2: at(420, 408))
                path.addCurve(to: at(560, 386), control1: at(490, 410), control2: at(525, 398))
                path.addCurve(to: at(652, 280), control1: at(625, 362), control2: at(652, 335))
            case .middle:
                path.move(to: at(388, 318))
                path.addCurve(to: at(485, 590), control1: at(300, 400), control2: at(330, 520))
                path.addLine(to: at(556, 628))
                path.addCurve(to: at(580, 722), control1: at(610, 655), control2: at(612, 700))
                path.addCurve(to: at(560, 487), control1: at(672, 675), control2: at(668, 548))
                path.addLine(to: at(458, 430))
                path.addCurve(to: at(388, 318), control1: at(400, 398), control2: at(372, 362))
            case .bottom:
                path.move(to: at(485, 590))
                path.addCurve(to: at(326, 735), control1: at(380, 635), control2: at(326, 660))
                path.addLine(to: at(326, 823))
                path.addLine(to: at(545, 738))
                path.addCurve(to: at(556, 628), control1: at(618, 708), control2: at(612, 655))
            }
            path.closeSubpath()
        }
    }
}

/// The ribbon as it is in the logo: satin, lit from the upper right.
public struct Ribbon: View {
    @Environment(\.colorScheme) private var scheme

    public init() {}

    public var body: some View {
        let dark = Color(red: 22 / 255, green: 22 / 255, blue: 29 / 255), slate = Color(red: 0.33, green: 0.34, blue: 0.41), pale = Color(red: 0.72, green: 0.725, blue: 0.735)
        let isDark = scheme == .dark
        ZStack {
            RibbonFold(.bottom).fill(LinearGradient(colors: isDark ? [pale, slate] : [dark, pale], startPoint: .topTrailing, endPoint: .bottomLeading))
            RibbonFold(.top).fill(LinearGradient(colors: isDark ? [.white, slate] : [slate, dark], startPoint: .topTrailing, endPoint: .bottomLeading))
            RibbonFold(.middle).fill(LinearGradient(colors: isDark ? [slate, pale, .white] : [pale, slate, dark, slate, pale], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .accessibilityHidden(true)
    }
}
