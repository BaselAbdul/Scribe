import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// The offer to listen to old meetings again, and how far it has got.
@MainActor
struct CatchUpCard: View {
    @Environment(RecordingEngine.self) private var engine
    @AppStorage("catchUpPutAway") private var isPutAway = false
    @AppStorage("earTestPutAway") private var earTestPutAway = ""
    /// Which version hears better is settled first. Then it can go through the old meetings.
    private var isBeingCompared: Bool { EarTestModel.shared.test.map { !$0.isFinished && earTestPutAway != $0.round.name } ?? false }
    /// Asked of the disk once and not each time this is drawn.
    @State private var here: [Session] = []
    @State private var inCloud: [Session] = []
    @State private var alsoInCloud = false

    /// Shorter ones are quick to read as they are, and can be improved one by one.
    private static let longer: TimeInterval = 600

    private func find() {
        let store = engine.store
        let worth = engine.sessions.filter { session in
            !session.isAlwaysListening && session.duration >= Self.longer && !session.tracks.isEmpty && !session.transcript.isEmpty
                && !FileManager.default.fileExists(atPath: store.directory(for: session.id).appendingPathComponent("deep-transcript.json").path)
        }
        inCloud = worth.filter { store.soundIsInCloud($0) }
        here = worth.filter { one in !inCloud.contains { $0.id == one.id } }
    }

    private var chosen: [Session] { here + (alsoInCloud ? inCloud : []) }

    var body: some View {
        Slot {
            if let work = engine.catchUp, work.isPlanned { progress(work) } else if !isPutAway, !isBeingCompared, engine.deepTranscripts?.isAvailable == true, here.count + inCloud.count > 0 { offer }
        }
        .task(id: engine.sessions.count) { find() }
    }

    private func progress(_ work: CatchUp) -> some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            HStack {
                Label("Bringing older meetings up to date", systemImage: "moon.stars").sectionTitle()
                Spacer()
                Text("\(work.total - work.remaining) of \(work.total)").quiet().monospacedDigit()
                Button("Stop") { work.stop() }
            }
            ProgressView(value: Double(work.total - work.remaining), total: Double(max(1, work.total)))
            Text("It goes on while your Mac is charging and you have not used it for ten minutes. Leave it open and awake.").quiet().fixedSize(horizontal: false, vertical: true)
        }
        .card(padding: Space.wide)
    }

    private var offer: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            Label("Your older meetings, heard better", systemImage: "moon.stars").sectionTitle()
            Text("Scribe hears much better than it did, above all when two languages are mixed. It can listen to your \(chosen.count == 1 ? "longer meeting" : "\(chosen.count) longer meetings") again and tell people apart, while your Mac is charging and you are not using it. The transcripts there are now are kept.")
                .font(.sized(14)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            if !inCloud.isEmpty {
                Toggle("Also the \(inCloud.count) whose sound is only in iCloud, \(ByteCountFormatter.string(fromByteCount: inCloud.reduce(0) { $0 + $1.totalByteCount }, countStyle: .file)) to download", isOn: $alsoInCloud).font(.sized(13))
            }
            HStack(spacing: Space.medium) {
                Button("Do It While I\u{2019}m Away") { engine.catchUp?.plan(chosen.map(\.id)) }.buttonStyle(.ink).controlSize(.large).disabled(chosen.isEmpty)
                Button("Not Now") { isPutAway = true }.controlSize(.large)
                Text("About \(spokenLength(max(60, chosen.reduce(0) { $0 + $1.duration } * 0.25))) of work.").quiet()
            }
        }
        .card(padding: Space.wide)
    }
}
