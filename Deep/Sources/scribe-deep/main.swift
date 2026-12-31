import FluidAudio
import Foundation
import ScribeCore

// scribe-deep transcribe --session <dir> --models <dir> --out <file>
// scribe-deep gold --gold <dir> --models <dir> --name <name> [--clips 01,02] [--library <dir>]
//
// Reads a finished recording and writes a DeepResult. It never changes the
// recording, never uses the network and never outlives the app that started it.
// Exit status: 0 done, 1 failed, 2 used wrongly.

setvbuf(stdout, nil, _IOLBF, 0)
ModelHub.offlineMode = true

func send(_ event: DeepEvent) {
    if let line = try? event.line() { print(line) }
}

let arguments = CommandLine.arguments
func value(_ flag: String) -> URL? {
    arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        .map { URL(fileURLWithPath: $0) }
}

exitWithParent()

switch arguments.dropFirst().first {
case "transcribe":
    guard let folder = value("--session"), let models = value("--models"), let output = value("--out"),
          let id = UUID(uuidString: folder.lastPathComponent) else { exit(2) }
    do {
        let session = try SessionStore(root: folder.deletingLastPathComponent()).load(id: id)
        send(.progress(stage: "loading", fraction: 0))
        var pass = DeepPass(session: session, folder: folder, models: models, engines: try await Engines.load(from: models)) { stage, fraction in
            send(.progress(stage: stage, fraction: fraction))
        }
        pass.keepsVoices = arguments.contains("--voices")
        let result = try await pass.run()
        try result.encoded().write(to: output, options: .atomic)
        for (stage, time) in result.stageSeconds.sorted(by: { $0.value > $1.value }) {
            note(String(format: "%@ %.1fs", stage, time))
        }
        send(.done)
    } catch {
        note("failed: \(type(of: error))")
        send(.failed(message: (error as? DeepFailure)?.message
            ?? "The transcript could not be improved, so the original was kept."))
        // Straight out, as at the end: see there.
        fflush(stdout)
        _exit(1)
    }
case "gold":
    guard let gold = value("--gold"), let models = value("--models"), arguments.count > 6,
          let at = arguments.firstIndex(of: "--name") else { exit(2) }
    do {
        try await GoldRun.run(gold, library: value("--library"), models: models, name: arguments[at + 1], only: value("--clips")?.lastPathComponent)
    } catch {
        note("failed: \(error)")
        fflush(stdout)
        _exit(1)
    }
default:
    exit(2)
}
// ggml frees its Metal device from a static destructor, and doing that while the
// GPU is still winding down aborts. Everything worth keeping is already on disk.
fflush(stdout)
_exit(0)
