import Foundation
import ScribeCore

/// What the menu bar shows: one title, one button, and at most one card.
///
/// Facts go in and words come out. Everything that is decided about the panel and its icon is
/// decided here, where it can be tested, and the views only draw it.
public struct MenuBarModel: Sendable, Equatable {

    // MARK: What is known

    public struct Call: Sendable, Equatable {
        public var app: String, title: String?
        /// Seconds until it records by itself. `nil` when it waits to be told.
        public var startsIn: Int?
        public init(app: String, title: String? = nil, startsIn: Int? = nil) { self.app = app; self.title = title; self.startsIn = startsIn }
    }

    public struct Soon: Sendable, Equatable {
        public var title: String, people: [String], start: Date, before: BeforeMeeting?
        public init(title: String, people: [String] = [], start: Date, before: BeforeMeeting? = nil) { self.title = title; self.people = people; self.start = start; self.before = before }
    }

    public enum Trouble: Sendable, Equatable {
        case sound(TrackHealth.Notice), disk(free: String, hours: Double, isCritical: Bool), noMicrophone, noListening(String), message(String)
    }

    /// What is being done with a meeting that has just ended.
    public enum Work: Sendable, Equatable { case writing(String?), waiting, reading(fraction: Double, label: String), failed(String) }

    public struct Fresh: Sendable, Equatable {
        public var id: UUID, title: String, duration: TimeInterval
        public var work: Work?
        /// What the AI said about it. `nil` until it has.
        public var brief: String?
        public var promises: [Insight] = []
        public init(id: UUID, title: String, duration: TimeInterval, work: Work? = nil, brief: String? = nil, promises: [Insight] = []) { self.id = id; self.title = title; self.duration = duration; self.work = work; self.brief = brief; self.promises = promises }
    }

    /// Always Listening.
    public enum Ear: Sendable, Equatable { case off, waiting, keeping, paused, standingBy, blocked(String) }

    public struct Facts: Sendable, Equatable {
        public var state = RecordingState.idle
        public var isMuted = false, hasMicrophone = true, hasOthers = true, isReadingScreen = false
        /// Why your voice is not being recorded, when nobody asked for that.
        public var microphoneNote: String?
        public var ending: String?
        public var justSaved: TimeInterval?
        public var troubles: [Trouble] = []
        public var call: Call?
        public var needsSetUp = false
        public var fresh: Fresh?
        public var soon: Soon?
        public var ear = Ear.off
        public var due: [Promise] = []
        public init() {}
    }

    // MARK: What is shown

    public enum Card: Sendable, Equatable {
        case trouble(Trouble), ending(app: String), call(Call), setUp, fresh(Fresh), soon(Soon), due(Promise, more: Int)

        /// Written by the AI on this Mac, and so with the light around it.
        public var isUnderstood: Bool {
            switch self {
            case .fresh(let fresh): if case .reading = fresh.work { true } else { fresh.brief != nil }
            case .soon: true
            default: false
            }
        }
        public var isWorking: Bool { if case .fresh(let fresh) = self, case .reading = fresh.work { true } else { false } }
        /// It cannot wait behind something that was opened by hand.
        public var isUrgent: Bool { switch self { case .trouble, .ending, .call: true; default: false } }
    }

    /// The faces of the icon. They differ in shape, because a menu bar has no colour to tell them by.
    public enum Face: Sendable, Equatable { case rest, soon, call, recording, muted, deaf, paused, ending, saving, saved, ear, earKeeping, earPaused, trouble }

    public var line: String, title: String
    public var button: String
    public var card: Card?
    public var face: Face
    /// For somebody who does not see the icon.
    public var spoken: String
    public var isLive: Bool

    public static func make(_ facts: Facts, now: Date = Date()) -> MenuBarModel {
        let isLive = facts.state.isActive, card = card(facts, isLive: isLive), face = face(facts, isLive: isLive)
        let (line, title) = words(facts, isLive: isLive, now: now)
        return MenuBarModel(line: line, title: title, button: button(facts, isLive: isLive), card: card, face: face, spoken: "Scribe. " + (isLive || title == nothing ? line : "\(line). \(title)"), isLive: isLive)
    }

    public static let nothing = "Record a meeting"
    /// Longer than this, the button would not hold it.
    private static let short = 16

    private static func card(_ facts: Facts, isLive: Bool) -> Card? {
        if isLive {
            // Nothing that can wait is shown while people are talking.
            if let app = facts.ending { return .ending(app: app) }
            if let sound = facts.troubles.first(where: { if case .sound = $0 { true } else { false } }) { return .trouble(sound) }
            return facts.troubles.first { if case .disk(_, _, isCritical: true) = $0 { true } else if case .message = $0 { true } else { false } }.map(Card.trouble)
        }
        guard facts.state == .idle, facts.justSaved == nil else { return nil }
        func isMild(_ trouble: Trouble) -> Bool { switch trouble { case .sound, .disk(_, _, isCritical: false): true; default: false } }
        if let trouble = facts.troubles.first(where: { !isMild($0) }) { return .trouble(trouble) }
        if let call = facts.call { return .call(call) }
        if facts.needsSetUp { return .setUp }
        if let fresh = facts.fresh { return .fresh(fresh) }
        if let soon = facts.soon, let before = soon.before, before.lastTime != nil || !before.yours.isEmpty || !before.theirs.isEmpty { return .soon(soon) }
        if let first = facts.due.first { return .due(first, more: facts.due.count - 1) }
        // A disk that is filling up has time, and would otherwise stand before everything for weeks.
        return facts.troubles.first { if case .disk = $0 { true } else { false } }.map(Card.trouble)
    }

