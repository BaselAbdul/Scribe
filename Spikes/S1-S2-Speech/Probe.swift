// Read-only baseline probe. Takes NO locale reservations and installs nothing,
// so it is safe to run repeatedly.
//
// Captures the "before" side of both spikes: what is installed, what audio
// formats each locale reports, and whether the combined
// bestAvailableAudioFormat(compatibleWith: [en, hi, ur]) call returns nil while
// hi/ur assets are still missing.

import Foundation
import Speech
import AVFoundation

@main
struct Probe {

    static let asrAssetPath =
        "/System/Library/AssetsV2/com_apple_MobileAsset_UAF_Speech_AutomaticSpeechRecognition"

    static func mb(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576.0)
    }

    /// Recursive byte total of the on-disk ASR asset store. Used as the primary
    /// download-size measure because free-space deltas are polluted by
    /// unrelated OS activity and by purgeable space accounting.
    static func asrAssetBytes() -> Int64 {
        guard let e = FileManager.default.enumerator(
            at: URL(fileURLWithPath: asrAssetPath),
            includingPropertiesForKeys: [.fileAllocatedSizeKey, .isRegularFileKey]
        ) else { return -1 }
        var total: Int64 = 0
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.fileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileAllocatedSize ?? 0) }
        }
        return total
    }

    static func freeBytes() -> Int64 {
        let v = try? URL(fileURLWithPath: "/").resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return Int64(v?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    static func describe(_ f: AVAudioFormat?) -> String {
        guard let f else { return "nil" }
        return "\(Int(f.sampleRate))Hz ch=\(f.channelCount) "
            + "common=\(f.commonFormat.rawValue) interleaved=\(f.isInterleaved) "
            + "[\(f.settings[AVFormatIDKey] ?? "?")]"
    }

    static let tags = ["en_US", "hi_IN", "ur_IN", "mul_IN"]

    static func main() async {
        print("=== S1/S2 BASELINE PROBE (read-only) ===")
        print("timestamp: \(Date())")
        print("SpeechTranscriber.isAvailable: \(SpeechTranscriber.isAvailable)")
        print("maximumReservedLocales: \(AssetInventory.maximumReservedLocales)")
        print("reservedLocales: \(await AssetInventory.reservedLocales.map(\.identifier))")
        print("free (importantUsage): \(mb(freeBytes()))")
        print("ASR asset store: \(mb(asrAssetBytes()))")

        let supported = await SpeechTranscriber.supportedLocales
        let installed = await SpeechTranscriber.installedLocales
        print("\nsupportedLocales: count=\(supported.count)")
        print("  \(supported.map(\.identifier).sorted())")
        print("installedLocales: count=\(installed.count)")
        print("  \(installed.map(\.identifier).sorted())")

        // Resolve each tag through supportedLocale(equivalentTo:) because the
        // canonical identifier may differ from the tag we ask for.
        var resolved: [String: Locale] = [:]
        print("\n=== per-locale resolution / status / formats ===")
        for tag in tags {
            guard let loc = await SpeechTranscriber.supportedLocale(
                equivalentTo: Locale(identifier: tag)) else {
                print("  \(tag): NOT SUPPORTED")
                continue
            }
            resolved[tag] = loc
            let t = SpeechTranscriber(locale: loc, preset: .transcription)
            let status = await AssetInventory.status(forModules: [t])
            let formats = await t.availableCompatibleAudioFormats
            let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t])
            print("  \(tag) -> \(loc.identifier)")
            print("      status=\(status) selectedLocales=\(t.selectedLocales.map(\.identifier))")
            print("      availableCompatibleAudioFormats: \(formats.count)")
            for f in formats { print("        - \(describe(f))") }
            print("      bestAvailableAudioFormat(alone): \(describe(best))")
        }

        // The key S2 "before" measurement: combined en+hi+ur while hi/ur are
        // still uninstalled. Expected nil per prior observation.
        print("\n=== S2 BEFORE: combined bestAvailableAudioFormat ===")
        if let en = resolved["en_US"], let hi = resolved["hi_IN"], let ur = resolved["ur_IN"] {
            let mods: [any SpeechModule] = [
                SpeechTranscriber(locale: en, preset: .transcription),
                SpeechTranscriber(locale: hi, preset: .transcription),
                SpeechTranscriber(locale: ur, preset: .transcription),
            ]
            let combined = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: mods)
            print("  [en,hi,ur] -> \(describe(combined))")
        }

        print("\nreservedLocales at end: \(await AssetInventory.reservedLocales.map(\.identifier))")
        print("=== PROBE DONE (nothing reserved, nothing installed) ===")
    }
}
