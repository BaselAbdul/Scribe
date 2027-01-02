import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Looks once a day whether there is a newer Scribe, if the user said that it may.
@MainActor
@Observable
final class UpdateWatch {
    static let shared = UpdateWatch()
    private let defaults = UserDefaults.standard
    private(set) var found: Update?
    private(set) var isLooking = false
    /// What came of looking by hand.
    private(set) var message: String?
    /// `nil` until asked.
    var allowed: Bool? { didSet { if let allowed { defaults.set(allowed, forKey: "looksForUpdates") } } }

    private init() { allowed = defaults.object(forKey: "looksForUpdates") as? Bool }

    private var installed: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    func lookIfDue(isRecording: Bool) {
        guard Update.mayLook(allowed: allowed, last: defaults.object(forKey: "lookedForUpdates") as? Date, isRecording: isRecording) else { return }
        look(byHand: false)
    }

    func look(byHand: Bool) {
        guard !isLooking else { return }
        isLooking = true
        message = nil
        Task {
            defer { isLooking = false }
            var request = URLRequest(url: Update.address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            // Nothing about this Mac or whoever uses it, not even which version asks.
            request.setValue("Scribe", forHTTPHeaderField: "User-Agent")
            let session = URLSession(configuration: .ephemeral)
            guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else {
                if byHand { message = "github.com could not be reached. Check your internet connection and try again." }
                return
            }
            defaults.set(Date(), forKey: "lookedForUpdates")
            let update = Update.read(data, installed: installed)
            found = update?.version == defaults.string(forKey: "skippedUpdate") && !byHand ? nil : update
            if byHand, update == nil { message = "You have the newest version, \(installed)." }
        }
    }

    func skip() {
        defaults.set(found?.version, forKey: "skippedUpdate")
        found = nil
    }
}

@MainActor
struct UpdateBanner: View {
    @Environment(RecordingEngine.self) private var engine
    private var watch: UpdateWatch { .shared }

    var body: some View {
        // One question at a time, and none to somebody who is new here.
        if let update = watch.found, !engine.state.isActive {
            Banner(symbol: "arrow.down.circle", text: "Scribe \(update.version) is ready", detail: update.news.isEmpty ? "Your recordings and settings stay as they are." : update.news.joined(separator: " ")) {
                Button("Skip This One") { watch.skip() }
                Button("Get It") { NSWorkspace.shared.open(update.page) }.buttonStyle(.ink)
            }
        } else if watch.allowed == nil, engine.sessions.count >= 3, !LoginItem.shared.shouldAsk, engine.meetingOffer == nil, !engine.state.isActive {
            Banner(symbol: "arrow.down.circle", text: "May Scribe look for a newer version?", detail: "Once a day it asks github.com for the newest version. It says nothing about you.") {
                Button("No, Thanks") { watch.allowed = false }
                Button("Yes") { watch.allowed = true; watch.look(byHand: false) }.buttonStyle(.ink)
            }
        }
    }
}

@MainActor
struct UpdateSection: View {
    private var watch: UpdateWatch { .shared }

    var body: some View {
        Section {
            Toggle("Look once a day for a newer version", isOn: Binding(get: { watch.allowed == true }, set: { watch.allowed = $0 }))
            LabeledContent(watch.message ?? "Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")") {
                Button(watch.isLooking ? "Looking…" : "Look Now") { watch.look(byHand: true) }.disabled(watch.isLooking)
            }
        } header: { Text("Updates") } footer: {
            Text("Scribe asks github.com, where it is published, and sends nothing about you or this Mac. It tells you when there is a newer version, and you decide.").quiet()
        }
    }
}
