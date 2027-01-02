import ScribeCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The measurements and colours in `docs/design/design-system.md`, in one place so
/// that the Mac and the iPhone cannot drift apart.
public enum Space {
    public static let hair: CGFloat = 4, small: CGFloat = 8, medium: CGFloat = 12, large: CGFloat = 16
    public static let wide: CGFloat = 24, huge: CGFloat = 32
    /// Inside a card.
    #if os(macOS)
    public static let card: CGFloat = 24
    #else
    public static let card: CGFloat = 20
    #endif
    /// Lines longer than this are hard to follow back to the start of the next.
    public static let readingWidth: CGFloat = 680
}

/// Sizes for what is read. Chosen with Command-Plus on the Mac, where the system has no text
/// size of its own, and following the user's choice on the phone.
public enum TextSize {
    /// A size in the scale that was chosen.
    public static func points(_ size: CGFloat) -> CGFloat { (size * TextScale.shared.factor).rounded() }
    #if os(macOS)
    public static var finding: Font { .sized(14) }
    public static var strongFinding: Font { .sized(14, weight: .medium) }
    public static var small: Font { .sized(12) }
    public static var strongSmall: Font { .sized(12, weight: .medium) }
    public static var brief: Font { .sized(17, design: .serif) }
    public static var section: Font { .sized(13, weight: .semibold) }
    public static var note: Font { .sized(15, weight: .semibold) }
    public static var answer: Font { .sized(15, design: .serif) }
    static var findingPoints: CGFloat { points(14) }
    static var smallPoints: CGFloat { points(12) }
    public static let target: CGFloat = 28
    #else
    public static let finding = Font.body, strongFinding = Font.body.weight(.medium)
    public static let small = Font.subheadline, strongSmall = Font.subheadline.weight(.medium)
    public static let brief = Font.system(.title3, design: .serif), section = Font.subheadline.weight(.semibold)
    public static let note = Font.body.weight(.semibold), answer = Font.system(.body, design: .serif)
    static let findingPoints: CGFloat = 17, smallPoints: CGFloat = 15
    public static let target: CGFloat = 44
    #endif
}

public enum Radius {
    public static let card: CGFloat = 18
    public static let inner: CGFloat = 10
}

struct RGB { var red, green, blue: Double }

/// The colours of the logo, and no others.
///
/// A tile of porcelain that shades to cool silver, a ribbon of satin graphite, and bars of
/// warm grey. Everything is made of these. What matters is told by weight, by filling and by
/// shape, never by a hue, so nothing is lost to somebody who does not see hues.
public enum Palette {
    /// Numbers rather than colours, so that a test can work out whether they can be
    /// read, and whether they are still without a hue.
    enum Values {
        /// Eigengrau, #16161D: what somebody sees with their eyes closed. It is every dark
        /// there is in Scribe. Nothing is black, because nobody has ever seen black.
        static let eigengrau = RGB(red: 22 / 255, green: 22 / 255, blue: 29 / 255)

        static let ground = (light: RGB(red: 0.945, green: 0.945, blue: 0.943), dark: eigengrau)
        /// The bottom of the tile, where the light is cooler. In the dark there is no light.
        static let shade = (light: RGB(red: 0.878, green: 0.880, blue: 0.894), dark: eigengrau)
        static let page = (light: RGB(red: 0.992, green: 0.992, blue: 0.990), dark: RGB(red: 0.145, green: 0.145, blue: 0.182))
        /// Words and buttons. In the dark it is the tile.
        static let ink = (light: eigengrau, dark: RGB(red: 0.957, green: 0.954, blue: 0.948))
        /// The top of the ribbon, where the light falls on it.
        static let slate = (light: RGB(red: 0.255, green: 0.259, blue: 0.310), dark: RGB(red: 0.800, green: 0.802, blue: 0.818))
        /// Written on ink.
        static let paper = (light: RGB(red: 0.984, green: 0.984, blue: 0.980), dark: eigengrau)
        static let quiet = (light: RGB(red: 0.337, green: 0.341, blue: 0.385), dark: RGB(red: 0.714, green: 0.716, blue: 0.746))
        /// The bars. For shapes and never for words.
        static let silver = (light: RGB(red: 0.690, green: 0.686, blue: 0.682), dark: RGB(red: 0.400, green: 0.402, blue: 0.436))
    }

    /// What the page sits on.
    public static let ground = dynamic(Values.ground), shade = dynamic(Values.shade)
    /// What is read.
    public static let page = dynamic(Values.page)
    public static let line = dynamic((light: RGB(red: 0, green: 0, blue: 0), dark: RGB(red: 1, green: 1, blue: 1)))
    /// Words, symbols, and anything that is on.
    public static let ink = dynamic(Values.ink), slate = dynamic(Values.slate), paper = dynamic(Values.paper)
    /// Text that matters less.
    public static let quiet = dynamic(Values.quiet)
    public static let silver = dynamic(Values.silver)
    /// Text that needs somebody: late, or not clear. As dark as it gets, with a symbol
    /// beside it, among text that is quieter.
    public static let attention = ink
    public static let good = ink

