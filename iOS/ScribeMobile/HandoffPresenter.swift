import Foundation
import ScribeCore
import SwiftUI
import UIKit

/// Owns every ChatGPT hand-off the iOS app performs, and every sheet one puts up.
///
/// There is one of these for the whole app rather than one per screen, and that
/// is load-bearing rather than tidy. Three places now start a hand-off — a
/// session row, the record screen for the recording just finished, and the
/// automatic pass after transcription — and all three end in the same
/// `UIActivityViewController`. Two views each owning their own `@State` sheet
/// would mean two things able to present at once, which on iOS does not produce
/// two sheets, it produces one sheet and one silently dropped presentation.
///
/// Holding the flow here also keeps the parts worth getting right in one copy:
/// the consent gate, and writing the transcript to a real file for the
/// attachment route. Neither is something to reimplement per call site.
@MainActor
@Observable
final class HandoffPresenter {

    /// The one sheet this presenter shows, whichever kind it is.
    ///
    /// Deliberately a single value with four cases rather than four optionals
    /// with a `.sheet` each. Chaining `.sheet` modifiers on one view does not
    /// give you four independent sheets: SwiftUI honours one presentation per
    /// view, and the others are dropped silently — which is the worst possible
    /// failure for this feature, because the hand-off looks like it did nothing.
    /// One optional and one modifier makes that unrepresentable.
    var sheet: HandoffSheet?

    /// A finished hand-off that could not be shown because the app was not
    /// frontmost, kept so it can be offered later rather than dropped.
    ///
    /// Separate from `sheet` because it outlives a presentation: it is set while
    /// the app is in the background, when nothing can be presented at all, and
    /// is turned into a sheet once the app is back.
    private(set) var queued: QueuedHandoff?
    /// Set while a plan is being assembled, so the buttons can go quiet. A long
    /// meeting is thousands of segments of string building.
    var isPreparing = false

    /// The recording that finished during this run of the app, if any.
    ///
    /// What the record screen's button acts on. Held here rather than worked out
    /// on that screen because the newest session on disk is not the same thing:
    /// at launch there is usually a most-recent recording from yesterday, and
    /// offering to hand that off from the record screen would be answering a
    /// question the user did not ask.
    var lastFinishedSessionID: UUID?

    private let settings: Settings

    /// Sessions the automatic hand-off has already fired for.
    ///
    /// Without this, re-transcribing a recording would offer the same hand-off
    /// again, and so would every `sessions` update that happened to arrive while
    /// the flags said transcription had just finished.
    private var automaticallyHandled: Set<UUID> = []

    init(settings: Settings) {
        self.settings = settings
    }

    // MARK: Starting a hand-off

    /// The ordering the pickers use.
    ///
    /// `.combined` first because it is the one to reach for when you do not want
    /// to think about it, and the enum keeps it last so that the menus that
    /// existed before it did not reorder themselves.
    static var offeredKinds: [PromptKind] {
        offeredKinds(hasScreenText: false)
    }

    /// The same ordering, for one recording.
    ///
    /// iPhone recordings never read the screen — iOS has no equivalent of the
    /// Mac's screen capture — but a recording imported from the Mac carries its
    /// screen text with it, and the prompt that uses it should come across too.
    static func offeredKinds(hasScreenText: Bool) -> [PromptKind] {
        let kinds = PromptKind.offered(hasScreenText: hasScreenText)
        return [.combined] + kinds.filter { $0 != .combined }
    }

