import SwiftUI

/// Where light goes in and out of a thick piece of glass: a hair of each colour along the rim,
/// strongest at two corners, and white where the light itself meets it.
///
/// Quieter than `PrismEdge`, and it does not glow. That one says "the model wrote this". This
/// is only what the glass that holds the controls is made of.
public struct PrismRim<S: InsettableShape>: View {
    var shape: S
    /// How much of the colour there is, from nothing to all of it.
    var strength: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    public init(shape: S, strength: Double = 0.6) {
        self.shape = shape
        self.strength = strength
    }

    public var body: some View {
        let isDark = scheme == .dark
        ZStack {
            if contrast == .increased { shape.strokeBorder(Palette.line.opacity(0.55), lineWidth: 1) } else {
                // Each colour is bent by a different amount, so there are two, a hair apart.
                light(-10).edge(of: shape, width: 2.5).blur(radius: 1.6).opacity(strength * (isDark ? 0.85 : 0.75))
                light(8).edge(of: shape, width: 1).opacity(strength)
                LinearGradient(stops: [.init(color: .white.opacity(isDark ? 0.42 : 1), location: 0), .init(color: .white.opacity(isDark ? 0.05 : 0.35), location: 0.45), .init(color: .white.opacity(isDark ? 0.20 : 0.8), location: 1)],
                               startPoint: .topLeading, endPoint: .bottomTrailing).edge(of: shape, width: 1, inset: 1)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func light(_ offset: Double) -> AngularGradient {
        let clear = Palette.line.opacity(scheme == .dark ? 0.12 : 0.08), c = Palette.prism
        return AngularGradient(stops: [
            .init(color: clear, location: 0.00), .init(color: c[5], location: 0.05), .init(color: c[0], location: 0.10), .init(color: c[1], location: 0.15), .init(color: c[2], location: 0.20), .init(color: clear, location: 0.27),
            .init(color: clear, location: 0.52), .init(color: c[4], location: 0.58), .init(color: c[3], location: 0.63), .init(color: c[2], location: 0.68), .init(color: c[1], location: 0.73), .init(color: c[0], location: 0.78), .init(color: clear, location: 0.86), .init(color: clear, location: 1),
        ], center: .center, angle: .degrees(150 + offset))
    }
}

extension View {
    /// This, a gradient, but only along the edge of a shape.
    ///
    /// A stroke that is filled with a gradient is painted by the processor, on the main thread,
    /// each time a page opens. A gradient behind a stencil is put together by the system.
    func edge<S: InsettableShape>(of shape: S, width: CGFloat, inset: CGFloat = 0) -> some View { mask { shape.inset(by: inset).strokeBorder(.black, lineWidth: width) } }

    /// A thick pane that floats above the page and holds controls.
    public func prismGlass(in shape: some InsettableShape, strength: Double = 0.6) -> some View { modifier(PrismGlass(shape: shape, strength: strength)) }
}

private struct PrismGlass<S: InsettableShape>: ViewModifier {
    var shape: S
    var strength: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var isPlain

    func body(content: Content) -> some View {
        let isDark = scheme == .dark, isSolid = isPlain || contrast == .increased
        content
            .background {
                if isSolid { shape.fill(Palette.page) } else {
                    shape.fill(LinearGradient(colors: [.white.opacity(isDark ? 0.10 : 0.60), .white.opacity(isDark ? 0.025 : 0.22), .white.opacity(isDark ? 0.06 : 0.40)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    // What the glass has split of the light that went through it, lying in
                    // its two far corners.
                    ZStack {
                        RadialGradient(colors: [Palette.prism[4].opacity(isDark ? 0.20 : 0.20), Palette.prism[5].opacity(isDark ? 0.07 : 0.07), .clear], center: .bottomLeading, startRadius: 0, endRadius: 330)
                        RadialGradient(colors: [Palette.prism[1].opacity(isDark ? 0.13 : 0.16), Palette.prism[0].opacity(isDark ? 0.05 : 0.06), .clear], center: .topTrailing, startRadius: 0, endRadius: 230)
                    }
                    .clipShape(shape)
                }
            }
            .modifier(RealGlass(shape: shape, isOn: !isSolid))
            .overlay { PrismRim(shape: shape, strength: isSolid ? 0 : strength) }
            .background { Shade(shape: shape, strength: isDark ? 0.55 : 0.16) }
    }
}

/// The shadow of a pane that floats, and only where it falls beside the pane: glass does not
/// show its own shadow through itself.
private struct Shade<S: Shape>: View {
    var shape: S
    var strength: Double

    var body: some View {
        shape.fill(.black.opacity(strength)).blur(radius: 16).offset(x: 2, y: 8)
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

/// What lies over the thing that is chosen: a small lens of the same glass, which glides to the
/// next one.
public struct GlassLens: View {
    var radius: CGFloat
    /// Without colour inside a page, where a rim of colour says that the model wrote it.
    var strength: Double
    @Environment(\.colorScheme) private var scheme

    public init(radius: CGFloat = 13, strength: Double = 0.85) {
        self.radius = radius
        self.strength = strength
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous), isDark = scheme == .dark
        shape.fill(LinearGradient(colors: isDark ? [.white.opacity(0.20), .white.opacity(0.08)] : [.white.opacity(0.95), .white.opacity(0.62)], startPoint: .top, endPoint: .bottom))
            .overlay { PrismRim(shape: shape, strength: strength) }
            .shadow(color: .black.opacity(isDark ? 0.35 : 0.12), radius: 8, y: 3)
            .accessibilityHidden(true)
    }
}
