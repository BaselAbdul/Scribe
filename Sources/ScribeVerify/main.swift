// Headless harness used by Scripts/verify.sh.
//
// Instantiates exactly the same RecordingEngine the app uses, with no UI, so
// that the capture and recording layers can be proven correct independently of
// the interface. It is a real .app bundle signed with the same identity and the
// same bundle identifier, launched through LaunchServices, so TCC treats it
// identically to the shipping app.
//
// Driven entirely through the file control channel; see ControlChannel.swift.

import AppKit
import Foundation
import ScribeAudio
import ScribeCore

@MainActor
final class HarnessDelegate: NSObject, NSApplicationDelegate {
    var engine: RecordingEngine?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let log = URL(fileURLWithPath: "/tmp/scribe-verify-harness.log")
        func note(_ message: String) {
            let line = "[\(Date().formatted(date: .omitted, time: .standard))] \(message)\n"
            if let handle = try? FileHandle(forWritingTo: log) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: log)
            }
        }

        note("harness launched, pid \(ProcessInfo.processInfo.processIdentifier)")
        note("bundle \(Bundle.main.bundleIdentifier ?? "nil") at \(Bundle.main.bundlePath)")

        // With `--alone <folder>` nothing of the user's is read or written. The settings and the
        // library are in that folder, and the microphone is a stand-in.
        let arguments = CommandLine.arguments
        let engine: RecordingEngine
        if let index = arguments.firstIndex(of: "--alone") {
            guard arguments.indices.contains(index + 1), arguments.contains("--stand-in-microphone") else {
                note("--alone needs a folder and --stand-in-microphone"); exit(2)
            }
            let folder = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            engine = RecordingEngine(settings: Settings(defaults: UserDefaults(suiteName: folder.appendingPathComponent("settings").path)!),
                                     store: SessionStore(root: folder.appendingPathComponent("Library", isDirectory: true)),
                                     support: folder.appendingPathComponent("Support", isDirectory: true))
        } else {
            engine = RecordingEngine()
        }
        self.engine = engine
        // As the app does when it starts.
        if arguments.contains("--alone") { engine.refreshMeetingDetection() }
        note("remote control enabled: \(engine.isRemoteControlEnabled)")
        note("input devices: "
             + engine.inputDevices.map { "\($0.name)[\($0.channelCount)ch]" }.joined(separator: ", "))
        note("permissions: mic=\(engine.permissions.microphone) "
             + "systemAudio=\(engine.permissions.systemAudio)")

        // The microphone grant is the one that is genuinely TCC-gated, and it
        // must be requested from a properly launched app or it attaches to the
        // wrong responsible process.
        Task { @MainActor in
            let granted = await engine.permissions.requestMicrophone()
            note("microphone grant after request: \(granted)")
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let engine else { return .terminateNow }
        Task {
            await engine.finishBeforeQuitting()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { ProcessExit.now(0) }
}

let app = NSApplication.shared
let delegate = HarnessDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

