// Standalone safety net: releases EVERY AssetInventory locale reservation and
// prints the resulting state. Kept as its own binary so it can be run even if
// S1/S2 crash mid-flight and leak reservations.
//
// Reservations are a process-external global resource capped at
// AssetInventory.maximumReservedLocales (5 on this machine). Leaking them
// produces "Too many allocated locales, 5 maximum" on the NEXT run, so this
// tool is the recovery path.

import Foundation
import Speech

@main
struct Cleanup {
    static func main() async {
        let before = await AssetInventory.reservedLocales
        print("reservedLocales BEFORE: \(before.map(\.identifier))")
        print("maximumReservedLocales: \(AssetInventory.maximumReservedLocales)")

        for locale in before {
            let ok = await AssetInventory.release(reservedLocale: locale)
            print("  release(\(locale.identifier)) -> \(ok)")
        }

        let after = await AssetInventory.reservedLocales
        print("reservedLocales AFTER: \(after.map(\.identifier))")
        print(after.isEmpty ? "CLEAN" : "STILL LEAKED: \(after.map(\.identifier))")
    }
}
