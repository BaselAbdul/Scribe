import Foundation

/// Moves recordings from one folder to another.
///
/// Separate from `SessionStore` because changing where recordings are saved and
/// moving the ones already saved are different decisions, and conflating them
/// would mean every change of folder silently copied every meeting ever
/// recorded. On an external disk that is minutes of work and tens of gigabytes,
/// so the user is asked rather than assumed.
public enum SessionRelocation {

    /// What happened, per recording rather than in aggregate.
    ///
    /// A partial move is the expected case — a disk fills up, one file is open
    /// elsewhere — and it has to be reportable without pretending the whole
    /// thing either worked or did not.
    public struct Outcome: Sendable, Equatable {
        public struct Failure: Sendable, Equatable {
            public let name: String
            public let reason: String

            public init(name: String, reason: String) {
                self.name = name
                self.reason = reason
            }
        }

        public var moved: Int = 0
        public var skipped: Int = 0
        public var failures: [Failure] = []

        public init() {}

        public var isCompleteSuccess: Bool { failures.isEmpty }

        /// One sentence, in the terms the user thinks in.
        public var summary: String {
            if moved == 0 && failures.isEmpty && skipped == 0 {
                return "There was nothing to move."
            }
            var parts: [String] = []
            if moved > 0 {
                parts.append("Moved \(moved) recording\(moved == 1 ? "" : "s")")
            }
            if skipped > 0 {
                parts.append("\(skipped) \(skipped == 1 ? "was" : "were") already there")
            }
            if !failures.isEmpty {
                parts.append("\(failures.count) could not be moved")
            }
            return parts.joined(separator: ", ") + "."
        }
    }

    /// How many recordings are in a folder, and how much room they take.
    ///
    /// Asked before the move so the user can be told the size of what they are
    /// agreeing to, rather than finding out while it happens.
    public static func survey(_ root: URL) -> (count: Int, bytes: Int64) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root,
                                                        includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])
        else { return (0, 0) }

        var count = 0
        var bytes: Int64 = 0
        for entry in entries where isSessionDirectory(entry) {
            count += 1
            bytes += size(of: entry)
        }
        return (count, bytes)
    }

    /// Moves every recording from one folder into another.
    ///
    /// Uses `moveItem`, which across volumes copies and only then removes the
    /// original, so an interrupted move leaves the recording readable in one
    /// place or the other and never in neither. Nothing is overwritten: a
    /// destination that already holds a recording of the same name is left
    /// alone and counted as skipped, because the alternative is deciding on the
    /// user's behalf which copy of a meeting to destroy.
    public static func move(from source: URL,
                            to destination: URL,
                            progress: (@Sendable (Int, Int) -> Void)? = nil) -> Outcome {
        var outcome = Outcome()
        let fm = FileManager.default

        guard source.standardizedFileURL != destination.standardizedFileURL else {
            return outcome
        }
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            outcome.failures.append(.init(name: destination.lastPathComponent,
                                          reason: error.localizedDescription))
            return outcome
        }

        guard let entries = try? fm.contentsOfDirectory(at: source,
                                                        includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])
        else { return outcome }

        let sessions = entries.filter(isSessionDirectory)
        for (index, entry) in sessions.enumerated() {
            progress?(index, sessions.count)
            let target = destination.appendingPathComponent(entry.lastPathComponent,
                                                            isDirectory: true)
            if fm.fileExists(atPath: target.path) {
                outcome.skipped += 1
                continue
            }
            do {
                try fm.moveItem(at: entry, to: target)
                outcome.moved += 1
            } catch {
                outcome.failures.append(.init(name: entry.lastPathComponent,
                                              reason: error.localizedDescription))
            }
        }
        progress?(sessions.count, sessions.count)
        return outcome
    }

    /// A recording's folder is a UUID, which is what distinguishes it from the
    /// `Exports` folder and anything else the user has put here.
    static func isSessionDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        return UUID(uuidString: url.lastPathComponent) != nil
    }

    static func size(of directory: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: directory,
                                             includingPropertiesForKeys: [.fileSizeKey],
                                             options: [.skipsHiddenFiles])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            total += Int64(size)
        }
        return total
    }
}
