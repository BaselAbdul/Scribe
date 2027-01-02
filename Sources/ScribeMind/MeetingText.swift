import Foundation
import ScribeCore
import ScribeInsight

/// A recording as something to read: numbered lines, with who and when.
public struct MeetingText: Sendable {
    public var lines: [EvidenceLine]
    public var people: [SessionPerson]
    public var duration: TimeInterval
    public var startedAt: Date
    public var speech: [SpeechSpan]?
    private var timeline: RecordingTimeline?
    /// When each screen was last still there.
    private(set) var shownUntil: [UUID: TimeInterval] = [:]

    init(lines: [EvidenceLine], people: [SessionPerson], duration: TimeInterval, startedAt: Date, speech: [SpeechSpan]?) {
        self.lines = lines
        self.people = people
        self.duration = duration
        self.startedAt = startedAt
        self.speech = speech
    }

    /// - Parameter deep: the deep transcript's own account of the audio, when the
    ///   recording has one.
    public init(session: Session, deep: DeepResult?) {
        let attribution = SpeakerAttribution(session: session, segments: session.transcript)
        var people = session.people ?? []
        let spoken = session.transcript.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { segment -> EvidenceLine in
                var speaker = segment.speakerID
                if speaker == nil {
                    // An older transcript can still say which side of a call it was.
                    switch attribution.speaker(for: segment) {
                    case .you: speaker = SessionPerson.userID
                    case .others: speaker = "others"
                    case .unattributed: break
                    }
                }
                return EvidenceLine(id: segment.id, text: segment.text, start: segment.startMediaTime,
                                    end: max(segment.endMediaTime, segment.startMediaTime), origin: .speech,
                                    speakerID: speaker, isUnclear: segment.certainty == .unclear)
            }
        for id in Set(spoken.compactMap(\.speakerID)).sorted() where !people.contains(where: { $0.id == id }) {
            people.append(SessionPerson(id: id, name: id == "others" ? "Others" : nil, isUser: id == SessionPerson.userID))
        }
        // Where a slide first appeared, not how long it stayed. A quote from it is a
        // moment, and a slide left up for ten minutes is not a ten-minute quote.
        let shown = (session.screenText ?? []).map {
            EvidenceLine(id: $0.id, text: $0.text.replacingOccurrences(of: "\n", with: " · "), start: $0.mediaTime,
                         end: $0.mediaTime + 5, origin: .screen)
        }
        self.init(lines: (spoken + shown).sorted { ($0.start, $0.end) < ($1.start, $1.end) }, people: people,
                  duration: session.duration, startedAt: session.createdAt,
                  speech: deep?.sessionID == session.id ? deep?.spans : nil)
        timeline = session.timeline
        shownUntil = Dictionary((session.screenText ?? []).map { ($0.id, $0.lastSeenMediaTime) }, uniquingKeysWith: max)
    }

    /// The same meeting with one person's short lines run together, and what each new
    /// line was made of.
    ///
    /// A recogniser starts a new line at every breath. To the model each one is a
    /// number, a time and a name to read before three words of speech.
    func joiningShortLines() -> (text: MeetingText, parts: [UUID: [EvidenceLine]]) {
        var joined: [EvidenceLine] = [], parts: [UUID: [EvidenceLine]] = [:]
        for line in lines {
            if let last = joined.last, last.origin == .speech, line.origin == .speech, last.speakerID == line.speakerID, !last.isUnclear, !line.isUnclear,
               line.start - last.end < 1.5, line.end - last.start <= 25, last.text.count + line.text.count < 240 {
                joined[joined.count - 1].text += " " + line.text
                joined[joined.count - 1].end = max(last.end, line.end)
                parts[last.id, default: []].append(line)
            } else {
                joined.append(line)
                parts[line.id] = [line]
            }
        }
        var text = self
        text.lines = joined
        return (text, parts)
    }

    /// The moment something was said, which "tomorrow" is counted from.
    func date(of time: TimeInterval) -> Date {
        timeline?.wallDate(forMedia: time) ?? startedAt.addingTimeInterval(time)
    }
}
