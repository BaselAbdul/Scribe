import Foundation
import Testing
@testable import ScribeUI

/// Whether what is written can be read.
@Suite("Contrast")
struct ContrastTests {
    static func light(_ c: RGB) -> Double {
        func part(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * part(c.red) + 0.7152 * part(c.green) + 0.0722 * part(c.blue)
    }
    static func ratio(_ a: RGB, _ b: RGB) -> Double { let (x, y) = (light(a), light(b)); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }

    @Test("Every colour that text is set in is at least 4.5 to 1 on the page and on the ground, light and dark")
    func text() {
        for (name, colour) in [("quiet", Palette.Values.quiet), ("ink", Palette.Values.ink)] {
            for (place, surface) in [("page", Palette.Values.page), ("ground", Palette.Values.ground), ("shade", Palette.Values.shade)] {
                #expect(Self.ratio(colour.light, surface.light) >= 4.5, "\(name) on \(place), light: \(Self.ratio(colour.light, surface.light))")
                #expect(Self.ratio(colour.dark, surface.dark) >= 4.5, "\(name) on \(place), dark: \(Self.ratio(colour.dark, surface.dark))")
            }
        }
    }

    @Test("Words on a button of ink can be read, at its top and at its bottom")
    func buttons() {
        for surface in [Palette.Values.ink, Palette.Values.slate] {
            #expect(Self.ratio(Palette.Values.paper.light, surface.light) >= 7 && Self.ratio(Palette.Values.paper.dark, surface.dark) >= 7)
        }
    }
}