    /// Whether a recording has screen text worth prompting about.
    static func hasScreenText(_ session: Session) -> Bool {
        session.screenText?.contains {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? false
    }

    var isAvailable: Bool { settings.chatGPTHandoffEnabled }

    /// Starts a hand-off the user asked for.
    func begin(_ prompt: HandoffPrompt, for session: Session) {
        guard settings.chatGPTHandoffEnabled,
              !session.transcript.isEmpty else { return }
        isPreparing = true
        let needsConsent = !settings.chatGPTPrivacyAcknowledged

        Task {
            let plan = await buildPlan(prompt: prompt, session: session)
            isPreparing = false
            if needsConsent {
                show(.consent(PendingMobileHandoff(plan: plan,
                                                   promptTitle: prompt.title)))
            } else {
                present(plan)
            }
        }
    }

    /// Opens the custom-prompt composer for a session.
    func beginCustom(for session: Session) {
        show(.customPrompt(CustomPromptRequest(session: session)))
    }

    /// Turns what the user wrote into a hand-off, saving the prompt if asked.
    func finishCustom(_ request: CustomPromptRequest,
                      text: String,
                      name: String,
                      save: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let prompt: HandoffPrompt
        if save, let stored = settings.saveCustomPrompt(trimmed,
                                                       name: name.isEmpty ? nil : name) {
            prompt = HandoffPrompt(stored)
        } else {
            prompt = HandoffPrompt(
                title: name.isEmpty ? CustomPrompt.derivedName(from: trimmed) : name,
                instruction: trimmed)
        }
        begin(prompt, for: request.session)
    }

    // MARK: The automatic pass

    /// Called when a recording's transcript has finished being written.
    ///
    /// Deliberately not called on stop. On iOS whisper runs as a foreground pass
    /// after the recording rather than during it, so at the moment the button is
    /// pressed the transcript is either absent or the recogniser's rough draft;
    /// a hand-off composed then would be of an empty or half-finished meeting.
    ///
    /// Consent is checked here and not only at the toggle. The setting can have
    /// been enabled in a build before the notice existed, or the user can have
    /// asked to see the notice again, and in both cases the honest behaviour is
    /// to stop rather than to send on the strength of a stale preference.
    func automaticHandoffDidBecomeReady(for session: Session) {
        guard settings.automaticChatGPTHandoff,
              settings.chatGPTHandoffEnabled,
              settings.chatGPTPrivacyAcknowledged,
              !session.transcript.isEmpty,
              !automaticallyHandled.contains(session.id) else { return }
        automaticallyHandled.insert(session.id)

        Task {
            let plan = await buildPlan(prompt: HandoffPrompt(.combined), session: session)
            // iOS will not let an app that is not frontmost put a sheet up, and
            // a recording that finished transcribing while the phone was in a
            // pocket is the normal case rather than the edge one. So the plan is
            // kept and offered next time Scribe is opened.
            let isFrontmost = UIApplication.shared.applicationState == .active
            if isFrontmost, sheet == nil {
                present(plan)
            } else {
                queued = QueuedHandoff(plan: plan,
                                       sessionTitle: session.title,
                                       sessionID: session.id)
            }
        }
    }

    /// Turns a queued hand-off into a sheet, if there is one and the way is clear.
    ///
    /// Called when the app becomes active. Does nothing if something is already
    /// being shown, so returning to the app in the middle of a share does not
    /// replace it.
    func presentQueuedIfPossible() {
        guard let waiting = queued, sheet == nil else { return }
        queued = nil
        show(.queued(waiting))
    }

    /// Opens the share sheet for a hand-off that had been waiting.
    func openQueued(_ waiting: QueuedHandoff) {
        present(waiting.plan)
    }

    func dismissSheet() {
        sheet = nil
    }

    // MARK: Building and presenting

    /// Off the main actor: rendering a long meeting to Markdown is thousands of
    /// segments of string building, and a phone notices that where a Mac does not.
    private func buildPlan(prompt: HandoffPrompt, session: Session) async -> HandoffPlan {
        let handoff = ChatGPTHandoff(scriptPreference: settings.scriptPreference,
                                     webQueryKey: settings.chatGPTWebQueryKey)
        return await Task.detached(priority: .userInitiated) {
            handoff.plan(prompt: prompt,
                         session: session,
                         segments: session.transcript,
                         destination: .shareSheet)
        }.value
    }

    /// Turns the plan into share items and puts the sheet up.
    func present(_ plan: HandoffPlan) {
        show(.share(payload(for: plan)))
    }

    /// Shows a sheet, waiting for any current one to go away first.
    ///
    /// The wait is not defensive padding. Two of the flows here are
    /// sheet-to-sheet — consent then share, and a queued hand-off then share —
    /// and iOS does not swap one sheet for another within a single update: the
    /// replacement is dropped and the user is left on the screen they started
    /// from, having pressed a button that did nothing.
    private func show(_ next: HandoffSheet) {
        guard sheet != nil else {
            sheet = next
            return
        }
        sheet = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            sheet = next
        }
    }

    private func payload(for plan: HandoffPlan) -> SharePayload {
        switch plan.route {
        case .shareText(let message):
            return SharePayload(items: [message], note: plan.explanation)

        case .shareFile(let message, let fileName, let contents):
            // A real file on disk, because the share sheet hands other apps a
            // URL rather than bytes. Written to a per-hand-off subdirectory of
            // the temporary directory so two hand-offs of differently named
            // recordings cannot collide, and so the OS can reclaim it.
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("ChatGPTHandoff/\(UUID().uuidString)",
                                        isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory,
                                                        withIntermediateDirectories: true)
                let url = directory.appendingPathComponent(fileName)
                try Data(contents.utf8).write(to: url, options: .atomic)
                return SharePayload(items: [message, url], note: plan.explanation)
            } catch {
                // Falling back to inline text rather than failing: it is worse
                // to paste than to attach, and much better than nothing.
                return SharePayload(items: [message + "\n\n" + contents],
                                    note: plan.explanation)
            }

        case .open, .clipboardThenOpen:
            // The URL routes belong to the Mac. Reachable only if a plan is
            // built with the wrong destination, which nothing here does.
            return SharePayload(items: [plan.explanation], note: plan.explanation)
        }
    }
}