    /// Light, split by glass. The only colours there are, and only around what the model on
    /// this Mac wrote or is about to write.
    static let prism: [Color] = [
        Color(red: 0.36, green: 0.62, blue: 1.00), Color(red: 0.55, green: 0.44, blue: 1.00), Color(red: 0.95, green: 0.42, blue: 0.78),
        Color(red: 1.00, green: 0.62, blue: 0.40), Color(red: 0.98, green: 0.86, blue: 0.45), Color(red: 0.36, green: 0.88, blue: 0.78),
    ]

    private static func dynamic(_ colour: (light: RGB, dark: RGB)) -> Color {
        #if canImport(UIKit)
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: colour.dark.red, green: colour.dark.green, blue: colour.dark.blue, alpha: 1)
            : UIColor(red: colour.light.red, green: colour.light.green, blue: colour.light.blue, alpha: 1) })
        #else
        Color(NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return isDark ? NSColor(srgbRed: colour.dark.red, green: colour.dark.green, blue: colour.dark.blue, alpha: 1)
                : NSColor(srgbRed: colour.light.red, green: colour.light.green, blue: colour.light.blue, alpha: 1)
        })
        #endif
    }
}

#if os(macOS)
/// The same light, for the one dot in the menu bar that says: the AI has something for you.
public enum PrismLight { public static let colours: [NSColor] = Palette.prism.map(NSColor.init) }
#endif

// MARK: - The wash

/// What is behind everything: the porcelain of the logo's tile, and its ribbon, very large and
/// out of focus.
///
/// Glass is only glass when there is something behind it to bend. Weak enough not to be
/// noticed while reading, and still. It deepens while Scribe is listening, which is the one
/// thing about the app that has to be seen from across a room.
public struct Wash: View {
    public enum Mood: Sendable { case calm, listening }

    var mood: Mood
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var isPlain
    @Environment(\.colorSchemeContrast) private var contrast

    public init(_ mood: Mood = .calm) { self.mood = mood }

    public var body: some View {
        ZStack {
            Palette.ground
            if !isPlain, contrast != .increased {
                LinearGradient(colors: [Palette.ground, Palette.shade], startPoint: .topLeading, endPoint: .bottomTrailing)
                GeometryReader { space in
                    let height = max(space.size.height * 1.25, space.size.width * 0.9)
                    Ribbon()
                        .frame(width: height * 0.52, height: height)
                        .rotationEffect(.degrees(14))
                        .position(x: space.size.width * 0.78, y: space.size.height * 0.52)
                        .blur(radius: height * 0.011)
                        .opacity(strength)
                }
                .clipped()
                .animation(.easeInOut(duration: 0.8), value: mood)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private var strength: Double {
        switch (mood, scheme) {
        case (.calm, .dark): 0.12
        case (.calm, _): 0.11
        case (.listening, .dark): 0.26
        case (.listening, _): 0.30
        }
    }
}

// MARK: - Surfaces

public struct CardStyle: ViewModifier {
    var isUnderstood: Bool
    var isWorking: Bool
    var padding: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var isPlain
    @Environment(\.colorScheme) private var scheme

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous), isDark = scheme == .dark, isSolid = isPlain || contrast == .increased
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A pane of glass with frost on it. The frost is thick, because there are words
            // on it, and the ribbon behind it still shows where it passes.
            .background {
                shape.fill(Palette.page.opacity(isSolid ? 1 : isDark ? 0.62 : 0.70))
                if !isSolid { shape.fill(LinearGradient(colors: [.white.opacity(isDark ? 0.07 : 0.55), .white.opacity(0)], startPoint: .top, endPoint: .center)) }
            }
            .overlay { if isUnderstood { PrismEdge(in: shape, isWorking: isWorking) } else { GlassRim(shape: shape) } }
            .background { shape.fill(.black.opacity(0.001)).shadow(color: .black.opacity(isDark ? 0.45 : 0.10), radius: 22, y: 12) }
    }
}

/// Where light catches the edge of a pane: bright above, and gone below.
public struct GlassRim<S: InsettableShape>: View {
    var shape: S
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    public init(shape: S) { self.shape = shape }

