import AVFoundation
import CoreMedia
import Foundation
import ScribeCore
import ScribeMind
import ScribeTranscribe

// Headless transcription harness.
//
// Drives the real `TranscriptionCoordinator` over an audio file and prints
// the transcript, the routing decisions and the measured timings. The GUI is
// what ships, but it can only be exercised at playback speed and hides the
// intermediate state, which makes it a poor place to debug routing. This runs
// the same code path in a few seconds.
//
// Usage: ScribeTxProbe <audio-file> [--engine-only]
//
// `--engine-only` skips whisper, which is useful for checking the Apple
// engine's phrase splitting and confidence values in isolation.
//
// `--lid-bench <truth.json>` runs the acoustic language-ID calibration instead
// of transcribing: it sweeps model and window length against known language
// boundaries and prints accuracy and inference cost for each combination. That
// is how the model and window length in `AcousticLanguageIdentifier` were
// chosen, so it is worth being able to re-run rather than only to read about.

@main
struct Probe {

    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let arguments = CommandLine.arguments

        // Ahead of the audio-file guard, because this mode synthesises its own
        // window and takes no recording.
        if arguments.contains("--exit-race") {
            await ExitRaceProbe.run(arguments: arguments)
        }

        if let mode = arguments.dropFirst().first, mode.hasPrefix("--meaning-") {
            do { if mode == "--meaning-create" { try await MeaningProbe.create() } else if mode == "--meaning-ask" { try await MeaningProbe.ask(URL(fileURLWithPath: arguments[2]), arguments.dropFirst(3).filter { $0 != "quick" }.map { URL(fileURLWithPath: $0) }) } else { try await MeaningProbe.real(URL(fileURLWithPath: arguments[2], isDirectory: true), arguments[3]) }; exit(0) } catch { print("failed: \(error)"); exit(1) }
        }

        // The gold set works on the library rather than on one file.
        if let mode = arguments.dropFirst().first, mode.hasPrefix("--gold-"), arguments.count > 2 {
            let folder = URL(fileURLWithPath: arguments[2], isDirectory: true)
            do {
                switch mode {
                case "--gold-export": try GoldSet.export(to: folder)
                case "--gold-score": try GoldSet.score(folder, name: arguments.count > 3 ? arguments[3] : "today")
                case "--gold-ear": try GoldSet.earRound(folder, old: arguments[3], new: arguments[4], name: arguments[5])
                case "--gold-echo": try GoldSet.echo(folder)
                case "--gold-judge": try await BlindJudge.run(folder, old: arguments[3], new: arguments[4])
                case "--gold-ear-result": GoldSet.earResult(folder)
                case "--gold-real": await GoldSet.measureReal(Int(arguments[2]) ?? 1)
                case "--gold-against": try await GoldSet.measureAgainst(folder, from: arguments.count > 3 ? Double(arguments[3]) ?? 60 : 60, seconds: arguments.count > 4 ? Double(arguments[4]) ?? 120 : 120)
                case "--gold-today": try await GoldSet.hearToday(folder, way: arguments.count > 3 ? arguments[3] : "today")
                default: print("unknown mode \(mode)"); exit(2)
                }
                exit(0)
            } catch {
                print("gold set failed: \(error)")
                exit(1)
            }
        }

        if let mode = arguments.dropFirst().first, mode.hasPrefix("--mind"), arguments.count > 2 {
            let url = URL(fileURLWithPath: arguments[2])
            do {
                if mode == "--mind-check" { MindProbe.check(url); exit(0) }
                if mode == "--mind-real" {
                    try await MindProbe.runReal(url, arguments.dropFirst(3).compactMap(UUID.init(uuidString:)))
                } else {
                    let given = arguments.dropFirst(2).filter { $0 != "joined" && !$0.contains("=") }
                    func file(_ name: String) -> URL? { arguments.first { $0.hasPrefix(name + "=") }.map { URL(fileURLWithPath: String($0.dropFirst(name.count + 1))) } }
                    try await MindProbe.run(given.filter { $0.hasSuffix(".txt") }.map { URL(fileURLWithPath: $0) }, model: given.first { !$0.hasSuffix(".txt") } ?? OllamaClient.defaultModel,
                                            together: arguments.contains("joined"), against: file("against"), record: file("record"), keep: file("keep"), rejudge: file("rejudge"))
                }
                exit(0)
            } catch {
                print("understanding failed: \((error as? MindError)?.explanation ?? "\(error)")")
                exit(1)
            }
        }