// MARK: - The one sheet

/// Everything this presenter can put on screen, as one value.
enum HandoffSheet: Identifiable {
    case consent(PendingMobileHandoff)
    case customPrompt(CustomPromptRequest)
    case queued(QueuedHandoff)
    case share(SharePayload)

    var id: String {
        switch self {
        case .consent(let p): "consent-\(p.id)"
        case .customPrompt(let r): "custom-\(r.id)"
        case .queued(let q): "queued-\(q.id)"
        case .share(let p): "share-\(p.id)"
        }
    }
}

// MARK: - Requests

/// A custom prompt being written, and what it will be applied to.
struct CustomPromptRequest: Identifiable {
    let id = UUID()
    let session: Session
}

/// A composed hand-off waiting for the app to come back to the foreground.
struct QueuedHandoff: Identifiable {
    let id = UUID()
    let plan: HandoffPlan
    /// Named in the sheet, because by the time this is seen the user may have
    /// recorded something else and "your recording" would be ambiguous.
    let sessionTitle: String
    let sessionID: UUID
}

// MARK: - Sheet host

extension View {
    /// Attaches every hand-off sheet, once, at the top of the app.
    ///
    /// One place rather than per screen so that two hand-offs started from two
    /// screens cannot race to present, and so the automatic pass has somewhere
    /// to appear that does not depend on which tab is showing.
    func handoffSheets(_ presenter: HandoffPresenter) -> some View {
        modifier(HandoffSheetHost(presenter: presenter))
    }
}

private struct HandoffSheetHost: ViewModifier {

    @Bindable var presenter: HandoffPresenter
    @Environment(Settings.self) private var settings

    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .sheet(item: $presenter.sheet) { sheet in
                switch sheet {
                case .consent(let handoff):
                    MobileHandoffConfirmation(
                        pending: handoff,
                        onCancel: { presenter.dismissSheet() },
                        onProceed: { acknowledge in
                            if acknowledge { settings.chatGPTPrivacyAcknowledged = true }
                            let plan = handoff.plan
                            presenter.dismissSheet()
                            presenter.present(plan)
                        })

                case .customPrompt(let request):
                    MobileCustomPromptSheet(
                        onCancel: { presenter.dismissSheet() },
                        onUse: { text, name, save in
                            presenter.dismissSheet()
                            presenter.finishCustom(request, text: text,
                                                   name: name, save: save)
                        })

                case .queued(let waiting):
                    QueuedHandoffSheet(
                        queued: waiting,
                        onDiscard: { presenter.dismissSheet() },
                        onOpen: { presenter.openQueued(waiting) })

                case .share(let payload):
                    ActivityView(payload: payload)
                }
            }
            // A hand-off composed while the phone was locked or Scribe was in
            // the background has been waiting since; this is the moment it can
            // finally be shown.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { presenter.presentQueuedIfPossible() }
            }
    }
}

/// What the user sees when a hand-off was composed while they were elsewhere.
///
/// A sheet rather than a notification, and it names the recording: this can
/// surface a day later, after two more meetings, and "ready to send" without
/// saying what would be worse than saying nothing.
struct QueuedHandoffSheet: View {

    let queued: QueuedHandoff
    let onDiscard: () -> Void
    let onOpen: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Image(systemName: "tray.and.arrow.up")
                            .font(.title)
                            .foregroundStyle(.tint)
                        Text("Ready for ChatGPT")
                            .font(.headline)
                    }

                    Text("This recording finished transcribing while Scribe was in the "
                         + "background, so the hand-off was kept until now.")

                    Label(queued.sessionTitle, systemImage: "waveform")
                        .font(.callout.weight(.medium))
                        .padding(.vertical, 4)

                    Text(queued.plan.explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    // Said plainly, because "automatic" invites the assumption
                    // that it already went. It has not: there is no path from
                    // Scribe to OpenAI that does not go through the user's own
                    // ChatGPT app and their own thumb.
                    Text("Nothing has been sent. Choosing ChatGPT puts this in its "
                         + "message box, and you press send there.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Hand-off waiting")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Discard") { onDiscard() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open") { onOpen() }
                }
            }
        }
    }
}
