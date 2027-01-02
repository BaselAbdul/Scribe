import SwiftUI

extension View {
    /// This, a gradient, but only along the edge of a shape.
    ///
    /// A stroke that is filled with a gradient is painted by the processor, on the main thread,
    /// each time a page opens. A gradient behind a stencil is put together by the system.
    func edge<S: InsettableShape>(of shape: S, width: CGFloat, inset: CGFloat = 0) -> some View { mask { shape.inset(by: inset).strokeBorder(.black, lineWidth: width) } }

    /// A thick pane of clear glass that floats above the page and holds controls.
    ///
    /// Without any colour. Coloured light belongs to what the model wrote, and to the places
    /// where it can be asked, and to nothing else.
    public func floatingPane(in shape: some InsettableShape) -> some View { modifier(FloatingPane(shape: shape)) }
}

#if os(macOS)
/// A pane that hangs over whatever is on the screen, with words on it.
///
/// Glass with a thick frost, because nobody knows what will be behind it, and the ribbon of the
/// logo in it, large and out of focus. The ribbon comes forward while Scribe is listening. The
/// edge is brightest where the pointer is, as a real edge is where the light is.
public struct HangingPane<S: InsettableShape>: ViewModifier {
    var shape: S
    var isListening: Bool
    /// Where the pointer is, in the pane, from 0 to 1.
    var light: UnitPoint?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var isPlain
    @Environment(\.accessibilityReduceMotion) private var isStill

    public init(shape: S, isListening: Bool, light: UnitPoint?) { self.shape = shape; self.isListening = isListening; self.light = light }

    public func body(content: Content) -> some View {
        let isDark = scheme == .dark, isSolid = isPlain || contrast == .increased
        content
            .background {
                // Thicker in the dark: over a white document the quietest words had 3.2 to 1, and
                // have to have 4.5. Measured with `Scribe --panels <folder> --hard`.
                shape.fill(Palette.page.opacity(isSolid ? 1 : isDark ? 0.94 : 0.84))
                if !isSolid {
                    GeometryReader { space in
                        Ribbon().frame(width: 290, height: 540).rotationEffect(.degrees(14)).blur(radius: 15)
                            .opacity(isListening ? (isDark ? 0.17 : 0.20) : (isDark ? 0.075 : 0.10))
                            .position(x: space.size.width * 0.84 + (isStill ? 0 : ((light?.x ?? 0.5) - 0.5) * -10), y: 232 + (isStill ? 0 : ((light?.y ?? 0.5) - 0.5) * -8))
                            .animation(.easeInOut(duration: 0.8), value: isListening)
                    }
                    .clipShape(shape)
                }
            }
            .clipShape(shape)
            .modifier(RealGlass(shape: shape, isOn: !isSolid))
            .overlay {
                PaneRim(shape: shape)
                if !isSolid, let light {
                    RadialGradient(colors: [.white.opacity(isDark ? 0.55 : 0.95), .white.opacity(0)], center: light, startRadius: 0, endRadius: 170).edge(of: shape, width: 1.2).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            // Lower than elsewhere, because the menu bar is just above and has no shadow on it.
            .background { Shade(shape: shape, strength: isDark ? 0.55 : 0.24, drop: 15) }
    }
}
#endif

/// Where light goes in and out of thick glass: white at the two corners that face it, and a
/// little of it on the inside, where the edge is round.
private struct PaneRim<S: InsettableShape>: View {
    var shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let isDark = scheme == .dark
        ZStack {
            shape.strokeBorder(Palette.line.opacity(contrast == .increased ? 0.55 : isDark ? 0.13 : 0.09), lineWidth: 1)
            if contrast != .increased {
                light(isDark ? 0.30 : 0.90).edge(of: shape, width: 5).blur(radius: 3).clipShape(shape)
                light(isDark ? 0.75 : 1).edge(of: shape, width: 1, inset: 0.5)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func light(_ strength: Double) -> LinearGradient {
        LinearGradient(stops: [.init(color: .white.opacity(strength), location: 0), .init(color: .white.opacity(strength * 0.10), location: 0.30), .init(color: .white.opacity(strength * 0.06), location: 0.68), .init(color: .white.opacity(strength * 0.60), location: 1)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct FloatingPane<S: InsettableShape>: ViewModifier {
    var shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var isPlain

    func body(content: Content) -> some View {
        let isDark = scheme == .dark, isSolid = isPlain || contrast == .increased
        content
            .background {
                if isSolid { shape.fill(Palette.page) } else {
                    ZStack {
                        LinearGradient(colors: [.white.opacity(isDark ? 0.10 : 0.62), .white.opacity(isDark ? 0.02 : 0.20), .white.opacity(isDark ? 0.05 : 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        // A window somewhere, seen in the glass.
                        LinearGradient(stops: [.init(color: .white.opacity(0), location: 0.30), .init(color: .white.opacity(isDark ? 0.045 : 0.40), location: 0.44), .init(color: .white.opacity(isDark ? 0.02 : 0.18), location: 0.52), .init(color: .white.opacity(0), location: 0.53)],
                                       startPoint: UnitPoint(x: 0, y: 0.1), endPoint: UnitPoint(x: 1, y: 0.75))
                        RadialGradient(colors: [(isDark ? Color.white : Palette.slate).opacity(isDark ? 0.09 : 0.10), .clear], center: .bottomLeading, startRadius: 0, endRadius: 340)
                    }
                    .clipShape(shape)
                }
            }
            .modifier(RealGlass(shape: shape, isOn: !isSolid))
            .overlay { PaneRim(shape: shape) }
            .background { Shade(shape: shape, strength: isDark ? 0.55 : 0.18) }
    }
}

/// The shadow of a pane that floats, and only where it falls beside the pane: glass does not
/// show its own shadow through itself.
private struct Shade<S: Shape>: View {
    var shape: S
    var strength: Double
    var drop: CGFloat = 8

    var body: some View {
        shape.fill(.black.opacity(strength)).blur(radius: 16).offset(x: drop > 8 ? 0 : 2, y: drop)
            .mask { Rectangle().padding(-60).overlay { shape.blendMode(.destinationOut) }.compositingGroup() }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct RealGlass<S: InsettableShape>: ViewModifier {
    var shape: S
    var isOn: Bool

    func body(content: Content) -> some View {
        #if os(watchOS)
        content
        #else
        if !isOn { content } else if #available(macOS 26, iOS 26, *) { content.glassEffect(.regular, in: shape) } else { content.background(.ultraThinMaterial, in: shape) }
        #endif
    }
}

/// What lies over the thing that is chosen: a small lens of the same clear glass.
public struct GlassLens: View {
    var radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    public init(radius: CGFloat = 13) { self.radius = radius }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous), isDark = scheme == .dark
        shape.fill(LinearGradient(colors: isDark ? [.white.opacity(0.22), .white.opacity(0.08)] : [.white.opacity(0.97), .white.opacity(0.66)], startPoint: .top, endPoint: .bottom))
            .overlay { PaneRim(shape: shape) }
            .shadow(color: .black.opacity(isDark ? 0.35 : 0.13), radius: 8, y: 3)
            .accessibilityHidden(true)
    }
}
