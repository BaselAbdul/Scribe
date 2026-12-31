// Probes the exact reservation semantics of AssetInventory, because getting
// this wrong is what bricks the 5-slot global cap.
//
// Questions:
//   Q1 Does assetInstallationRequest(supporting:) implicitly reserve a locale
//      when that locale was NOT reserved beforehand?
//   Q2 If so, does calling it for 6 different unreserved locales exhaust the
//      5-slot cap and produce "Too many allocated locales"?
//   Q3 What does reserve(locale:) return when the locale is already reserved?
//   Q4 Does status(forModules:) really depend on the reservation state?
//
// SAFETY: this NEVER calls downloadAndInstall(), so no bytes are downloaded --
// important because the disk is tight. It only asks for the request object.
// Uninstalled locales are used so the request is non-nil: de_DE / de_AT /
// de_CH / zh_CN / zh_HK / zh_TW / yue_CN are the 7 supported-but-not-installed
// locales on this machine.
//
// Cleanup at exit is unconditional.

import Foundation
import Speech

@main
struct ReserveProbe {

    static func reserved() async -> [String] {
        await AssetInventory.reservedLocales.map(\.identifier).sorted()
    }

    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        print("=== RESERVATION SEMANTICS PROBE (no downloads) ===")
        print("timestamp: \(Date())")
        print("maximumReservedLocales: \(AssetInventory.maximumReservedLocales)")
        print(">>> reservedLocales AT STARTUP: \(await reserved())")

        let installed = Set(await SpeechTranscriber.installedLocales.map(\.identifier))
        let supported = await SpeechTranscriber.supportedLocales.map(\.identifier)
        let notInstalled = supported.filter { !installed.contains($0) }.sorted()
        print("supported=\(supported.count) installed=\(installed.count)")
        print("NOT installed (\(notInstalled.count)): \(notInstalled)")

        // ---- Q1/Q2: implicit reservation by assetInstallationRequest ----
        print("\n=== Q1/Q2: assetInstallationRequest WITHOUT reserving first ===")
        var loopFailed = false
        for tag in notInstalled {
            guard let loc = await SpeechTranscriber.supportedLocale(
                equivalentTo: Locale(identifier: tag)) else { continue }
            let t = SpeechTranscriber(locale: loc, preset: .transcription)
            let before = await reserved()
            do {
                let req = try await AssetInventory.assetInstallationRequest(supporting: [t])
                let after = await reserved()
                let grew = after.count > before.count
                print("  \(tag): request=\(req == nil ? "nil" : "NON-NIL")"
                    + " reserved \(before.count)->\(after.count)"
                    + (grew ? "  <-- IMPLICITLY RESERVED" : "  (no implicit reservation)"))
                if after != before { print("      now: \(after)") }
            } catch {
                loopFailed = true
                print("  \(tag): THREW -> \(error)")
                print("      reserved at failure: \(await reserved())")
                break
            }
        }
        print("  loop hit a hard failure: \(loopFailed)")
        print("  reservedLocales after Q1/Q2: \(await reserved())")

        // ---- Q3: reserve() return value when already reserved ----
        print("\n=== Q3: reserve(locale:) on an already-reserved locale ===")
        if let en = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: "en_US")) {
            // Clear space first so we do not trip the cap during this test.
            for l in await AssetInventory.reservedLocales {
                _ = await AssetInventory.release(reservedLocale: l)
            }
            print("  cleared; reserved=\(await reserved())")
            do {
                let first = try await AssetInventory.reserve(locale: en)
                print("  reserve(en_US) #1 -> \(first)   reserved=\(await reserved())")
                let second = try await AssetInventory.reserve(locale: en)
                print("  reserve(en_US) #2 -> \(second)   reserved=\(await reserved())")
                print("  => Bool means 'newly reserved', NOT 'success'")
            } catch {
                print("  reserve threw: \(error)")
            }

            // ---- Q4: status vs reservation ----
            print("\n=== Q4: status(forModules:) vs reservation state ===")
            let t = SpeechTranscriber(locale: en, preset: .transcription)
            print("  en_US reserved  -> status=\(await AssetInventory.status(forModules: [t]))")
            _ = await AssetInventory.release(reservedLocale: en)
            print("  en_US released  -> status=\(await AssetInventory.status(forModules: [t]))")
            print("  (en_US is in installedLocales either way: "
                + "\(await SpeechTranscriber.installedLocales.map(\.identifier).contains("en_US")))")

            // ---- Q2b: deliberately exhaust the cap with explicit reserves ----
            print("\n=== Q2b: explicit reserve() past the cap of "
                + "\(AssetInventory.maximumReservedLocales) ===")
            let victims = ["de_DE", "de_AT", "de_CH", "zh_CN", "zh_HK", "zh_TW", "yue_CN"]
            for tag in victims {
                guard let loc = await SpeechTranscriber.supportedLocale(
                    equivalentTo: Locale(identifier: tag)) else { continue }
                do {
                    let ok = try await AssetInventory.reserve(locale: loc)
                    print("  reserve(\(tag)) -> \(ok)  count=\(await reserved().count)")
                } catch {
                    print("  reserve(\(tag)) THREW -> \(error)")
                    print("      count at failure: \(await reserved().count)"
                        + " \(await reserved())")
                    break
                }
            }
        }

        // ---- unconditional cleanup ----
        print("\n=== FINAL CLEANUP (unconditional) ===")
        let held = await AssetInventory.reservedLocales
        print("reservedLocales before cleanup: \(held.map(\.identifier).sorted())")
        for l in held {
            print("  release(\(l.identifier)) -> "
                + "\(await AssetInventory.release(reservedLocale: l))")
        }
        let final = await reserved()
        print("reservedLocales FINAL: \(final)")
        print(final.isEmpty ? ">>> NO LEAK" : ">>> LEAK: \(final)")
    }
}
