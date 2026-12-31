import Foundation
import ScribeCore
import ScribeTranscribe

/// Kills the process while whisper inference is in flight, which is the exact
/// shape of a user quitting Scribe mid-meeting.
///
/// The bug this exists for: `exit()` runs C++ static destructors, and ggml
/// registers one for its process-global Metal device registry — a
/// `std::vector<std::unique_ptr<ggml_metal_device>>`. Destroying it frees the
/// Metal device, its command queues and its resource sets out from under any
/// thread still inside `whisper_encode_internal` or `whisper_decode_internal`,
/// which then walks freed tensor buffers in ggml's backend scheduler and
/// dereferences whatever is now at those addresses.
///
/// Two threads therefore race on the way out and either can lose:
///
/// * the inference thread faults first, and the report is `SIGSEGV` at a wild
///   address inside `ggml_backend_sched_backend_id_from_cur`;
/// * the exiting thread gets there first, ggml's own assertion in
///   `ggml_metal_rsets_free` notices resources are still outstanding, and the
///   report is `SIGABRT` from `ggml_abort`.
///
/// Both are the same defect. This harness reproduces it on demand instead of
/// waiting for it to happen to the user, and is the regression check for the
/// fix: `--fixed` routes the exit through `ProcessExit`, which is what the app
/// now does everywhere.
enum ExitRaceProbe {

    static func run(arguments: [String]) async -> Never {
        func value(_ flag: String) -> String? {
            guard let at = arguments.firstIndex(of: flag), arguments.count > at + 1 else { return nil }
            return arguments[at + 1]
        }

        let delay = value("--delay").flatMap(Double.init) ?? 0.6
        let useFixedExit = arguments.contains("--fixed")
        let alsoTranscribe = arguments.contains("--with-transcription")
        let status = value("--status").flatMap(Int32.init) ?? 0

        // Which of the two `atexit` orderings to exercise, for the arm of this
        // that tests `ProcessExit.interceptNormalExit` rather than a direct
        // call. `early` is what the app used to do — install at launch, before
        // any inference — and it does not work, because ggml registers its own
        // destructor lazily when the Metal device is first created rather than
        // when dyld loads the framework. Registering first means running last.
        let intercept = value("--intercept") ?? "none"
        if intercept == "early" { ProcessExit.interceptNormalExit() }

        let models = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scribe/Models", isDirectory: true)

        let identifier = AcousticLanguageIdentifier(
            model: .tiny,
            modelURL: models.appendingPathComponent(LanguageIDModel.tiny.fileName))
        do {
            try await identifier.prepare()
        } catch {
            print("exit-race: cannot load the language-ID model: \(error)")
            exit(2)
        }
        print("exit-race: language-ID model loaded")

        // After a real inference, so the Metal device — and therefore ggml's
        // destructor registration — certainly exists by now.
        if intercept == "late" {
            _ = try? await identifier.identify(
                samples: [Float](repeating: 0.01, count: Int(TranscriptionAudioFormat.sampleRate * 0.5)),
                startMediaTime: 0)
            ProcessExit.interceptNormalExit()
        }

        // The second context, so the run also covers two whisper contexts
        // submitting graphs to the same Metal device at once.
        var engine: WhisperEngine?
        if alsoTranscribe {
            do {
                let whisper = try await WhisperEngine.make(source: .microphone)
                try await whisper.prepare(languages: [Locale(identifier: "en_US")])
                engine = whisper
                print("exit-race: transcription model loaded")
            } catch {
                print("exit-race: no transcription model (\(error)); language ID only")
            }
        }

        // 1.5 s at 16 kHz, which is the window length the app ships. The
        // content is irrelevant to the crash — the encoder pass costs the same
        // for noise as for speech — but a flat buffer would be gated out as
        // silence by any caller-side check, so this is voiced-looking.
        let sampleCount = Int(TranscriptionAudioFormat.sampleRate * 1.5)
        var window = [Float](repeating: 0, count: sampleCount)
        for index in 0..<sampleCount {
            let t = Double(index) / TranscriptionAudioFormat.sampleRate
            window[index] = Float(0.2 * sin(2 * .pi * 220 * t) + 0.05 * sin(2 * .pi * 1310 * t))
        }
        let samples = window

        let detections = Counter()

        let detector = Task.detached(priority: .userInitiated) {
            var start = 0.0
            while !Task.isCancelled {
                _ = try? await identifier.identify(samples: samples, startMediaTime: start)
                await detections.increment()
                start += 1.5
            }
        }

        var transcriber: Task<Void, Never>?
        if let engine {
            transcriber = Task.detached(priority: .userInitiated) {
                var start = 0.0
                while !Task.isCancelled {
                    let utterance = Utterance(samples: samples,
                                              startMediaTime: start,
                                              source: .microphone)
                    _ = try? await engine.transcribe(utterance, language: .english)
                    start += 1.5
                }
            }
        }

        // Let real GPU work get going before pulling the rug out. Exiting
        // before the first graph is allocated proves nothing.
        try? await Task.sleep(for: .seconds(delay))
        let ran = await detections.value
        print("exit-race: \(ran) detection(s) completed; exiting via "
              + (useFixedExit ? "ProcessExit.now" : "exit()") + " with inference in flight")
        fflush(stdout)

        _ = detector
        _ = transcriber

        if useFixedExit {
            ProcessExit.now(status)
        } else {
            exit(status)
        }
    }
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}