        guard arguments.count >= 2 else {
            print("usage: ScribeTxProbe <audio-file> [--engine-only] [--export <dir>] [--lid-bench <truth.json>]")
            exit(1)
        }
        let url = URL(fileURLWithPath: arguments[1])

        func value(_ flag: String) -> String? {
            guard let at = arguments.firstIndex(of: flag), arguments.count > at + 1 else { return nil }
            return arguments[at + 1]
        }

        // Sweeps the hysteresis over one or more clips whose true language
        // boundaries are known. Takes a directory holding <name>.wav next to
        // <name>.json rather than a single file, because the stray-word clip has
        // to be scored alongside the code-switched one for the result to mean
        // anything.
        if let directory = value("--lid-replay") {
            let base = URL(fileURLWithPath: directory)
            let names = value("--clips")?.split(separator: ",").map(String.init)
                ?? ["codeswitch", "stray"]
            let clips = names.map {
                (audio: base.appendingPathComponent("\($0).wav"),
                 truth: base.appendingPathComponent("\($0).json"))
            }
            await LanguageIDReplay.run(clips: clips,
                                       sweep: arguments.contains("--sweep"))
            exit(0)
        }

        // Compares the live capture plumbing against the file plumbing over the
        // same recording. Every language-ID number in the tree was measured on
        // the file path, and a real meeting only ever runs the live one.
        if arguments.contains("--lid-trace") {
            await LanguageIDTrace.run(audio: url,
                                      startupStallSeconds: value("--startup-stall")
                                        .flatMap(Double.init) ?? 0,
                                      verbose: arguments.contains("--verbose"))
            exit(0)
        }

        // Scores the abstention gates against spans whose language is known,
        // which is the only defensible way to decide whether a gate that rejects
        // half of a real meeting's windows is doing its job or miscalibrated.
        if let truth = value("--lid-calibrate") {
            await LanguageIDTrace.calibrate(audio: url,
                                            truth: URL(fileURLWithPath: truth))
            exit(0)
        }

        if let index = arguments.firstIndex(of: "--lid-bench"), arguments.count > index + 1 {
            let windows = value("--windows")?
                .split(separator: ",").compactMap { Double($0) } ?? [0.75, 1.0, 1.25, 1.5, 2.0, 3.0]
            await LanguageIDBench.run(audio: url,
                                      truth: URL(fileURLWithPath: arguments[index + 1]),
                                      windowLengths: windows,
                                      hopSeconds: value("--hop").flatMap(Double.init) ?? 0.25,
                                      modelFilter: value("--lid-model"))
            exit(0)
        }
        let engineOnly = arguments.contains("--engine-only")
        let exportDirectory = arguments.firstIndex(of: "--export").flatMap { index in
            arguments.count > index + 1 ? URL(fileURLWithPath: arguments[index + 1]) : nil
        }

