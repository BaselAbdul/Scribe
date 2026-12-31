// inspect-bidi.swift — does the exported Urdu actually render in the right order?
//
// Byte-level round-trip tests prove a file *contains* Nastaliq. They say
// nothing about whether a reader sees the words in the order they were spoken,
// which is the thing that actually breaks when RTL text is interleaved with
// Latin script. This tool answers that question with the real renderer:
// CoreText, the same engine TextEdit, Safari, Xcode and every AppKit control
// lay text out with.
//
// Method. For each line it builds a CTLine twice, once with the paragraph's
// base writing direction forced left-to-right and once right-to-left, and
// reads the *visual* order of characters back out of the resulting glyph runs
// (CTLineGetGlyphRuns hands runs back in visual order, and CTRunGetStringIndices
// maps each glyph to the character that produced it).
//
// Two things are then checked:
//
//   * STABILITY — do the two base directions produce the same visual order? A
//     line whose reading order depends on the reader's locale or on the
//     player's default direction is broken, because half the audience sees the
//     words in the wrong sequence. Unicode isolates are what pin this down.
//   * ORDER — for lines whose expected reading is known, do specific tokens
//     come out in the expected visual positions?
//
// Usage:
//   inspect-bidi selftest              built-in mixed-direction cases
//   inspect-bidi report <file>...      every RTL-bearing line of each file
//   inspect-bidi bytes <file>...       UTF-8 / BOM / normalisation checks

import CoreText
import Foundation

// MARK: - Visual order via CoreText

enum BaseDirection: String {
    case leftToRight = "LTR"
    case rightToLeft = "RTL"

    var ctValue: CTWritingDirection {
        self == .leftToRight ? .leftToRight : .rightToLeft
    }
}

/// Lays `text` out and returns the character indices in the order they appear
/// on screen, left to right.
func visualIndices(_ text: String, base: BaseDirection) -> [Int] {
    var direction = base.ctValue
    // The setting's `value` pointer has to stay alive across
    // CTParagraphStyleCreate, so the style is built inside the scope that owns
    // the storage rather than from a temporary inout conversion.
    let paragraph: CTParagraphStyle = withUnsafeBytes(of: &direction) { raw in
        var setting = CTParagraphStyleSetting(
            spec: .baseWritingDirection,
            valueSize: MemoryLayout<CTWritingDirection>.size,
            value: raw.baseAddress!)
        return withUnsafePointer(to: &setting) { CTParagraphStyleCreate($0, 1) }
    }

    // Helvetica has no Nastaliq in it; CoreText's cascade list substitutes a
    // font that does, exactly as it would in any text view. What matters here
    // is the reordering, which is font-independent.
    let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
    let attributed = NSAttributedString(string: text, attributes: [
        kCTFontAttributeName as NSAttributedString.Key: font,
        kCTParagraphStyleAttributeName as NSAttributedString.Key: paragraph,
    ])

    let line = CTLineCreateWithAttributedString(attributed)
    guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return [] }

    var order: [Int] = []
    for run in runs {
        let count = CTRunGetGlyphCount(run)
        guard count > 0 else { continue }
        var indices = [CFIndex](repeating: 0, count: count)
        CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
        for index in indices {
            // A ligature or a Nastaliq cluster emits several glyphs from one
            // character, and a mark emits one glyph from several; collapsing
            // repeats keeps this a statement about character order rather than
            // about the font's glyph inventory.
            if order.last != Int(index) { order.append(Int(index)) }
        }
    }
    return order
}

/// The characters of `text` in the order they appear on screen.
///
/// CTRun string indices are UTF-16 offsets into the original string, so the
/// visual order is reassembled by walking those offsets and emitting the
/// grapheme that starts at each one.
func visualString(_ text: String, base: BaseDirection) -> String {
    let utf16 = Array(text.utf16)
    var out = ""
    var emitted = Set<Int>()
    for index in visualIndices(text, base: base) {
        guard index >= 0, index < utf16.count, !emitted.contains(index) else { continue }
        emitted.insert(index)
        // A surrogate pair is reported at its lead unit, so take the pair when
        // this offset starts one.
        if UTF16.isLeadSurrogate(utf16[index]), index + 1 < utf16.count {
            emitted.insert(index + 1)
            out += String(decoding: [utf16[index], utf16[index + 1]], as: UTF16.self)
        } else {
            out += String(decoding: [utf16[index]], as: UTF16.self)
        }
    }
    return out
}

