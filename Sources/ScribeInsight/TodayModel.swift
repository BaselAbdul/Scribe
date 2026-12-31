import Foundation

/// The first screen of the day: what needs doing, and nothing else.
public struct TodayModel: Sendable, Equatable {
    public var headline: String
    public var overdue: [Promise]
    public var dueToday: [Promise]
    /// The next seven days.
    public var comingUp: [Promise]
    /// Late things other people promised.
    public var waitingOn: [Promise]
    /// How many recent meetings it offers to read, when none has been.
    public var offersToRead: Int

    public static func make(promises: [Promise], hasInsights: Bool, unread: Int, now: Date = Date(), calendar: Calendar = .current) -> TodayModel {
        let today = calendar.startOfDay(for: now)
        let open = promises.filter(\.isOpen)
        func days(_ promise: Promise) -> Int? {
            promise.dueDate.map { calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: $0)).day ?? 0 }
        }
        let mine = open.filter(\.isMine)
        let overdue = mine.filter { days($0).map { $0 < 0 } == true }
        let dueToday = mine.filter { days($0) == 0 }
        let count = overdue.count + dueToday.count
        let headline = switch count {
        case _ where !hasInsights: "Let Scribe read your meetings"
        case 0: "You owe nothing today"
        case 1: "1 thing needs you today"
        default: "\(count) things need you today"
        }
        return TodayModel(headline: headline, overdue: overdue, dueToday: dueToday,
                          comingUp: mine.filter { days($0).map { (1...7).contains($0) } == true },
                          waitingOn: open.filter { !$0.isMine && days($0).map { $0 < 0 } == true },
                          offersToRead: hasInsights ? 0 : min(5, unread))
    }
}