        guard #available(macOS 26, *) else {
            print("needs macOS 26 for SpeechAnalyzer")
            exit(1)
        }

        print("=== ScribeTxProbe ===")
        print("file: \(url.path)")

        // A throwaway defaults domain so the probe cannot inherit or disturb
        // whatever the app is currently configured to do.
        let defaults = UserDefaults(suiteName: "com.scribe.app.probe")!
        defaults.removePersistentDomain(forName: "com.scribe.app.probe")
        let settings = Settings(defaults: defaults)
        settings.scriptPreference = .urduNastaliq
        settings.languageSwitchAgreements = 2
        if engineOnly { settings.whisperModelID = "none" }

        let coordinator = TranscriptionCoordinator(settings: settings)
        let started = Date()
        let segments = await coordinator.transcribeAudioFile(url, source: .microphone)
        let wall = Date().timeIntervalSince(started)

        print("\n=== transcript (\(segments.count) segments) ===")
        for segment in segments {
            let confidence = segment.confidence.map { String(format: "%.3f", $0) } ?? "  -  "
            var flags: [String] = []
            if segment.isLanguageAmbiguous { flags.append("ambiguous") }
            if !segment.isInNativeScript { flags.append("NOT-NATIVE") }
            let flagText = flags.isEmpty ? "" : "  [" + flags.joined(separator: ",") + "]"
            print(String(format: "[%6.2f -> %6.2f] %-6@ %-11@ conf=%@%@",
                         segment.startMediaTime, segment.endMediaTime,
                         segment.language?.badgeLabel ?? "?",
                         segment.script.rawValue, confidence, flagText))
            print("    \(segment.text)")
            if let romanized = segment.romanizedText {
                print("    was: \(romanized)")
            }
        }

        let metrics = coordinator.metrics
        print("\n=== switches ===")
        if metrics.switches.isEmpty {
            print("  none")
        }
        for change in metrics.switches {
            print(String(format: "  %-8@ -> %-8@  speaker switched at %6.2fs, committed at %6.2fs (%.2fs of speech, via %@)",
                         change.from, change.to,
                         change.speakerSwitchedAtMediaTime,
                         change.committedAtMediaTime,
                         change.speechSecondsToCommit,
                         change.trigger))
        }

        print("\n=== metrics ===")
        print("  apple results (incl. volatile): \(metrics.appleResults)")
        // Read from the metrics rather than from `isLanguageIDActive`, which is
        // correctly false by now: the model is unloaded during teardown, and this
        // runs after the transcript has been finished.
        print("  routed acoustically           : \(metrics.languageIDWindows > 0)")
        print("  language ID windows           : \(metrics.languageIDWindows) "
              + "(\(metrics.languageIDAbstentions) abstained)")
        if metrics.languageIDWindows > 0 {
            print(String(format: "  language ID mean inference    : %.1f ms",
                         metrics.languageIDMeanSeconds * 1000))
        }
        print("  whisper inferences            : \(metrics.whisperInferences)")
        if metrics.whisperInferences > 0 {
            print(String(format: "  whisper mean                  : %.3fs", metrics.whisperMeanSeconds))
            print(String(format: "  whisper total                 : %.2fs", metrics.whisperTotalSeconds))
        }
        print("  dropped audio frames          : \(metrics.droppedAudioFrames)")
        print(String(format: "  wall clock for the whole run  : %.2fs", wall))

        let scripts = Dictionary(grouping: segments, by: \.script)
            .mapValues(\.count)
            .map { "\($0.key.rawValue)=\($0.value)" }
            .sorted()
        print("  scripts                       : \(scripts.joined(separator: " "))")
        let stragglers = segments.filter { !$0.isInNativeScript }.count
        print("  segments not in native script : \(stragglers)")

        let routingLog = coordinator.routingLog
        if !routingLog.isEmpty {
            print("\n=== register decisions ===")
            for line in routingLog { print("  \(line)") }
        }

        if let directory = exportDirectory {
            print("\n=== export ===")
            var session = Session(title: "Probe export")
            session.transcript = segments
            session.duration = segments.last?.endMediaTime ?? 0
            let exporter = TranscriptExporter(scriptPreference: .urduNastaliq)
            for format in TranscriptExportFormat.allCases {
                do {
                    let url = try exporter.write(segments, session: session,
                                                 format: format, to: directory)
                    let bytes = try Data(contentsOf: url)
                    let text = String(decoding: bytes, as: UTF8.self)
                    // Asserting on the raw bytes, not on a decoded string: the
                    // point is that the file itself holds UTF-8 Nastaliq rather
                    // than escapes that merely decode back to it.
                    let hasUrduBytes = segments
                        .filter { $0.script == .arabic }
                        .allSatisfy { bytes.range(of: Data($0.text.utf8)) != nil }
                    print(String(format: "  %-10@ %7d bytes  urdu-as-utf8=%@  %@",
                                 format.rawValue, bytes.count,
                                 hasUrduBytes ? "yes" : "NO",
                                 url.lastPathComponent))
                    _ = text
                } catch {
                    print("  \(format.rawValue): FAILED \(error)")
                }
            }
        }

        let reserved = await coordinator.systemReservedLocaleIdentifiers()
        print("  reservedLocales after teardown: \(reserved)")
        exit(0)
    }
}
