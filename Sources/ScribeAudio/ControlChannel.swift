// macOS only, in full. The channel drives verification by watching a marker
// file in ~/Documents/Scribe, which on iOS is a per-app container no script can
// reach, and half its commands (system-audio rebuild, simulated sleep/wake,
// input device selection) name capabilities the iOS build does not have.
#if os(macOS)

import Foundation
import os
import ScribeCore
import ScribeTranscribe

/// File-based control channel: lets the recorder be driven by a script.
///
/// Off unless the marker file `~/Documents/Scribe/.enable-remote-control`
/// exists, because anything that can start a recorder is a privacy-relevant
/// capability and should not be reachable by default.
///
/// It exists for two reasons. First, it is how the end-to-end verification is
/// driven: a GUI recorder is otherwise untestable without Accessibility
/// permissions. Second, it makes Scribe scriptable from shell, Shortcuts or
/// Automator, which is genuinely useful for a meeting recorder.
///
/// Protocol: write one command per line to `.command`; the file is truncated
/// once consumed. Current state is mirrored to `.status.json` every tick.
@MainActor
final class ControlChannel {

    private let log = Logger(subsystem: "com.scribe.app", category: "ControlChannel")
    private weak var engine: RecordingEngine?
    private let directory: URL
    private var timer: Timer?

    /// Whether the channel is actually running.
    ///
    /// Reports what started rather than what the marker says, so a marker that
    /// was rejected as stale cannot make the app claim to be scriptable when
    /// nothing is listening for commands.
    private(set) var isEnabled = false

    /// How recently the marker must have been touched to be honoured.
    ///
    /// A leftover marker has broken this app twice: once by starving the main
    /// thread with a status write four times a second, and once by crash-looping
    /// every launch. Both times it had been abandoned by a test run that never
    /// cleaned up, and a run killed with `kill -9` cannot clean up however
    /// carefully its trap is written — so the app has to stop trusting an old
    /// marker on its own account. A harness touches the marker immediately
    /// before launching, so this costs a correct one nothing while bounding how
    /// long a forgotten one stays dangerous.
    private static let markerValidity: TimeInterval = 15 * 60

    private var markerURL: URL { directory.appendingPathComponent(".enable-remote-control") }
    private var commandURL: URL { directory.appendingPathComponent(".command") }
    private var statusURL: URL { directory.appendingPathComponent(".status.json") }

    init(engine: RecordingEngine, directory: URL) {
        self.engine = engine
        self.directory = directory
    }