/// Visual order with the invisible bidi controls removed, which is what a
/// human actually reads.
func readableVisualString(_ text: String, base: BaseDirection) -> String {
    let controls: Set<Unicode.Scalar> = ["\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
                                         "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}",
                                         "\u{202C}", "\u{202D}", "\u{202E}"]
    var out = String.UnicodeScalarView()
    for scalar in visualString(text, base: base).unicodeScalars where !controls.contains(scalar) {
        out.append(scalar)
    }
    return String(out)
}

// MARK: - Script helpers

func hasArabic(_ text: String) -> Bool {
    text.unicodeScalars.contains { s in
        (0x0600...0x06FF).contains(s.value) || (0x0750...0x077F).contains(s.value)
            || (0x08A0...0x08FF).contains(s.value) || (0xFB50...0xFDFF).contains(s.value)
            || (0xFE70...0xFEFF).contains(s.value)
    }
}

func hasLatinLetters(_ text: String) -> Bool {
    text.unicodeScalars.contains { s in
        (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
            || (0x00C0...0x024F).contains(s.value)
    }
}

func hasDevanagari(_ text: String) -> Bool {
    text.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
}

/// Genuinely mixed direction: an RTL script and a Latin run in the same line.
/// This is the case that renders differently for different readers.
func isMixedDirection(_ text: String) -> Bool {
    hasArabic(text) && hasLatinLetters(text)
}

// MARK: - Reporting

var pass = 0
var fail = 0

func check(_ condition: Bool, _ label: String) {
    if condition {
        pass += 1
        print("  \u{001B}[32mPASS\u{001B}[0m \(label)")
    } else {
        fail += 1
        print("  \u{001B}[31mFAIL\u{001B}[0m \(label)")
    }
}

func step(_ title: String) {
    print("\n\u{001B}[1m== \(title)\u{001B}[0m")
}

/// Escapes the invisible controls so a report can be read in a terminal.
func annotate(_ text: String) -> String {
    var out = ""
    for scalar in text.unicodeScalars {
        switch scalar.value {
        case 0x2066: out += "<LRI>"
        case 0x2067: out += "<RLI>"
        case 0x2068: out += "<FSI>"
        case 0x2069: out += "<PDI>"
        case 0x200E: out += "<LRM>"
        case 0x200F: out += "<RLM>"
        default: out.unicodeScalars.append(scalar)
        }
    }
    return out
}

struct LineVerdict {
    let text: String
    let stable: Bool
    let visualLTR: String
    let visualRTL: String
}

func judge(_ text: String) -> LineVerdict {
    let ltr = readableVisualString(text, base: .leftToRight)
    let rtl = readableVisualString(text, base: .rightToLeft)
    return LineVerdict(text: text, stable: ltr == rtl, visualLTR: ltr, visualRTL: rtl)
}

// MARK: - Self test

let lri = "\u{2066}"
let rli = "\u{2067}"
let pdi = "\u{2069}"

/// The cases the milestone asks about, spelled out — and, as it turned out,
/// two hypotheses this tool falsified.
///
/// The governing fact, measured below rather than assumed: a line's base
/// direction decides the order of the *top-level runs* in it. So it is not
/// only a line that *begins* with Latin that is at risk. An English word in
/// the middle of an Urdu sentence splits the Urdu into two top-level runs, and
/// which of them appears on the left then depends on the reader's base
/// direction. Isolating the runs individually fixes their interiors and does
/// nothing for their order; the line as a whole has to be pinned too.
func selftest() {
    let urdu = "مجھے آپ سے ایک ضروری بات کرنی ہے"
    let englishWord = "deadline"

    step("Mixed-direction line: an English word inside an Urdu sentence")
    let embedded = "یہ \(englishWord) بہت اہم ہے"
    let bare = judge(embedded)
    print("  text          : \(annotate(embedded))")
    print("  visual (LTR)  : \(bare.visualLTR)")
    print("  visual (RTL)  : \(bare.visualRTL)")
    check(!bare.stable,
          "UNPROTECTED: an embedded Latin word makes the line direction-dependent")

    let embeddedFixed = rli + embedded + pdi
    let embeddedGood = judge(embeddedFixed)
    print("  isolated      : \(annotate(embeddedFixed))")
    print("  visual (LTR)  : \(embeddedGood.visualLTR)")
    print("  visual (RTL)  : \(embeddedGood.visualRTL)")
    check(embeddedGood.stable, "RLI…PDI around the whole line makes it direction-stable")
    check(embeddedGood.visualLTR == bare.visualRTL,
          "and pins it to the Urdu reading, so the sentence starts on the right")

    step("Mixed-direction line: Urdu sentence beginning with an English word")
    let leading = "\(englishWord) کے بارے میں بات کرنی ہے"
    let bareLeading = judge(leading)
    print("  text          : \(annotate(leading))")
    print("  visual (LTR)  : \(bareLeading.visualLTR)")
    print("  visual (RTL)  : \(bareLeading.visualRTL)")
    check(!bareLeading.stable,
          "UNPROTECTED: a leading Latin word makes the line direction-dependent")

    let isolated = rli + leading + pdi
    let protectedLeading = judge(isolated)
    print("  isolated      : \(annotate(isolated))")
    print("  visual (LTR)  : \(protectedLeading.visualLTR)")
    print("  visual (RTL)  : \(protectedLeading.visualRTL)")
    check(protectedLeading.stable, "RLI…PDI makes it direction-stable")
    check(protectedLeading.visualLTR == bareLeading.visualRTL,
          "and pins it to the Urdu reading, not the Latin one")

    step("Timestamp beside Urdu text (the Markdown case)")
    let stamped = "**[00:12]** *(UR · Microphone)* \(urdu)"
    let bareStamped = judge(stamped)
    print("  text          : \(annotate(stamped))")
    print("  visual (LTR)  : \(bareStamped.visualLTR)")
    print("  visual (RTL)  : \(bareStamped.visualRTL)")
    check(!bareStamped.stable,
          "UNPROTECTED: a Latin metadata prefix next to Urdu is direction-dependent")
    check(bareStamped.visualRTL.contains("]00:12["),
          "and an RTL-base reader sees the brackets inside out")

    // Inner isolates only: fixes each run's interior, leaves their order to the
    // reader. This was the state of the Markdown exporter before this
    // milestone, and it is why the check below is split in two.
    let innerOnly = lri + "**[00:12]** *(UR · Microphone)*" + pdi + " " + rli + urdu + pdi
    let inner = judge(innerOnly)
    print("  inner isolates: \(annotate(innerOnly))")
    print("  visual (LTR)  : \(inner.visualLTR)")
    print("  visual (RTL)  : \(inner.visualRTL)")
    check(inner.visualLTR.contains("[00:12]") && inner.visualRTL.contains("[00:12]"),
          "inner isolates keep the brackets the right way round in both directions")
    check(!inner.stable,
          "but the two runs still swap places, so the line is not yet stable")

    // Outer isolate as well: the line is an LTR line that contains an RTL run.
    let outerToo = lri + innerOnly + pdi
    let outer = judge(outerToo)
    print("  + outer LRI   : \(annotate(outerToo))")
    print("  visual (LTR)  : \(outer.visualLTR)")
    print("  visual (RTL)  : \(outer.visualRTL)")
    check(outer.stable, "wrapping the whole line in LRI…PDI finally makes it stable")
    check(outer.visualLTR.hasPrefix("**[00:12]**"),
          "the timestamp stays at the left where a reader looks for it")
    check(outer.visualLTR.hasSuffix(readableVisualString(urdu, base: .rightToLeft)),
          "and the Urdu keeps its own right-to-left reading inside the line")

    step("Markdown heading with an RTL title")
    let heading = "# " + rli + urdu + pdi
    let bareHeading = judge(heading)
    print("  text          : \(annotate(heading))")
    print("  visual (LTR)  : \(bareHeading.visualLTR)")
    print("  visual (RTL)  : \(bareHeading.visualRTL)")
    check(!bareHeading.stable, "UNPROTECTED: the '#' marker moves with the base direction")
    let fixedHeading = lri + heading + pdi
    let goodHeading = judge(fixedHeading)
    check(goodHeading.stable, "an outer LRI keeps '#' at the start of the heading")
    check(goodHeading.visualLTR.hasPrefix("# "), "and the marker renders first")

    step("Pure Nastaliq needs no help")
    let pure = judge(urdu)
    print("  visual (LTR)  : \(pure.visualLTR)")
    print("  visual (RTL)  : \(pure.visualRTL)")
    check(pure.stable, "a pure Nastaliq line is already direction-stable")

    step("Trailing Urdu full stop")
    // U+06D4 is a strong Arabic character, so it should not migrate.
    let withStop = "مجھے امید ہے کہ آپ اجازت دیں گے۔"
    let stop = judge(withStop)
    check(stop.stable, "U+06D4 ARABIC FULL STOP does not migrate across the line")
    check(stop.visualLTR.hasPrefix("۔"),
          "and renders at the left end, i.e. the logical end of RTL text")

    step("Devanagari is left-to-right and must not be marked RTL")
    let hindi = "यह पुस्तक बहुत रोचक है"
    let hi = judge(hindi)
    check(hi.stable, "a pure Devanagari line is direction-stable")
    check(!hasArabic(hindi), "and is not misdetected as an RTL script")

    step("A Devanagari sentence with an embedded English word")
    // Devanagari is LTR, so a Latin run inside it introduces no direction
    // conflict at all and must not be given isolates it does not need.
    let hindiMixed = "यह deadline बहुत अच्छा है"
    let hm = judge(hindiMixed)
    print("  visual (LTR)  : \(hm.visualLTR)")
    check(hm.stable, "stays direction-stable with no controls added")
}

// MARK: - File report

func report(_ paths: [String]) {
    for path in paths {
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url) else {
            step(url.lastPathComponent)
            check(false, "could not read the file")
            continue
        }
        guard let text = String(data: data, encoding: .utf8) else {
            step(url.lastPathComponent)
            check(false, "file is not valid UTF-8")
            continue
        }

        step("\(url.lastPathComponent) — bidi stability of every RTL line")

        let lines = text.components(separatedBy: "\n")
        var rtlLines = 0
        var mixedLines = 0
        var unstable: [String] = []

        for line in lines where hasArabic(line) {
            rtlLines += 1
            if isMixedDirection(line) { mixedLines += 1 }
            let verdict = judge(line)
            if !verdict.stable { unstable.append(line) }
        }

        print("  lines with Nastaliq        : \(rtlLines)")
        print("  of those, mixed-direction  : \(mixedLines)")
        print("  direction-unstable         : \(unstable.count)")
        for line in unstable.prefix(5) {
            print("    ! \(annotate(line))")
            print("      LTR base reads: \(readableVisualString(line, base: .leftToRight))")
            print("      RTL base reads: \(readableVisualString(line, base: .rightToLeft))")
        }

        if rtlLines == 0 {
            check(false, "no Nastaliq found — nothing was verified")
        } else {
            check(unstable.isEmpty,
                  "all \(rtlLines) Nastaliq line(s) render identically in either base direction")
        }
    }
}

