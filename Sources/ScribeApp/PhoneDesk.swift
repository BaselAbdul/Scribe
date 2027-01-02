import AppKit
import CoreImage.CIFilterBuiltins
import Observation
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeLink
import ScribeUI
import SwiftUI

/// Takes in what the user's iPhone recorded, gives it everything this Mac can do, and
/// hands the result back.
@MainActor
@Observable
final class PhoneDesk {
    private(set) var phone: LinkSecret?
    private(set) var problem: String?
    /// How many recordings have come since Scribe was opened.
    private(set) var arrived = 0

    @ObservationIgnored private let engine: RecordingEngine
    @ObservationIgnored private unowned let assistant: Assistant
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var server: LinkServer?
    @ObservationIgnored private var desk: Desk?

    init(engine: RecordingEngine, assistant: Assistant, folder: URL) {
        self.engine = engine
        self.assistant = assistant
        file = folder.appendingPathComponent("phone.json")
        phone = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(LinkSecret.self, from: $0) }
    }

    func start() {
        guard let phone, server == nil else { return }
        let desk = Desk(owner: self, store: engine.store, staging: file.deletingLastPathComponent().appendingPathComponent("Arriving", isDirectory: true))
        let server = LinkServer(secrets: [phone], desk: desk)
        self.desk = desk
        self.server = server
        Task {
            do { try await server.start(); problem = nil } catch { problem = "Your iPhone cannot reach this Mac. Allow Scribe in System Settings, Privacy & Security, Local Network." }
        }
    }

    /// A new code each time, so that an old photograph of one opens nothing.
    func pair() -> LinkSecret {
        stop()
        let secret = LinkSecret.new(name: Host.current().localizedName ?? "Your Mac")
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: try? JSONEncoder().encode(secret), attributes: [.posixPermissions: 0o600])
        phone = secret
        start()
        return secret
    }

    func forget() {
        stop()
        try? FileManager.default.removeItem(at: file)
        phone = nil
    }

    func stop() {
        server?.stop()
        server = nil
        desk = nil
    }

    fileprivate func received(_ id: UUID) {
        arrived += 1
        engine.reloadSessions()
        // The phone sent it here for this. When the helper is not there, what the phone
        // wrote is read as it is.
        if let deep = engine.deepTranscripts, deep.isAvailable { deep.enqueue(id) } else { engine.onMeetingReady(id) }
    }

    fileprivate func decided(_ id: UUID, _ states: [UUID: InsightState]) {
        guard let mine = assistant.insights[id] ?? (try? InsightStore(store: engine.store).load(id)).flatMap({ $0 }) else { return }
        let after = mine.applying(states)
        if after != mine { assistant.save(after) }
    }

    /// Called from the connection's own thread, so it works from what is on disk.
    private final class Desk: LinkDesk, @unchecked Sendable {
        private weak var owner: PhoneDesk?
        private let store: SessionStore
        private let place: URL

        init(owner: PhoneDesk, store: SessionStore, staging: URL) {
            self.owner = owner
            self.store = store
            place = staging
        }

        func staging(for id: UUID) -> URL { place.appendingPathComponent(id.uuidString, isDirectory: true) }
        func has(_ id: UUID) -> Bool { (try? store.load(id: id)) != nil }

        func received(_ manifest: LinkManifest, in folder: URL) throws {
            // Read back through the store before anything is told about it, so that a
            // recording that cannot be opened is never answered with "stored".
            let home = store.directory(for: manifest.id)
            // There is something under this name that cannot be opened. It is not "stored",
            // and the phone must keep its copy.
            guard !FileManager.default.fileExists(atPath: home.path) else { throw CocoaError(.fileWriteFileExists) }
            try FileManager.default.createDirectory(at: home.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: folder, to: home)
            guard let session = try? store.load(id: manifest.id), session.id == manifest.id else {
                try? FileManager.default.moveItem(at: home, to: folder)
                throw CocoaError(.fileReadCorruptFile)
            }
            let id = manifest.id
            Task { @MainActor [weak owner] in owner?.received(id) }
        }

        func results(for ids: [UUID: String], choices: [UUID: Data]) -> [LinkResult] {
            let insights = InsightStore(store: store), decoder = JSONDecoder()
            for (id, data) in choices {
                guard let theirs = try? decoder.decode([UUID: InsightState].self, from: data) else { continue }
                Task { @MainActor [weak owner] in owner?.decided(id, theirs) }
            }
            return ids.compactMap { id, stamp in
                let folder = store.directory(for: id)
                guard let session = try? Data(contentsOf: folder.appendingPathComponent("session.json")) else {
                    return FileManager.default.fileExists(atPath: folder.path) || !FileManager.default.fileExists(atPath: store.root.path) ? nil : .gone(id)
                }
                let found = try? Data(contentsOf: insights.url(for: id)), notes = try? Data(contentsOf: folder.appendingPathComponent(NoteBook.fileName))
                let now = "\(session.count)-\(session.hashValueStable)-\(found?.hashValueStable ?? 0)" + (notes.map { "-\($0.hashValueStable)" } ?? "")
                return now == stamp ? nil : LinkResult(id: id, stamp: now, session: session, insights: found, notes: notes)
            }
        }
    }
}

private extension Data {
    /// The same in every launch, which `hashValue` is not.
    var hashValueStable: UInt64 { reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 } }
}

/// Pairing, on the Intelligence page.
@MainActor
struct PhoneSettings: View {
    @Environment(Assistant.self) private var assistant
    @State private var showing: LinkSecret?

    var body: some View {
        let desk = assistant.phoneDesk
        Section {
            LabeledContent {
                HStack {
                    Button(desk.phone == nil ? "Pair iPhone…" : "Pair Again…") { showing = desk.pair() }
                    if desk.phone != nil { Button("Forget") { desk.forget() } }
                }
            } label: {
                Text(desk.phone == nil ? "No iPhone paired" : "iPhone paired")
                Text(desk.problem ?? (desk.arrived == 0 ? "What it and your Watch record comes here by itself" : "\(desk.arrived) \(desk.arrived == 1 ? "recording has" : "recordings have") come since Scribe was opened")).quiet()
            }
        } header: { Text("Your iPhone and Watch") } footer: {
            Text("Recordings come over your own Wi-Fi, encrypted, and go nowhere else. This Mac improves and reads them, and sends the result back.").quiet()
        }
        .sheet(item: $showing) { secret in
            VStack(spacing: Space.large) {
                Text("Pair your iPhone").font(.sized(22, weight: .semibold, design: .serif))
                if let code = Self.code(secret.url) {
                    Image(nsImage: code).interpolation(.none).resizable().frame(width: 220, height: 220).padding(Space.large)
                        .background(.white, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous)).accessibilityLabel("Pairing code. Point your iPhone’s camera at it")
                }
                Text("Open the Camera on your iPhone, point it here, and tap the yellow label. Both have to be on the same Wi-Fi.").font(.sized(14)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("Done") { showing = nil }.keyboardShortcut(.defaultAction).controlSize(.large)
            }
            .padding(Space.huge).frame(width: 400).background(Palette.ground)
        }
    }

    private static func code(_ url: URL) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)), let drawn = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: drawn, size: image.extent.size)
    }
}