    private static func face(_ facts: Facts, isLive: Bool) -> Face {
        if facts.ear == .keeping { return .earKeeping }
        if isLive {
            if facts.ending != nil { return .ending }
            if facts.state == .paused { return .paused }
            if facts.troubles.contains(where: { if case .sound = $0 { true } else { false } }) { return .deaf }
            return facts.isMuted ? .muted : .recording
        }
        if facts.state == .stopping { return .saving }
        if facts.justSaved != nil { return .saved }
        if facts.call != nil { return .call }
        if case .blocked = facts.ear { return .trouble }
        if facts.ear == .waiting { return .ear }
        if facts.ear == .paused { return .earPaused }
        if facts.troubles.contains(where: { if case .disk(_, _, isCritical: true) = $0 { true } else { $0 == .noMicrophone } }) { return .trouble }
        return facts.soon != nil ? .soon : .rest
    }

    private static func button(_ facts: Facts, isLive: Bool) -> String {
        if isLive { return "Stop" }
        if facts.state == .stopping { return "Saving…" }
        if let call = facts.call { return call.startsIn != nil ? "Record Now" : name(call.title) }
        return name(facts.soon?.title)
    }

    private static func name(_ title: String?) -> String { title.map { $0.count <= short && !$0.isEmpty ? "Record \($0)" : "Record" } ?? "Record" }

    private static func words(_ facts: Facts, isLive: Bool, now: Date) -> (line: String, title: String) {
        if isLive {
            let line: String
            if facts.ear == .keeping { line = "Keeping this conversation" } else if facts.state == .paused { line = "Paused" } else if facts.ending != nil { line = "Still recording" }
            else if facts.troubles.contains(.sound(.cannotHearOthers)) { line = "Recording only you" } else if facts.troubles.contains(.sound(.cannotHearYou)) { line = "Recording only the others" }
            else if !facts.hasMicrophone { line = "Recording the others" } else if facts.isMuted { line = "Recording, without your voice" }
            else if let note = facts.microphoneNote { line = "Recording. Your microphone: \(note.prefix(1).lowercased() + note.dropFirst())" }
            else if facts.isReadingScreen { line = "Recording, and reading the screen" } else { line = "Recording" }
            return (line, "")
        }
        if facts.state == .stopping { return ("Saving", "One moment") }
        if let duration = facts.justSaved { return ("Saved", length(duration)) }
        if let call = facts.call {
            let title = call.title ?? "A call in \(call.app)"
            guard let seconds = call.startsIn else { return ("A call has started", title) }
            return ("Recording in \(seconds) \(seconds == 1 ? "second" : "seconds")", title)
        }
        if let soon = facts.soon, !soon.title.isEmpty {
            let minutes = max(0, Int((soon.start.timeIntervalSince(now) / 60).rounded(.up)))
            let people = names(soon.people)
            return ((minutes == 0 ? "Now" : "In \(minutes) \(minutes == 1 ? "minute" : "minutes")") + (people.isEmpty ? "" : ", with \(people)"), soon.title)
        }
        switch facts.ear {
        case .waiting: return ("Always Listening", "Waiting for a voice")
        case .paused: return ("Always Listening", "Paused")
        case .blocked: return ("Always Listening", "It cannot listen")
        case .off, .keeping, .standingBy: return ("Ready", nothing)
        }
    }

    /// "Ayesha and Ravi", "Ayesha, Ravi and 3 more". First names, because there is little room.
    static func names(_ people: [String]) -> String {
        let first = people.compactMap { $0.split(whereSeparator: { " @".contains($0) }).first.map(String.init) }
        switch first.count {
        case 0: return ""
        case 1: return first[0]
        case 2: return "\(first[0]) and \(first[1])"
        default: return "\(first[0]), \(first[1]) and \(first.count - 2) more"
        }
    }

    /// "42 minutes", "1 hour 5 minutes", "20 seconds".
    public static func length(_ duration: TimeInterval) -> String {
        func many(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        let seconds = max(0, Int(duration.rounded()))
        if seconds < 60 { return many(seconds, "second") }
        let minutes = Int((duration / 60).rounded()), hours = minutes / 60
        return hours == 0 ? many(minutes, "minute") : minutes % 60 == 0 ? many(hours, "hour") : "\(many(hours, "hour")) \(many(minutes % 60, "minute"))"
    }
}
