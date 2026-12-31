import Foundation
import Testing
@testable import ScribeUI

/// The colours of the logo, and no others.
@Suite("Monochrome")
struct MonochromeTests {

    @Test("Nothing in the palette has a hue that anybody would name")
    func palette() {
        let all = [Palette.Values.ground, Palette.Values.shade, Palette.Values.page, Palette.Values.ink, Palette.Values.slate, Palette.Values.paper, Palette.Values.quiet, Palette.Values.silver]
        for colour in all.flatMap({ [$0.light, $0.dark] }) {
            #expect(max(colour.red, colour.green, colour.blue) - min(colour.red, colour.green, colour.blue) < 0.07, "\(colour)")
        }
    }

    @Test("Every dark is the dark of closed eyes, and none of them is black")
    func eigengrau() {
        let closed = Palette.Values.eigengrau
        #expect(Int((closed.red * 255).rounded()) == 0x16 && Int((closed.green * 255).rounded()) == 0x16 && Int((closed.blue * 255).rounded()) == 0x1D)
        for dark in [Palette.Values.ground.dark, Palette.Values.shade.dark, Palette.Values.ink.light, Palette.Values.paper.dark] { #expect(dark.red == closed.red && dark.green == closed.green && dark.blue == closed.blue) }
    }

    /// Somebody adding a warning reaches for orange without thinking about it.
    @Test("No screen, on any of the three, asks for a colour by name")
    func screens() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let hue = try Regex(#"(^|[^\w)\]]|Color)\.(red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown)\b(?!\()|accentColor|Color\(red:"#)
        var seen = 0
        for place in ["Sources/ScribeApp", "Sources/ScribeUI", "iOS/ScribeMobile", "iOS/ScribeWatch", "iOS/ScribeWidgets", "iOS/ScribeComplication", "iOS/ScribeShared", "iOS/ScribeWatchLink"] {
            guard let files = FileManager.default.enumerator(at: root.appendingPathComponent(place), includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.pathExtension == "swift" && !["Theme.swift", "Ribbon.swift", "WatchPalette.swift"].contains(file.lastPathComponent) {
                seen += 1
                for (number, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    #expect(line.firstMatch(of: hue) == nil, "\(file.lastPathComponent):\(number + 1) \(line.trimmingCharacters(in: .whitespaces).prefix(90))")
                }
            }
        }
        #expect(seen > 60)
    }
}