// MARK: - Byte checks

func bytes(_ paths: [String]) {
    for path in paths {
        let url = URL(fileURLWithPath: path)
        step("\(url.lastPathComponent) — encoding")
        guard let data = try? Data(contentsOf: url) else {
            check(false, "could not read the file")
            continue
        }

        check(data.prefix(3) != Data([0xEF, 0xBB, 0xBF]), "no UTF-8 byte-order mark")
        check(data.prefix(2) != Data([0xFF, 0xFE]) && data.prefix(2) != Data([0xFE, 0xFF]),
              "not UTF-16")

        guard let text = String(data: data, encoding: .utf8) else {
            check(false, "decodes as strict UTF-8")
            continue
        }
        check(true, "decodes as strict UTF-8 (\(data.count) bytes)")

        // Re-encoding has to give the same bytes back, or something in the
        // pipeline replaced a character it could not represent.
        check(Data(text.utf8) == data, "UTF-8 round-trips byte-for-byte")
        check(!text.unicodeScalars.contains { $0.value == 0xFFFD },
              "no U+FFFD replacement characters")

        // Nastaliq is stored decomposed or precomposed depending on who wrote
        // it; what matters is that the file is not a mix, which makes search
        // and diff behave unpredictably.
        check(text == text.precomposedStringWithCanonicalMapping
                || text == text.decomposedStringWithCanonicalMapping,
              "consistently normalised")

        var arabic = 0, devanagari = 0, latin = 0, isolates = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0600...0x06FF, 0x0750...0x077F, 0xFB50...0xFDFF, 0xFE70...0xFEFF:
                arabic += 1
            case 0x0900...0x097F: devanagari += 1
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            case 0x2066...0x2069, 0x200E, 0x200F: isolates += 1
            default: break
            }
        }
        print("  Arabic scalars: \(arabic)   Devanagari: \(devanagari)"
              + "   Latin: \(latin)   bidi controls: \(isolates)")
    }
}

// MARK: - Entry

let arguments = Array(CommandLine.arguments.dropFirst())
guard let mode = arguments.first else {
    print("usage: inspect-bidi selftest | report <file>... | bytes <file>...")
    exit(2)
}
let paths = Array(arguments.dropFirst())

switch mode {
case "selftest": selftest()
case "report":   report(paths)
case "bytes":    bytes(paths)
case "all":
    selftest()
    bytes(paths)
    report(paths)
default:
    print("unknown mode \(mode)")
    exit(2)
}

print("\n\u{001B}[1m== inspect-bidi result\u{001B}[0m")
print("  passed: \(pass)   failed: \(fail)")
exit(fail == 0 ? 0 : 1)
