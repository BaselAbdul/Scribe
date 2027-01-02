import Foundation
import Observation
import SwiftUI

/// How large the words are on the Mac, where the system has no text size of its own for apps.
/// The phone follows what the user chose in its settings, and this stays at one there.
@Observable
public final class TextScale: @unchecked Sendable {
    public static let shared = TextScale()
    public static let steps: [CGFloat] = [0.9, 1, 1.15, 1.3, 1.5]
    private static let key = "textScale"
    @ObservationIgnored private let defaults: UserDefaults

    /// Every view that asks for a size is drawn again when this changes.
    public private(set) var factor: CGFloat

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        #if os(macOS)
        let saved = defaults.object(forKey: Self.key) as? Double ?? 1
        factor = Self.steps.min { abs($0 - saved) < abs($1 - saved) } ?? 1
        #else
        factor = 1
        #endif
    }

    private var index: Int { Self.steps.firstIndex(of: factor) ?? 1 }
    public var canGrow: Bool { index < Self.steps.count - 1 }
    public var canShrink: Bool { index > 0 }
    public func grow() { if canGrow { choose(Self.steps[index + 1]) } }
    public func shrink() { if canShrink { choose(Self.steps[index - 1]) } }
    public func reset() { choose(1) }
    /// For pictures of the app, which must not change what the user chose.
    public func pretend(_ size: CGFloat) { factor = size }

    private func choose(_ size: CGFloat) {
        factor = size
        defaults.set(Double(size), forKey: Self.key)
    }
}

extension Font {
    /// The system's letters in the size that was chosen.
    public static func sized(_ points: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: TextSize.points(points), weight: weight, design: design)
    }

    public static func sized(_ style: Font.TextStyle) -> Font {
        #if os(macOS)
        switch style {
        case .largeTitle: .sized(26)
        case .title: .sized(22)
        case .title2: .sized(17)
        case .title3: .sized(15)
        case .headline: .sized(13, weight: .semibold)
        case .callout: .sized(12)
        case .subheadline: .sized(11)
        // Ten points, which is what the system gives for these, is hard to read.
        case .footnote, .caption, .caption2: .sized(11)
        default: .sized(13)
        }
        #else
        .system(style)
        #endif
    }
}

/// Moves something with an animation, or without one where the user asked for less motion.
@MainActor
public func gently(_ animation: Animation = .default, _ change: () -> Void) {
    #if os(macOS)
    let isStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    #else
    let isStill = UIAccessibility.isReduceMotionEnabled
    #endif
    if isStill { change() } else { withAnimation(animation, change) }
}
