#if os(watchOS)
import AppIntents
import Foundation

/// How a button outside the app asks the app to listen.
///
/// The system opens the app and then runs the intent inside it, sometimes before the
/// app has finished starting, so a request is kept until somebody takes it.
@MainActor
enum ListenRequest {
    enum Action { case start(ListenLimit?), stop }

    private static var waiting: Action?
    static var handler: ((Action) -> Void)? {
        didSet {
            guard let waiting, let handler else { return }
            self.waiting = nil
            handler(waiting)
        }
    }

    static func ask(_ action: Action) {
        if let handler { handler(action) } else { waiting = action }
    }
}

enum ListenLength: String, AppEnum {
    case untilStopped, quarter, half, hour, twoHours

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "How Long"
    static let caseDisplayRepresentations: [ListenLength: DisplayRepresentation] = [
        .untilStopped: "Until I stop", .quarter: "15 minutes", .half: "30 minutes", .hour: "1 hour", .twoHours: "2 hours",
    ]

    var limit: ListenLimit {
        switch self {
        case .untilStopped: .untilStopped
        case .quarter: .quarter
        case .half: .half
        case .hour: .hour
        case .twoHours: .twoHours
        }
    }
}

/// Opens Scribe on the watch and starts listening at once.
///
/// It has to open the app. watchOS lets a recording go on in the background and does
/// not let one begin there.
struct ListenIntent: AppIntent {
    static let title: LocalizedStringResource = "Listen"
    static let description = IntentDescription("Starts recording with your Apple Watch. Your iPhone is not needed.")
    static let openAppWhenRun = true

    @Parameter(title: "How Long") var length: ListenLength?

    init() {}

    @MainActor func perform() async throws -> some IntentResult {
        ListenRequest.ask(.start(length?.limit))
        return .result()
    }
}

/// The same with nothing to choose, for a button.
///
/// A control's action is stored by the system, and one with a setting that has not been
/// chosen cannot be: the extension was stopped each time watchOS looked at it. It listens
/// for as long as was last chosen in the app.
struct ListenNowIntent: AppIntent {
    static let title: LocalizedStringResource = "Listen Now"
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        ListenRequest.ask(.start(nil))
        return .result()
    }
}

struct StopListeningIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Listening"
    static let description = IntentDescription("Stops the recording on your Apple Watch and sends it to your iPhone.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        ListenRequest.ask(.stop)
        return .result()
    }
}
#endif