    /// Starts the channel if a live marker says to, and never fails in a way
    /// the app can notice.
    ///
    /// This is called from `RecordingEngine.init`, which is early enough on the
    /// launch path that there is no window yet and no banner to report into. A
    /// failure here therefore does not present as a broken feature; it presents
    /// as an app that vanishes on double-click with nothing on screen to say
    /// why. That has happened — the status writer read a controller `init` had
    /// not assigned yet and trapped on the implicit unwrap — so this path is
    /// now built on the assumption that it will go wrong again.
    ///
    /// Two structural things prevent a repeat, and neither is a `catch`. A
    /// Swift trap is not catchable: there is no `try` that makes a nil unwrap
    /// or an array overrun survivable, so error handling is not what buys
    /// safety here. What buys it is that nothing in this method reads engine
    /// state synchronously — the first status write is deferred to the next
    /// turn of the main loop, by which point `init` has returned and every
    /// property is assigned — and that the state it eventually reads is read
    /// through optionals rather than unwrapped. Everything that can genuinely
    /// throw is handled, and any failure leaves the channel off rather than
    /// half-started.
    func startIfEnabled() {
        guard shouldEnable() else { return }
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
        } catch {
            log.error("""
                control channel disabled: cannot create \(self.directory.path, privacy: .public) \
                — \(error.localizedDescription, privacy: .public)
                """)
            return
        }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        isEnabled = true
        log.info("control channel enabled at \(self.commandURL.path, privacy: .public)")
        // Deferred rather than called here: see above. This is the line that
        // crashed the app when it ran synchronously.
        Task { @MainActor [weak self] in self?.writeStatus() }
    }

    /// Whether the marker exists and is recent enough to act on.
    private func shouldEnable() -> Bool {
        let path = markerURL.path
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard let modified = attributes?[.modificationDate] as? Date else {
            log.error("""
                ignoring the remote-control marker: its date cannot be read, so \
                whether it was left behind cannot be judged
                """)
            return false
        }
        let age = Date().timeIntervalSince(modified)
        guard age <= Self.markerValidity else {
            log.error("""
                ignoring a remote-control marker \(Int(age / 60), privacy: .public) minutes old. \
                Touch \(path, privacy: .public) to use the control channel, or delete it.
                """)
            return false
        }
        return true
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        consumeCommands()
        writeStatus()
    }

    private func consumeCommands() {
        guard let data = try? Data(contentsOf: commandURL),
              let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try? Data().write(to: commandURL)          // consume before acting

        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            apply(line)
        }
    }

    private func apply(_ command: String) {
        guard let engine else { return }
        let parts = command.split(separator: "=", maxSplits: 1).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let name = parts[0].lowercased()
        let value = parts.count > 1 ? parts[1] : nil
        log.info("command: \(command)")

        switch name {
        case "start":   engine.start()
        case "pause":   engine.pause()
        case "resume":  engine.resume()
        case "stop":    engine.stop()
        case "quit":
            engine.stop()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                NSApplicationTerminate()
            }
        case "segment":
            if let v = value.flatMap(Double.init) { engine.settings.segmentDuration = v }
        case "timer":
            if let v = value, v != "off", let seconds = Double(v), seconds > 0 {
                engine.settings.autoStopAfter = seconds
            } else {
                engine.settings.autoStopAfter = nil
            }
        case "alwayslistening":
            switch value {
            case "off", .none:  engine.alwaysListening.turnOff()
            case "pause":       engine.alwaysListening.pause()
            case "resume":      engine.alwaysListening.resume()
            case "retention":   Task { await engine.alwaysListening.runRetention() }
            default:            engine.alwaysListening.turnOn()
            }
        case "splitsilence":
            if let v = value.flatMap(Double.init) {
                engine.settings.alwaysListeningSplitSilence = v
            }
        case "retentiondays":
            if let v = value.flatMap(Int.init) {
                engine.settings.alwaysListeningRetentionDays = v
            }
        case "mic":
            engine.settings.micEnabled = (value != "off")

        // The manual mute, and the thing the safety verification is built on.
        // `mute=on` mid-recording has to leave the recording running and the
        // system-audio track unbroken, and that is asserted from a script
        // against the status file rather than by watching a meter.
        case "mute":
            switch value {
            case "off":     engine.setMicrophoneMuted(false)
            case "toggle":  engine.toggleMicrophoneMute()
            case "mirror":  engine.setMicrophoneMuted(true, source: .mirrored)
            case "status", .none:
                log.notice("""
                    mute: muted=\(engine.isMicrophoneMuted, privacy: .public) \
                    source=\(engine.muteSource?.rawValue ?? "none", privacy: .public)
                    """)
            default:        engine.setMicrophoneMuted(true)
            }
        case "system":
            engine.settings.systemAudioEnabled = (value != "off")
        case "transcribe":
            engine.settings.liveTranscriptionEnabled = (value != "off")
        case "transcribesource":
            if let value, let source = AudioSource(rawValue: value) {
                engine.settings.transcriptionSource = source
            }
        case "script":
            if let value, let preference = ScriptPreference(rawValue: value) {
                engine.settings.scriptPreference = preference
            }
        case "pinlanguage":
            if let value, value != "off", let language = TranscriptLanguage(rawValue: value) {
                engine.transcription.pinLanguage(language)
            } else {
                engine.transcription.pinLanguage(nil)
            }
        case "retranscribe":
            if let value, let id = UUID(uuidString: value) {
                Task { @MainActor in await engine.transcribeSession(id) }
            }
        case "pane":
            if let value { engine.settings.selectedPane = PaneMigration.pane(for: value) }

        // Mirrors the settings toggle, for the same reason the export commands
        // exist: the calendar permission prompt can only be raised from that
        // toggle, and scripting a real toggle needs Accessibility permission
        // that this app has gone out of its way never to require. The point of
        // the verification is that the permission path behaves, not that
        // AppKit can flip a switch.
        case "calendar":
            switch value {
            case "off":
                engine.settings.calendarNaming = false
            case "status", .none:
                break
            default:
                engine.settings.calendarNaming = true
                Task { @MainActor in await engine.requestCalendarAccess() }
            }
            log.notice("""
                calendar naming=\(engine.settings.calendarNaming, privacy: .public) \
                access=\(engine.calendarTitles.access.rawValue, privacy: .public)
                """)

        // Starts and stops the repair run that would otherwise need the toolbar
        // button. Worth having beyond verification: this run takes twenty
        // minutes over the whole library, and being able to stop it from
        // outside the interface is the difference between interrupting it and
        // killing the app mid-write.
        case "bulkrepair":
            switch value {
            case "stop":
                engine.stopBulkRetranscription()
            case "status", .none:
                log.notice("""
                    bulk repair: \(engine.oneSidedSessions.count, privacy: .public) \
                    one-sided recording(s); running=\(engine.bulkProgress != nil, privacy: .public)
                    """)
            default:
                engine.startBulkRetranscription()
            }

        // Answers a meeting offer, for the reason above: the answer arrives
        // through a banner button or a notification action, and neither can be
        // pressed without Accessibility. The *detection* being verified is
        // still entirely real — a genuine conferencing process opening the
        // microphone — only the press is scripted.
        case "meetingoffer":
            guard let offer = engine.meetingOffer else {
                log.notice("meeting offer: none pending")
                break
            }
            log.notice("""
                meeting offer: answering \(value ?? "later", privacy: .public) \
                for \(offer.call.bundleIdentifier, privacy: .public)
                """)
            switch value {
            case "record": engine.acceptMeetingOffer()
            case "never":  engine.declineMeetingOfferAndSilenceApp()
            // Reading the state must not answer it. An earlier version let
            // "status" fall through to the decline below, which dismissed the
            // very offer the run was about to test against.
            case "status": break
            default:       engine.declineMeetingOffer()
            }

        // Answers the proposal to stop, and configures the policy behind it.
        // Same reasoning as `meetingoffer`: the answer arrives through a banner
        // button or a notification action, neither of which can be pressed
        // without Accessibility permission this app has gone out of its way
        // never to require. The detection being verified is entirely real.
        case "autostop":
            switch value {
            case "off":       engine.settings.meetingAutoStop = .off
            case "ask":       engine.settings.meetingAutoStop = .ask
            case "warnonly":  engine.settings.meetingAutoStop = .warnOnly
            case "automatic": engine.settings.meetingAutoStop = .automatic
            case "stop":      engine.acceptMeetingEndOffer()
            case "keep":      engine.declineMeetingEndOffer()
            // Puts the warning on screen without a meeting having to end, so
            // the banner, the menu bar and the notification can be looked at.
            // The alternative is waiting out a real call to see whether three
            // surfaces agree, which is not a thing anyone will do twice.
            case "offer":     engine.raiseSyntheticMeetingEndOffer()
            case "status", .none:
                log.notice("""
                    auto-stop: policy=\(engine.settings.meetingAutoStop.rawValue, privacy: .public) \
                    eligible=\(engine.isAutoStopEligible, privacy: .public) \
                    offer=\(engine.meetingEndOffer != nil, privacy: .public) \
                    remaining=\(engine.meetingEndCountdownRemaining.map { String(Int($0)) } ?? "-", privacy: .public)
                    """)
            default:
                if let seconds = value.flatMap(Double.init), seconds > 0 {
                    engine.settings.meetingAutoStopGrace = seconds
                }
            }

        case "autostopcountdown":
            if let seconds = value.flatMap(Double.init), seconds > 0 {
                engine.settings.meetingAutoStopCountdown = seconds
            }

        // MARK: Export
        //
        // Driven from here rather than through the save panel because a modal
        // NSSavePanel needs Accessibility permission to script, and the point
        // of the export verification is to prove the *writer* is correct on
        // real session data, not to prove AppKit can open a dialog.
        case "export", "exportseparate":
            if let value, let id = UUID(uuidString: value) {
                let layout: AudioExportLayout = name == "exportseparate"
                    ? .separateTracks : .mixed
                Task { @MainActor in
                    let export = await engine.exportCombined(id, layout: layout)
                    self.writeExportResult(export, named: "export-result")
                }
            }
        case "exportaudio":
            if let value, let id = UUID(uuidString: value) {
                Task { @MainActor in
                    _ = await engine.exportAudio(id, layout: .mixed)
                }
            }

        // MARK: Hardening
        case "scanrecovery":
            engine.scanForRecoverableSessions()
        case "recover":
            Task { @MainActor in await engine.recoverAllSessions() }
        case "rebuildtap":
            // Stands in for the aggregate-device rebuild that a real output
            // device change triggers, so the code path can be exercised
            // without physically unplugging anything. The real headphone test
            // is still run separately; this makes the failure mode
            // reproducible.
            engine.rebuildSystemAudio()
        case "micevent":
            if let value { engine.simulateMicrophoneEvent(value) }
        case "simulatesleep":
            engine.simulateSystemSleep()
        case "simulatewake":
            engine.simulateSystemWake()
        case "dumpteardown":
            writeTeardownDump(named: value ?? "teardown")
        case "dumpgate":
            // The frames the listening gate actually measured. This is how the
            // speech floor gets calibrated against a real microphone instead of
            // against synthesised silence, which is the mistake the current
            // value inherited.
            writeGateDump(named: value ?? "gate")
        case "awaitfinalisation":
            // Verification needs a finished transcript to assert on, and stop no
            // longer waits for one. Nothing in normal use calls this.
            Task { @MainActor in
                await engine.awaitTranscriptFinalisation()
                self.writeStatus()
            }
        case "dumptranscript":
            // Writes the live transcript, its per-segment language tags and
            // the measured switch and inference timings to a JSON file. This
            // is how Scripts/verify-transcription.sh gets at numbers that only
            // exist inside a running GUI process.
            writeTranscriptDump(named: value ?? "transcript")
        default:
            log.error("unknown command: \(command)")
        }
    }

    /// The manifest of a finished export, so the verification can assert on
    /// what the app itself believes it wrote rather than only on the files.
    private func writeExportResult(_ export: CombinedExport?, named name: String) {
        let url = directory.appendingPathComponent("\(name).json")
        struct Result: Encodable {
            let succeeded: Bool
            let directory: String?
            let files: [ExportedFile]
            let error: String?
        }
        let result = Result(succeeded: export != nil,
                            directory: export?.directory.path,
                            files: export?.files ?? [],
                            error: engine?.lastError)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(result) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Everything needed to prove teardown released what it took.
    ///
    /// `reservedLocales` is read back from `AssetInventory`, not from Scribe's
    /// own bookkeeping — the whole reason the reservation manager exists is
    /// that the system's view and a process's view disagree, and only the
    /// system's is evidence.
    private func writeTeardownDump(named name: String) {
        guard let engine else { return }
        let url = directory.appendingPathComponent("\(name).json")
        Task { @MainActor in
            struct Dump: Encodable {
                let reservedLocales: [String]
                let leakedAggregateDevices: [String]
                let state: String
                let systemAudioActive: Bool
                let tapRebuilds: Int
                let sleepWakeCycles: Int
                let inputDeviceChanges: Int
                let recoverableSessions: Int
                let openFileDescriptors: Int
                let residentBytes: UInt64
            }
            let dump = Dump(
                reservedLocales: await engine.transcription.systemReservedLocaleIdentifiers(),
                leakedAggregateDevices: AudioDevices.leakedScribeAggregateUIDs(),
                state: engine.state.rawValue,
                systemAudioActive: engine.systemAudioActive,
                tapRebuilds: engine.outputDeviceChanges,
                sleepWakeCycles: engine.sleepWakeCycles,
                inputDeviceChanges: engine.inputDeviceChanges,
                recoverableSessions: engine.recoverableSessions.count,
                openFileDescriptors: ProcessDiagnostics.openFileDescriptorCount(),
                residentBytes: ProcessDiagnostics.residentBytes())
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(dump) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Every frame energy the gate has measured recently, with the bar each was
    /// judged against.
    ///
    /// Read through an optional for the same reason `writeStatus` is: this is
    /// diagnostic plumbing, and diagnostic plumbing does not get to take the
    /// app down.
    private func writeGateDump(named name: String) {
        guard let listening: AlwaysListeningController = engine?.alwaysListening else { return }
        let url = directory.appendingPathComponent("\(name).json")
        struct Dump: Encodable {
            let mode: String
            let noiseFloor: Double
            let speechThreshold: Double
            let absoluteSpeechFloor: Double
            let speechFloorMultiple: Double
            let frameSeconds: TimeInterval
            let samples: [AlwaysListeningController.EnergySample]
        }
        // Named from the tuning rather than copied, so a dump can never
        // describe a bar the running app is not using.
        let tuning = AlwaysListeningTuning()
        let dump = Dump(mode: String(describing: listening.mode),
                        noiseFloor: listening.noiseFloor,
                        speechThreshold: listening.speechThreshold,
                        absoluteSpeechFloor: tuning.absoluteSpeechFloor,
                        speechFloorMultiple: tuning.speechFloorMultiple,
                        frameSeconds: tuning.frameSeconds,
                        samples: listening.recentEnergySamples())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(dump) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func writeTranscriptDump(named name: String) {
        guard let engine else { return }
        let coordinator = engine.transcription
        let url = directory.appendingPathComponent("\(name).json")
        Task { @MainActor in
            let dump = TranscriptDump(
                state: coordinator.state.rawValue,
                committedLanguage: coordinator.committedLanguage.rawValue,
                pinnedLanguage: coordinator.pinnedLanguage?.rawValue,
                lastError: coordinator.lastError,
                statusMessage: coordinator.statusMessage,
                lastRoutingRationale: coordinator.lastRoutingRationale,
                routingLog: coordinator.routingLog,
                reservedLocales: await coordinator.systemReservedLocaleIdentifiers(),
                metrics: coordinator.metrics,
                segments: coordinator.segments.map(TranscriptDump.Segment.init))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(dump) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Verification-facing view of the transcript.
    ///
    /// Deliberately a separate shape from `TranscriptSegment`: it carries the
    /// derived facts a test wants to assert on — the Unicode script actually
    /// used, whether the text reached native script — rather than making the
    /// shell script recompute them.
    private struct TranscriptDump: Encodable {
        let state: String
        let committedLanguage: String
        let pinnedLanguage: String?
        let lastError: String?
        let statusMessage: String?
        let lastRoutingRationale: String?
        let routingLog: [String]
        let reservedLocales: [String]
        let metrics: TranscriptionCoordinator.Metrics
        let segments: [Segment]

        struct Segment: Encodable {
            let text: String
            let romanizedText: String?
            let start: TimeInterval
            let end: TimeInterval
            let language: String?
            let localeIdentifier: String?
            let script: String
            let isInNativeScript: Bool
            let confidence: Double?
            let languageConfidence: Double?
            let isLanguageAmbiguous: Bool
            let isLanguageOverridden: Bool
            let source: String
            let engine: String?

            init(_ segment: TranscriptSegment) {
                text = segment.text
                romanizedText = segment.romanizedText
                start = segment.startMediaTime
                end = segment.endMediaTime
                language = segment.language?.rawValue
                localeIdentifier = segment.localeIdentifier
                script = segment.script.rawValue
                isInNativeScript = segment.isInNativeScript
                confidence = segment.confidence
                languageConfidence = segment.languageConfidence
                isLanguageAmbiguous = segment.isLanguageAmbiguous
                isLanguageOverridden = segment.isLanguageOverridden
                source = segment.source.rawValue
                engine = segment.engineIdentifier
            }
        }
    }

    private func writeStatus() {
        guard let engine else { return }
        // Read through an optional, deliberately. `alwaysListening` is an
        // implicitly unwrapped property on the engine, and reading it as
        // though it were always there is exactly what crash-looped the app:
        // this method is reachable from `RecordingEngine.init`, which had not
        // assigned it yet, so the implicit unwrap trapped and the process died
        // 0.35 s into every launch with no window and no message. Diagnostic
        // plumbing does not get to take the app down, so it asks rather than
        // assumes.
        let listening: AlwaysListeningController? = engine.alwaysListening
        let status = Status(
            state: engine.state.rawValue,
            mediaElapsed: engine.mediaElapsed,
            wallElapsed: engine.wallElapsed,
            remaining: engine.remaining,
            micLevel: engine.micLevel,
            systemLevel: engine.systemLevel,
            micCallbacks: engine.micCallbacks,
            systemTapCallbacks: engine.systemTapCallbacks,
            systemAudioActive: engine.systemAudioActive,
            sessionID: engine.currentSession?.id.uuidString,
            sessionCount: engine.sessions.count,
            availableBytes: engine.diskGuard.availableBytes,
            diskLevel: String(describing: engine.diskGuard.level),
            segmentDuration: engine.settings.segmentDuration,
            lastError: engine.lastError,
            statusMessage: engine.statusMessage,
            transcriptionState: engine.transcription.state.rawValue,
            isFinalisingTranscript: engine.isFinalisingTranscript,
            finalisingDescription: engine.finalisingDescription,
            transcriptSegments: engine.transcription.segments.count,
            committedLanguage: engine.transcription.committedLanguage.rawValue,
            languageSwitches: engine.transcription.metrics.switches.count,
            whisperInferences: engine.transcription.metrics.whisperInferences,
            whisperMeanSeconds: engine.transcription.metrics.whisperMeanSeconds,
            pendingWhisperJobs: engine.transcription.metrics.pendingWhisperJobs,
            reprocessingProgress: engine.transcription.reprocessingProgress,
            transcriptionError: engine.transcription.lastError,
            recoverableSessions: engine.recoverableSessions.count,
            isRecovering: engine.isRecovering,
            isPausedForSleep: engine.isPausedForSleep,
            sleepWakeCycles: engine.sleepWakeCycles,
            tapRebuilds: engine.outputDeviceChanges,
            inputDeviceChanges: engine.inputDeviceChanges,
            micRestarts: engine.micRestarts,
            micMuted: engine.isMicrophoneMuted,
            micMuteSource: engine.muteSource?.rawValue,
            micCaptureLive: engine.isMicrophoneCaptureLive,
            micRecoveries: engine.micRecoveries,
            micGaps: engine.microphoneGaps.count,
            meetingApp: engine.meetingBeingRecorded?.bundleIdentifier,
            meetingAppHoldingMic: engine.isMeetingAppUsingMicrophone,
            autoStopEligible: engine.isAutoStopEligible,
            meetingEndOffer: engine.meetingEndOffer != nil,
            leakedAggregateDevices: AudioDevices.leakedScribeAggregateUIDs().count,
            residentBytes: ProcessDiagnostics.residentBytes(),
            openFileDescriptors: ProcessDiagnostics.openFileDescriptorCount(),
            lastExport: engine.lastExportSummary,
            // "unavailable" rather than "off", because a mode that cannot be
            // read is not the same fact as a mode that is not running, and a
            // status file that conflated them would send whoever is reading it
            // looking in the wrong place. The microphone reads closed in that
            // case, which is not a guess: no controller exists to have opened
            // one.
            alwaysListeningMode: listening.map { String(describing: $0.mode) } ?? "unavailable",
            alwaysListeningMicOpen: listening?.mode.isMicrophoneOpen ?? false,
            alwaysListeningConversations: listening?.conversationsCaptured ?? 0,
            alwaysListeningDiscarded: listening?.emptyConversationsDiscarded ?? 0,
            alwaysListeningBytes: listening?.bytesCaptured ?? 0,
            alwaysListeningPendingTranscriptions: listening?.pendingTranscriptions ?? 0,
            alwaysListeningNoiseFloor: listening?.noiseFloor ?? 0,
            alwaysListeningSpeechThreshold: listening?.speechThreshold ?? 0,
            alwaysListeningVoicedSeconds: listening?.voicedSeconds ?? 0,
            alwaysListeningSystemSpeechSeconds: listening?.systemSpeechSeconds ?? 0,
            systemSpeechWatchRunning: engine.isWatchingSystemSpeech,
            systemSpeechResults: engine.systemSpeechResults,
            systemSpeechDetections: engine.systemSpeechDetections,
            systemSpeechWatchError: engine.systemSpeechWatchError)
        guard let data = try? JSONEncoder().encode(status) else { return }
        try? data.write(to: statusURL, options: .atomic)
    }

    private struct Status: Codable {
        let state: String
        let mediaElapsed: TimeInterval
        let wallElapsed: TimeInterval
        let remaining: TimeInterval?
        let micLevel: Float
        let systemLevel: Float
        let micCallbacks: Int
        let systemTapCallbacks: Int
        let systemAudioActive: Bool
        let sessionID: String?
        let sessionCount: Int
        let availableBytes: Int64
        let diskLevel: String
        let segmentDuration: TimeInterval
        let lastError: String?
        let statusMessage: String?
        let transcriptionState: String
        /// Whether a stopped recording's transcript is still being finished.
        /// Separate from `state`, which is now `idle` throughout: the point of
        /// the split is that the recorder is usable while this is true.
        let isFinalisingTranscript: Bool
        let finalisingDescription: String?
        let transcriptSegments: Int
        let committedLanguage: String
        let languageSwitches: Int
        let whisperInferences: Int
        let whisperMeanSeconds: Double
        let pendingWhisperJobs: Int
        let reprocessingProgress: Double?
        let transcriptionError: String?
        let recoverableSessions: Int
        let isRecovering: Bool
        let isPausedForSleep: Bool
        let sleepWakeCycles: Int
        let tapRebuilds: Int
        let inputDeviceChanges: Int
        let micRestarts: Int

        // MARK: The microphone lifeline
        //
        /// Whether the microphone is deliberately not being written.
        let micMuted: Bool
        let micMuteSource: String?
        /// Whether a capture is actually running. Muted-and-healthy and
        /// broken-and-recovering both stop microphone audio reaching the file
        /// and the verification has to be able to tell them apart — that
        /// distinction is the whole safety guarantee.
        let micCaptureLive: Bool
        let micRecoveries: Int
        let micGaps: Int

        // MARK: Noticing the meeting has ended
        //
        /// Which app this recording belongs to, if any.
        let meetingApp: String?
        /// Whether it is using the microphone right now. The raw signal behind
        /// auto-stop, exposed so a verification can distinguish "the watcher
        /// never saw the app let go" from "it saw it and decided to wait".
        let meetingAppHoldingMic: Bool
        let autoStopEligible: Bool
        let meetingEndOffer: Bool

        let leakedAggregateDevices: Int
        let residentBytes: UInt64
        let openFileDescriptors: Int
        let lastExport: String?

        // MARK: Always Listening
        /// The mode, as the menu bar reports it.
        let alwaysListeningMode: String
        /// Whether the microphone is open at all, which is the one fact about
        /// this mode that must never be reported wrongly.
        let alwaysListeningMicOpen: Bool
        let alwaysListeningConversations: Int
        let alwaysListeningDiscarded: Int
        let alwaysListeningBytes: Int64
        let alwaysListeningPendingTranscriptions: Int
        /// The gate's own numbers, so a mode that is not triggering can be
        /// diagnosed from a script instead of by guesswork.
        let alwaysListeningNoiseFloor: Double
        let alwaysListeningSpeechThreshold: Double
        let alwaysListeningVoicedSeconds: TimeInterval
        /// Seconds of the conversation in progress during which the computer
        /// was playing speech. Half of what now decides when a conversation
        /// ends, so it has to be readable from outside.
        let alwaysListeningSystemSpeechSeconds: TimeInterval

        // MARK: The system-audio speech watch
        //
        /// Whether a watch is running at all. Distinguishes "this OS cannot
        /// run one" from "it is running and hearing nothing".
        let systemSpeechWatchRunning: Bool
        /// Results received, and how many carried text. A watch with results
        /// but no text is hearing music or silence; one with no results at all
        /// is not being fed. Those look identical from the outside otherwise,
        /// and have entirely different causes.
        let systemSpeechResults: Int
        let systemSpeechDetections: Int
        let systemSpeechWatchError: String?
    }
}

/// Avoids importing AppKit into this file just to terminate.
///
/// `ProcessExit` rather than `exit`, so a `quit` command arriving while a
/// language-ID window or a transcription is on the GPU does not free ggml's
/// Metal device underneath it.
@MainActor
private func NSApplicationTerminate() {
    ProcessExit.now(0)
}

#endif
