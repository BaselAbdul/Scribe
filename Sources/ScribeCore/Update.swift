import Foundation

/// A newer Scribe, as GitHub describes it.
public struct Update: Sendable, Equatable, Codable {
    public var version: String
    /// The first few lines of what changed, without their marks.
    public var news: [String]
    public var page: URL

    public static let address = URL(string: "https://api.github.com/repos/BaselAbdul/Scribe/releases/latest")!
    private static let home = "https://github.com/BaselAbdul/Scribe/"

    public static func read(_ data: Data, installed: String) -> Update? {
        struct Release: Decodable { var tag_name: String; var body: String?; var html_url: String; var draft, prerelease: Bool? }
        guard let release = try? JSONDecoder().decode(Release.self, from: data), release.draft != true, release.prerelease != true,
              // Whatever answers, nobody is sent anywhere else.
              release.html_url.hasPrefix(home), let page = URL(string: release.html_url) else { return nil }
        let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
        guard let new = numbers(version), let old = numbers(installed), old.lexicographicallyPrecedes(new) else { return nil }
        let news = (release.body ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") }
            .prefix(4).map { String($0.dropFirst(2)).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") }
        return Update(version: version, news: Array(news), page: page)
    }

    private static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        let known = parts.compactMap(\.self)
        return known + Array(repeating: 0, count: max(0, 4 - known.count))
    }

    /// - Parameter allowed: `nil` until the user has been asked.
    public static func mayLook(allowed: Bool?, last: Date?, isRecording: Bool, now: Date = Date()) -> Bool {
        allowed == true && !isRecording && last.map { now.timeIntervalSince($0) >= 20 * 3_600 } ?? true
    }
}
