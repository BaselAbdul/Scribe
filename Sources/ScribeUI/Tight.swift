import SwiftUI

extension EnvironmentValues {
    /// Whether there is so little room that a button has to do with its picture.
    @Entry public var isTight = false
}

/// A picture with its name beside it, or only the picture where it is tight. The name is still
/// there for somebody who listens to the screen.
///
/// Decided inside the label, so that what the button has opened stays open while the window is
/// made smaller.
public struct RoomyLabelStyle: LabelStyle {
    @Environment(\.isTight) private var isTight

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        // Symbols differ in height, and the buttons around them would too.
        if isTight { configuration.icon.frame(width: 16, height: 16) } else { Label(configuration).labelStyle(.titleAndIcon) }
    }
}

extension LabelStyle where Self == RoomyLabelStyle {
    public static var roomy: RoomyLabelStyle { RoomyLabelStyle() }
}

/// How the meetings page shares its width between the list and the meeting.
public struct ListAndPage: Equatable, Sendable {
    public var list: CGFloat
    public var isTight: Bool

    public init(width: CGFloat) {
        list = min(288, max(228, (width * 0.36).rounded()))
        // Below this, the names of the buttons over a meeting no longer fit beside each other.
        isTight = width - list < 530
    }
}