    public var body: some View {
        let isDark = scheme == .dark
        ZStack {
            shape.strokeBorder(Palette.line.opacity(contrast == .increased ? 0.55 : isDark ? 0.10 : 0.07), lineWidth: 1)
            if contrast != .increased {
                LinearGradient(colors: [.white.opacity(isDark ? 0.32 : 0.95), .white.opacity(isDark ? 0.04 : 0.20), .white.opacity(isDark ? 0.12 : 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .edge(of: shape, width: 1, inset: 0.5)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Light that is split as it leaves the edge of the glass.
///
/// Around what the model on this Mac wrote, and around the places where it can be asked.
/// Nothing else on any screen has a colour, so this is all that it takes to tell. It moves
/// only while the model is really at work.
public struct PrismEdge<S: InsettableShape>: View {
    var shape: S
    var isWorking: Bool
    @State private var turn = 0.0
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isStill

    public init(in shape: S, isWorking: Bool = false) {
        self.shape = shape
        self.isWorking = isWorking
    }

    public var body: some View {
        let isDark = scheme == .dark
        ZStack {
            if contrast == .increased { shape.strokeBorder(Palette.ink, lineWidth: 2) } else {
                // What spills inwards through the glass. Less of it where the glass is
                // narrow, or it would fill it.
                GeometryReader { space in
                    let depth = min(16, min(space.size.width, space.size.height) * 0.085)
                    light(0).edge(of: shape, width: depth).blur(radius: depth * 0.75).opacity(isDark ? 0.36 : 0.30).clipShape(shape)
                }
                // Each colour is bent by a different amount, so the edge is there three
                // times, a hair apart.
                light(-16).edge(of: shape, width: 3).blur(radius: 2.2).opacity(isDark ? 0.90 : 0.80)
                light(14).edge(of: shape, width: 1, inset: 1).opacity(0.65)
                light(0).edge(of: shape, width: 1.5)
                // And the glass itself, which is white where the light meets it.
                LinearGradient(stops: [.init(color: .white.opacity(0.95), location: 0), .init(color: .white.opacity(0), location: 0.30), .init(color: .white.opacity(0), location: 0.72), .init(color: .white.opacity(0.80), location: 1)],
                               startPoint: .topLeading, endPoint: .bottomTrailing).edge(of: shape, width: 1, inset: 0.5).blendMode(.plusLighter)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .onAppear { move() }
        .onChange(of: isWorking) { move() }
    }

    private func move() {
        if isWorking, !isStill { withAnimation(.linear(duration: 9).repeatForever(autoreverses: false)) { turn = 360 } } else { withAnimation(.easeOut(duration: 0.4)) { turn = 0 } }
    }

    /// Colour at two places where the light comes in and goes out, and silver between them.
    private func light(_ offset: Double) -> AngularGradient {
        let clear = Palette.silver.opacity(scheme == .dark ? 0.55 : 0.60), c = Palette.prism
        return AngularGradient(stops: [
            .init(color: clear, location: 0.00), .init(color: c[5], location: 0.07), .init(color: c[0], location: 0.14), .init(color: c[1], location: 0.21), .init(color: c[2], location: 0.28), .init(color: clear, location: 0.37),
            .init(color: clear, location: 0.48), .init(color: c[4], location: 0.56), .init(color: c[3], location: 0.63), .init(color: c[2], location: 0.70), .init(color: c[1], location: 0.77), .init(color: c[0], location: 0.84), .init(color: clear, location: 0.94), .init(color: clear, location: 1),
        ], center: .center, angle: .degrees(120 + offset + turn))
    }
}

// MARK: - Buttons

/// The one thing to press, in the satin of the ribbon.
public struct InkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var size
    @Environment(\.colorScheme) private var scheme

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let isLarge = size == .large || size == .extraLarge, isDark = scheme == .dark
        configuration.label
            .font(.sized(Self.points(size), weight: .semibold))
            .foregroundStyle(Palette.paper)
            .padding(.horizontal, isLarge ? 18 : 12)
            .frame(minHeight: Self.height(size))
            .background(LinearGradient(colors: [Palette.slate, Palette.ink], startPoint: .top, endPoint: .bottom), in: Capsule())
            .overlay { Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(isDark ? 0.9 : 0.42), .white.opacity(0)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
            .shadow(color: .black.opacity(isDark ? 0.4 : 0.22), radius: configuration.isPressed ? 2 : 7, y: configuration.isPressed ? 1 : 4)
            .opacity(isEnabled ? 1 : 0.38)
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }

    #if os(macOS)
    private static func points(_ size: ControlSize) -> CGFloat { size == .large || size == .extraLarge ? 14 : size == .small || size == .mini ? 11 : 13 }
    private static func height(_ size: ControlSize) -> CGFloat { size == .large || size == .extraLarge ? 34 : size == .small || size == .mini ? 20 : 26 }
    #else
    private static func points(_ size: ControlSize) -> CGFloat { size == .small || size == .mini ? 15 : 17 }
    private static func height(_ size: ControlSize) -> CGFloat { size == .small || size == .mini ? 34 : 48 }
    #endif
}

/// A switch whose two states differ in more than where the knob is: full of ink, or empty.
///
/// The system's own takes one colour for "on", and in the dark, with no hue to use, that is a
/// white knob on a white ground.
public struct InkSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.medium) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            Button { configuration.isOn.toggle() } label: { knob(configuration.isOn) }.buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }

    private func knob(_ isOn: Bool) -> some View {
        let height: CGFloat = TextSize.target > 40 ? 28 : 20, width = height * 1.8
        return Capsule()
            .fill(isOn ? AnyShapeStyle(LinearGradient(colors: [Palette.slate, Palette.ink], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Palette.line.opacity(scheme == .dark ? 0.16 : 0.10)))
            .overlay { Capsule().strokeBorder(Palette.line.opacity(isOn ? 0 : 0.16), lineWidth: 1) }
            .overlay(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Palette.paper : scheme == .dark ? Palette.quiet : .white).frame(width: height * 1.05, height: height - 5).padding(2.5).shadow(color: .black.opacity(isOn ? 0 : 0.25), radius: 1.5, y: 1)
            }
            .frame(width: width, height: height)
            .animation(.snappy(duration: 0.2), value: isOn)
    }
}

extension ToggleStyle where Self == InkSwitchStyle { public static var ink: InkSwitchStyle { InkSwitchStyle() } }

/// Words that can be pressed. Underlined, since there is no colour to say so.
public struct TextLinkStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(Palette.ink).underline(true, color: Palette.silver).opacity(configuration.isPressed ? 0.55 : 1).contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == TextLinkStyle { public static var textLink: TextLinkStyle { TextLinkStyle() } }
extension ButtonStyle where Self == InkButtonStyle { public static var ink: InkButtonStyle { InkButtonStyle() } }

extension View {
    /// A pane to read from.
    ///
    /// - Parameters:
    ///   - isUnderstood: it was written by the model, or is where the model can be asked, and
    ///     so its edge splits the light.
    ///   - isWorking: the model is at it now.
    public func card(isUnderstood: Bool = false, isWorking: Bool = false, padding: CGFloat = Space.card) -> some View {
        modifier(CardStyle(isUnderstood: isUnderstood, isWorking: isWorking, padding: padding))
    }

    /// Glass, for a control that floats over what is being read. Never for a page.
    ///
    /// The real thing where the system has it, and a material with an edge where it
    /// does not.
    @ViewBuilder
    public func floatingGlass(in shape: some InsettableShape = Capsule(), isInteractive: Bool = false) -> some View {
        #if os(watchOS)
        background(.ultraThinMaterial, in: shape)
        #else
        if #available(macOS 26, iOS 26, *) {
            glassEffect(isInteractive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.regularMaterial, in: shape).overlay { shape.strokeBorder(Palette.line.opacity(0.12), lineWidth: 1) }
        }
        #endif
    }

    /// The headline of a screen: New York, because it is the one thing on it that is
    /// writing and not interface.
    public func headline() -> some View { font(.system(size: 28, weight: .semibold, design: .serif)).lineSpacing(2) }

    public func sectionTitle() -> some View {
        font(TextSize.section).foregroundStyle(Palette.quiet).accessibilityAddTraits(.isHeader)
    }

    /// Dates, people, and the words that prove something.
    public func quiet() -> some View { font(TextSize.small).foregroundStyle(Palette.quiet) }
}

// MARK: - Text in any script

/// Text set in the face its script is actually read in.
///
/// One line may be English and the next Urdu, and each takes its own font, its own
/// leading and its own direction.
public struct ScriptText: View {
    var text: String
    var size: CGFloat
    var isUnclear: Bool
    /// One, grown by as much as the user has asked for text to grow.
    @ScaledMetric private var scale: CGFloat = 1

    public init(_ text: String, size: CGFloat = 14, isUnclear: Bool = false) {
        self.text = text
        self.size = size
        self.isUnclear = isUnclear
    }

    public var body: some View {
        let script = TextScript.classify(text), size = size * scale
        // Nastaliq is drawn smaller than its point size says, so it is set larger to
        // look the same.
        let drawn = script == .arabic ? size * 1.12 : size
        Text(text)
            .underline(isUnclear, pattern: .dot, color: Palette.ink)
            .font(TranscriptTypography.font(for: script, size: drawn))
            .lineSpacing(max(size * 0.32, TranscriptTypography.lineSpacing(for: script, size: drawn)))
            .multilineTextAlignment(.leading)
            .environment(\.layoutDirection, script.isRightToLeft ? .rightToLeft : .leftToRight)
            .fixedSize(horizontal: false, vertical: true)
    }
}
