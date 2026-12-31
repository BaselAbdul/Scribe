import AppKit
import EventKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// Adds reminders to the user's own Reminders, and takes them back.
@MainActor
final class RemindersWriter {
    private let store = EKEventStore()

    enum Failure: Error { case notAllowed, noList, gone, changed }

    /// Asked at the first Add and never before. Somebody asked for access before they
    /// know what it is for says no, and that no is kept.
    func add(_ title: String, due: Date, note: String) async throws -> String {
        guard (try? await store.requestFullAccessToReminders()) == true else { throw Failure.notAllowed }
        guard let list = store.defaultCalendarForNewReminders() else { throw Failure.noList }
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.notes = note
        reminder.calendar = list
        // A day, with no hour that nobody said.
        reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: due)
        try store.save(reminder, commit: true)
        return reminder.calendarItemIdentifier
    }

    /// Only takes back what is still as it was made.
    func remove(_ id: String, title: String) throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { throw Failure.gone }
        guard reminder.title == title, !reminder.isCompleted else { throw Failure.changed }
        try store.remove(reminder, commit: true)
    }
}

extension Assistant {
    /// The reminder that could be made of a finding, if there is one to make.
    func ready(_ insight: UUID, in session: Session) -> ReadyAction? {
        guard let found = insights[session.id] else { return nil }
        return ActionProposer.make(found, people: session.people ?? [], answered: memory.answered, policy: memory.policy).first { $0.insightID == insight }
    }

    func turnDown(_ action: ReadyAction) { memory.answered.insert(action.insightID) }

    /// - Returns: what went wrong, in words, or `nil`.
    func addReminder(_ action: ReadyAction, title: String, due: Date) async -> String? {
        // Marked first. Two quick clicks must not make two reminders. Marked as being
        // added and not as answered, which would take away the form that says what went
        // wrong.
        guard !memory.answered.contains(action.insightID), addingReminders.insert(action.insightID).inserted else { return nil }
        defer { addingReminders.remove(action.insightID) }
        guard let session = session(action.sessionID),
              let receipt = try? receipts.begin(.addReminder, summary: "Added “\(title)” to Reminders", insightID: action.insightID, heardAt: action.evidence.start) else {
            return "The reminder was not added, because Scribe could not write down that it was about to."
        }
        do {
            let id = try await reminders.add(title, due: due, note: "From “\(session.title)” at \(formatDuration(action.evidence.start)), \(session.createdAt.formatted(date: .abbreviated, time: .omitted)).")
            try? receipts.finish(receipt, .done, undo: .deleteReminder(id, title: title))
            memory.answered.insert(action.insightID)
            activityVersion += 1
            return nil
        } catch {
            try? receipts.finish(receipt, .failed)
            activityVersion += 1
            return switch error {
            case RemindersWriter.Failure.notAllowed: "Scribe is not allowed to use Reminders. Turn it on in System Settings, Privacy & Security, Reminders, or copy the text instead."
            case RemindersWriter.Failure.noList: "Reminders has no list to add to. Open Reminders and make one first."
            default: "The reminder could not be added: \(error.localizedDescription)"
            }
        }
    }

    func undo(_ receipt: Receipt) -> String? {
        guard receipt.canUndo, case .deleteReminder(let id, let title)? = receipt.undo else { return nil }
        do {
            try reminders.remove(id, title: title)
            try? receipts.markUndone(receipt.id)
            if let insight = receipt.insightID { memory.answered.remove(insight) }
            activityVersion += 1
            return nil
        } catch RemindersWriter.Failure.gone { return "That reminder is not there any more, so nothing was changed." } catch RemindersWriter.Failure.changed {
            return "You have changed or finished that reminder since, so it was left alone."
        } catch { return "It could not be taken back: \(error.localizedDescription)" }
    }
}

/// One reminder, exactly as it will be added. Nothing happens until Add is pressed.
@MainActor
struct ReminderForm: View {
    var action: ReadyAction
    var assistant: Assistant
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var due: Date
    @State private var isAdding = false
    @State private var problem: String?

    init(action: ReadyAction, assistant: Assistant) {
        self.action = action
        self.assistant = assistant
        _title = State(initialValue: action.title)
        _due = State(initialValue: max(action.due ?? Date(), Calendar.current.startOfDay(for: Date())))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            Text("Add to Reminders").font(.system(size: 13, weight: .semibold))
            TextField("Reminder", text: $title, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
            HStack {
                DatePicker("On", selection: $due, displayedComponents: .date).datePickerStyle(.field).fixedSize()
                if let question = action.question { Text(question).font(.system(size: 12)).foregroundStyle(Palette.attention) }
            }
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(Palette.attention).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Don’t Offer Again") { assistant.turnDown(action); dismiss() }
                Spacer()
                if problem != nil { Button("Copy") { Assistant.copy("\(title), \(due.formatted(date: .abbreviated, time: .omitted))") } }
                Button("Add Reminder") { add() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
                    .disabled(isAdding || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(Space.large).frame(width: 360)
    }

    private func add() {
        isAdding = true
        Task {
            problem = await assistant.addReminder(action, title: title.trimmingCharacters(in: .whitespacesAndNewlines), due: due)
            isAdding = false
            if problem == nil { dismiss() }
        }
    }
}

/// Everything Scribe has done, why, and the way back.
@MainActor
struct ActivityList: View {
    @Environment(Assistant.self) private var assistant
    @State private var message: String?

    var body: some View {
        let _ = assistant.activityVersion
        let receipts = assistant.receipts.all
        Section {
            if receipts.isEmpty { Text("Nothing yet. When Scribe adds a reminder for you, it is listed here with a way to take it back.").foregroundStyle(Palette.quiet) }
            ForEach(receipts.prefix(30)) { receipt in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(receipt.summary)
                        Text("\(receipt.at.formatted(date: .abbreviated, time: .shortened)). \(receipt.reason).\(Self.words(receipt.outcome))").quiet()
                    }
                    Spacer()
                    if receipt.canUndo { Button("Undo") { message = assistant.undo(receipt) } }
                }
            }
            if let message { Text(message).font(.system(size: 12)).foregroundStyle(Palette.attention) }
        } header: { Text("What Scribe has done for you") }
    }

    private static func words(_ outcome: Receipt.Outcome) -> String {
        switch outcome {
        case .done: ""
        case .failed: " It did not work, and nothing was changed."
        case .unfinished: " It did not finish."
        case .undone: " You took it back."
        }
    }
}
