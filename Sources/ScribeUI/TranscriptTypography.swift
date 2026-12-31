import CoreText
import ScribeCore
import SwiftUI

#if canImport(UIKit)
import UIKit
public typealias PlatformFont = UIFont
#else
import AppKit
public typealias PlatformFont = NSFont
#endif

// MARK: - Script fonts

/// Which installed face each script is drawn in, and how much leading it needs.
///
/// The system font is not an answer for Urdu. Left to itself CoreText cascades
/// Arabic text to a Naskh face, and Urdu set in Naskh is to an Urdu reader
/// roughly what English set in Fraktur is to an English one: decipherable, and
/// wrong. Nastaliq is the register the language is actually read in.
///
/// The chains below were checked on macOS two ways, because "installed" and
/// "can render Urdu" turn out to be different questions. `NSFont(name:size:)`
/// resolves `NotoNastaliqUrdu`, `GeezaPro`, `DecoTypeNaskh`, `Baghdad` and
/// `AlBayan`, so all five are present. Asking each of them for glyphs with
/// `CTFontGetGlyphsForCharacters` then showed that the last three have no
/// glyph at all for heh goal (ہ) or heh doachashmee (ھ) — which appear in
/// almost every Urdu sentence — and that Al Bayan additionally lacks ڈ and ڑ.
/// A present-but-incomplete face renders those as tofu, which is worse than
/// not choosing it, so only the two faces with complete Urdu coverage are
/// listed: Noto Nastaliq Urdu first because it is the right script, Geeza Pro
/// second because it is complete even though it is the wrong one. The
/// dot-prefixed system faces (`.SFArabic`, `.DecoTypeNastaleeqUrduUI`) are
/// deliberately absent: CoreText refuses those names and hands back Times New
/// Roman.
///
/// iOS ships `NotoNastaliq.ttc` and `GeezaPro.ttc`, so the Arabic chain
/// resolves there unchanged. Devanagari differs: iOS has Kohinoor and
/// Devanagari Sangam MN but not the two print families, which the chain
/// already falls through.
public enum TranscriptTypography {

    private struct Face: Sendable {
        let name: String
        /// Leading the face needs beyond the band line layout reserves for it,
        /// as a multiple of the point size.
        let extraLeadingRatio: CGFloat
    }

    private static let probeSize: CGFloat = 15

    private static let chains: [TextScript: [String]] = [
        .arabic: ["NotoNastaliqUrdu", "GeezaPro"],
        // Kohinoor is the family the system itself sets Devanagari interface
        // text in, so it is the one tuned for screen sizes; the rest are the
        // supplemental print families, kept as cover in case a future OS
        // build drops Kohinoor from the base install.
        .devanagari: ["KohinoorDevanagari-Regular", "DevanagariSangamMN",
                      "ITFDevanagari-Book", "DevanagariMT"],
    ]

    /// Resolved once. A non-nil `PlatformFont(name:size:)` is the only
    /// dependable existence check, and running it per row would repeat the
    /// same lookup for every segment on screen. Only the name and the ratio
    /// are kept because this is global state and the font types are not
    /// `Sendable`.
    private static let faces: [TextScript: Face] = {
        var resolved: [TextScript: Face] = [:]
        for (script, names) in chains {
            guard let font = names.lazy
                .compactMap({ PlatformFont(name: $0, size: probeSize) })
                .first
            else { continue }
            resolved[script] = Face(name: font.fontName,
                                    extraLeadingRatio: excessInk(of: font) / probeSize)
        }
        return resolved
    }()

    /// How far a face's glyphs can reach outside the ascent/descent band that
    /// line layout reserves for them.
    ///
    /// Measured rather than guessed, because the answer differs by an order of
    /// magnitude between scripts: at 15 pt the system font overruns by 1.0 pt
    /// and Noto Nastaliq Urdu by 11.8 pt, its bounding box dropping to 20.7 pt
    /// below the baseline against a reported descender of 8.9 pt. That gap is
    /// Nastaliq's diagonal ligature tails, which hang well under the last
    /// letter they belong to.
    ///
    /// This is the worst case over the whole face rather than over any one
    /// line, so it buys headroom rather than a tight fit. That is the right
    /// way round here: Noto Nastaliq's own metrics already clear ordinary
    /// Urdu, and the failure being guarded against is a deep ligature stack
    /// landing on the line beneath it.
    ///
    /// `CTFontGetBoundingBox` rather than `NSFont.boundingRectForFont`: the
    /// AppKit property wraps exactly this call, and `UIFont` exposes no
    /// equivalent, so going to CoreText keeps one measurement across both.
    private static func excessInk(of font: PlatformFont) -> CGFloat {
        let bounds = CTFontGetBoundingBox(font as CTFont)
        return max(0, bounds.maxY - font.ascender)
             + max(0, -bounds.minY + font.descender)
    }

    public static func font(for script: TextScript, size: CGFloat) -> Font {
        guard let face = faces[script] else { return .system(size: size) }
        return .custom(face.name, size: size)
    }

    public static func lineSpacing(for script: TextScript, size: CGFloat) -> CGFloat {
        (faces[script]?.extraLeadingRatio ?? 0) * size
    }

    /// The face a script will actually be drawn in, so the UI can say which
    /// one it picked instead of leaving the user to guess from the shapes.
    public static func faceName(for script: TextScript) -> String? { faces[script]?.name }
}
