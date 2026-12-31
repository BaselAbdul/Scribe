import CoreText
import Foundation
import Testing
@testable import ScribeCore
@testable import ScribeUI

#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Whether Urdu and Hindi will actually render correctly on this platform.
///
/// These assertions are about the OS's installed fonts, not about Scribe's
/// logic, which is exactly why they are worth running on both platforms. The
/// font chains were chosen and verified on macOS; iOS ships a different set of
/// faces under different names, and a chain that falls through to the system
/// font there would produce Urdu in Naskh -- readable, wrong, and completely
/// silent about it.
@Suite("Script rendering")
struct ScriptRenderingTests {

    private static let urdu = "یہ ایک ٹیسٹ ہے"
    private static let hindi = "यह एक परीक्षण है"

    // MARK: Face resolution

    @Test func urduResolvesToARealNastaliqFaceOnThisPlatform() throws {
        let noFace = "no Arabic face resolved, so Urdu would render in the system font, "
                   + "which cascades to Naskh"
        let face = try #require(TranscriptTypography.faceName(for: .arabic), "\(noFace)")
        print("arabic face: \(face)")
        // Naming the two acceptable outcomes rather than accepting anything
        // non-nil. The chain's whole point is that a fallback to some other
        // Arabic face is a failure, not a graceful degradation.
        #expect(face.contains("Nastaliq") || face.contains("Geeza"),
                "resolved \(face), which is neither Nastaliq nor the Geeza Pro fallback")
    }

    @Test func devanagariResolvesToADevanagariFaceOnThisPlatform() throws {
        let face = try #require(TranscriptTypography.faceName(for: .devanagari))
        print("devanagari face: \(face)")
        #expect(face.contains("Devanagari") || face.contains("Kohinoor"))
    }

    /// A face can be installed and still have no glyph for the letters Urdu
    /// actually uses, which renders as tofu. That is worse than picking a
    /// different face, so coverage is checked rather than assumed from the
    /// name resolving.
    @Test func theChosenUrduFaceCoversTheLettersUrduNeeds() throws {
        let name = try #require(TranscriptTypography.faceName(for: .arabic))
        let font = try #require(PlatformFont(name: name, size: 15)) as CTFont
        // Heh goal and heh doachashmee appear in almost every Urdu sentence;
        // the retroflex forms are what distinguish Urdu from Arabic.
        for character in "ہھڈڑٹں" {
            var codeUnits = Array(String(character).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: codeUnits.count)
            let covered = CTFontGetGlyphsForCharacters(font, &codeUnits, &glyphs,
                                                       codeUnits.count)
            #expect(covered, "\(name) has no glyph for \(character)")
            #expect(glyphs.allSatisfy { $0 != 0 })
        }
    }

    // MARK: Leading

    /// Nastaliq's ligature tails hang far below the baseline, so the line
    /// spacing has to be measured from the face rather than left at zero.
    @Test func nastaliqAsksForExtraLeadingAndLatinDoesNot() {
        let arabic = TranscriptTypography.lineSpacing(for: .arabic, size: 17)
        let latin = TranscriptTypography.lineSpacing(for: .latin, size: 17)
        print("leading at 17pt — arabic: \(arabic), devanagari: "
              + "\(TranscriptTypography.lineSpacing(for: .devanagari, size: 17)), "
              + "latin: \(latin)")

        // Latin has no entry in the chain table at all, so it must come back
        // at zero rather than inheriting somebody else's tails.
        #expect(latin == 0)
        // A real number, not a token one. On macOS Noto Nastaliq overruns its
        // ascent/descent band by 11.8 pt at a 15 pt probe, so the ratio is
        // well above a third of the point size.
        #expect(arabic > 17 * 0.25,
                "Arabic leading of \(arabic)pt at 17pt is too small to clear Nastaliq's tails")
        // Scales with size, since it is stored as a ratio.
        #expect(TranscriptTypography.lineSpacing(for: .arabic, size: 34) == arabic * 2)
    }

    // MARK: Bidi

    /// Classification drives layout direction, and getting it backwards is a
    /// bug in either direction.
    @Test func layoutDirectionFollowsTheScriptAndOnlyArabicIsRightToLeft() {
        #expect(TextScript.classify(Self.urdu) == .arabic)
        #expect(TextScript.classify(Self.urdu).isRightToLeft)

        // The one that a naive "native script means RTL" rule gets wrong.
        #expect(TextScript.classify(Self.hindi) == .devanagari)
        let backwards = "Devanagari is a left-to-right script; laying Hindi out RTL is as "
                      + "wrong as laying Urdu out LTR"
        #expect(!TextScript.classify(Self.hindi).isRightToLeft, "\(backwards)")

        #expect(!TextScript.classify("this is a test").isRightToLeft)
    }

    /// CoreText's own bidi resolution over a mixed line, checked on whichever
    /// platform is running.
    ///
    /// The interesting case is Urdu with an embedded Latin word, which is how
    /// people actually speak: the Urdu runs must lay out right-to-left and the
    /// Latin run left-to-right within them. This asks CoreText what it did
    /// rather than trusting that it did anything.
    @Test func mixedUrduAndLatinProducesBothDirectionsInOneLine() throws {
        let name = try #require(TranscriptTypography.faceName(for: .arabic))
        let font = try #require(PlatformFont(name: name, size: 17))
        let mixed = "یہ ایک deadline ہے"

        let attributed = NSAttributedString(string: mixed, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        #expect(runs.count > 1, "a mixed-direction line collapsed to a single run")

        var sawRightToLeft = false
        var sawLeftToRight = false
        for run in runs {
            let status = CTRunGetStatus(run)
            if status.contains(.rightToLeft) { sawRightToLeft = true } else { sawLeftToRight = true }
        }
        #expect(sawRightToLeft, "no right-to-left run in a line that is mostly Urdu")
        #expect(sawLeftToRight, "the embedded Latin word was not laid out left-to-right")

        // And the line has real width, i.e. the glyphs resolved rather than
        // every one of them coming back as a zero-width missing glyph.
        #expect(CTLineGetTypographicBounds(line, nil, nil, nil) > 0)
    }
}
