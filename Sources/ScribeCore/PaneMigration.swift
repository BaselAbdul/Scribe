/// Where a saved choice of pane leads since the window was reorganised around
/// meetings.
///
/// Old names keep working because they are in people's settings and in the control
/// channel's scripts, and neither knows that anything moved.
public enum PaneMigration {
    public static let panes = ["today", "meetings", "promises", "ask", "live", "settings"]

    public static func pane(for stored: String) -> String {
        switch stored {
        case "sessions": "meetings"
        case "search": "ask"
        case "transcript": "live"
        case "permissions": "settings"
        default: panes.contains(stored) ? stored : "today"
        }
    }
}
