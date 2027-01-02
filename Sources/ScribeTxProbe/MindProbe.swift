import Foundation
import ScribeCore
import ScribeInsight
import ScribeMind

/// Tests how well meetings are understood, on ones whose answers are known.
///
/// `--mind <cases.txt>… [model] [joined]` for the invented meetings, printed in full. With
/// `against=<file>` it fails when something is missed that was found when the file was
/// written, and with `record=<file>` it writes the file.
/// `--mind-real <library> <session id>…` for real ones, which prints numbers only.
enum MindProbe {

    struct Expected { var kinds: Set<String>; var owner: String?; var due: String?; var lines: Set<Int>; var isTrap: Bool }
    struct Case { var title: String; var lines: [(who: String, text: String)]; var expected: [Expected] }

    static func parse(_ text: String) -> [Case] {
        var cases: [Case] = [], named: [String: Int] = [:]
        for line in text.components(separatedBy: "\n") where !line.hasPrefix("//") && !line.isEmpty {
            if line.hasPrefix("== ") { cases.append(Case(title: String(line.dropFirst(3)), lines: [], expected: [])); named = [:]; continue }
            let parts = line.components(separatedBy: " {"), spoken = parts[0].components(separatedBy: ": ")
            let number = cases[cases.count - 1].lines.count
            cases[cases.count - 1].lines.append((spoken[0], spoken.dropFirst().joined(separator: ": ")))
            guard parts.count > 1 else { continue }
            for note in parts[1].dropLast().components(separatedBy: ";") {
                var words = note.split(separator: " ").map(String.init), name: String?
                if words.first?.hasPrefix("#") == true { name = words.removeFirst() }
                if let name, let index = named[name] {
                    cases[cases.count - 1].expected[index].lines.insert(number)
                    if words.isEmpty { continue }
                }
                let isTrap = words.first?.hasPrefix("-") == true
                let expected = Expected(kinds: Set((words.first ?? "").drop { $0 == "-" }.components(separatedBy: "|").filter { !$0.isEmpty }),
                                        owner: words.count > 1 ? words[1] : nil, due: words.count > 2 ? words[2] : nil, lines: [number], isTrap: isTrap)
                if let name, let index = named[name] {
                    cases[cases.count - 1].expected[index].kinds = expected.kinds
                    cases[cases.count - 1].expected[index].owner = expected.owner
                    cases[cases.count - 1].expected[index].due = expected.due
                } else {
                    cases[cases.count - 1].expected.append(expected)
                    if let name { named[name] = cases[cases.count - 1].expected.count - 1 }
                }
            }
        }
        return cases
    }

    /// One long meeting made of all of them, which is how chapters get tested.
    static func joined(_ cases: [Case]) -> Case {
        cases.reduce(into: Case(title: "All in one", lines: [], expected: [])) { whole, part in
            let shift = whole.lines.count
            whole.expected += part.expected.map { var one = $0; one.lines = Set(one.lines.map { $0 + shift }); return one }
            whole.lines += part.lines
        }
    }

    /// What was found before, by the title of the meeting and the lines of each finding.
    typealias Record = [String: [String]]

    static func run(_ urls: [URL], model name: String, together: Bool, against: URL? = nil, record: URL? = nil, keep: URL? = nil, rejudge: URL? = nil) async throws {
        /// What was read, so that the judge alone can be tried again in a minute.
        struct Kept: Codable { var insights: MeetingInsights; var numbers: [UUID: Int] }
        var kept: [String: Kept] = [:]
        let before = try rejudge.map { try JSONDecoder().decode([String: Kept].self, from: Data(contentsOf: $0)) }
        let earlier = try against.map { try JSONDecoder().decode(Record.self, from: Data(contentsOf: $0)) } ?? [:]
        var now: Record = [:], lost: [String] = []
        let model = OllamaClient(model: name)
        let health = await model.health()
        guard health == .ready else { print(health.explanation); exit(1) }
        let all = try urls.flatMap { parse(try String(contentsOf: $0, encoding: .utf8)) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 10))!
        let stamp = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        var found = 0, wanted = 0, promises = (found: 0, wanted: 0), owners = 0, dates = 0, traps = 0, extra = 0, listed = 0, foreign = 0

        for one in together ? [joined(all)] : all {
            let names = Array(Set(one.lines.map(\.who)).subtracting(["Somebody", "Screen"])).sorted()
            let spoken = one.lines.enumerated().filter { $0.element.who != "Screen" }
            var session = Session(title: one.title, createdAt: start, duration: Double(one.lines.count) * 5, tracks: [],
                                  transcript: spoken.map { index, line in
                                      TranscriptSegment(text: line.text, startMediaTime: Double(index) * 5, endMediaTime: Double(index) * 5 + 4.5,
                                                        source: .mixed, speakerID: line.who == "Somebody" ? nil : line.who)
                                  })
            let shown = one.lines.enumerated().filter { $0.element.who == "Screen" }
            let screens = shown.map { ScreenTextEntry(text: $0.element.text.replacingOccurrences(of: " · ", with: "\n"), mediaTime: Double($0.offset) * 5) }
            if !screens.isEmpty { session.screenText = screens }
            session.people = names.map { SessionPerson(id: $0, name: $0 == "You" ? nil : $0, isUser: $0 == "You") }
            let clock = ContinuousClock().now
            let result: MeetingInsights, numbers: [UUID: Int]
            if let old = before?[one.title] {
                result = try await MeetingAnalyst(model: model).judgeAgain(old.insights, people: session.people ?? [])
                numbers = old.numbers
            } else {
                result = try await MeetingAnalyst(model: model).understand(MeetingText(session: session, deep: nil), id: session.id)
                numbers = Dictionary(uniqueKeysWithValues: zip(session.transcript.map(\.id) + screens.map(\.id), spoken.map(\.offset) + shown.map(\.offset)))
            }
            kept[one.title] = Kept(insights: result, numbers: numbers)
            let seconds = clock.duration(to: ContinuousClock().now).components.seconds
            let prominent = result.insights.filter(\.isProminent), folded = result.insights.filter { !$0.isProminent }
            func lines(_ insight: Insight) -> Set<Int> { Set(insight.evidence.flatMap(\.lineIDs).compactMap { numbers[$0] }) }

            print("\n== \(one.title) (\(one.lines.count) lines, \(seconds)s)")
            print("   name: \(result.title ?? "none")")
            for line in result.brief { print("   | \(line.text)") }
            var used: Set<UUID> = []
            for want in one.expected {
                let hits = prominent.filter { want.kinds.contains($0.kind.rawValue) && !lines($0).isDisjoint(with: want.lines) }
                let said = want.lines.sorted().map { one.lines[$0].text }.joined(separator: " / ")
                if want.isTrap {
                    if let hit = hits.first { traps += 1; print("  TRAP   \(hit.kind.rawValue): \(hit.text)") }
                    continue
                }
                wanted += 1
                let isPromise = want.kinds == ["commitment"]
                if isPromise { promises.wanted += 1 }
                guard let hit = hits.first(where: { want.owner == nil || $0.ownerID == want.owner }) ?? hits.first else {
                    if let put = folded.first(where: { want.kinds.contains($0.kind.rawValue) && !lines($0).isDisjoint(with: want.lines) }) { print("  FOLDED as \(put.verdict!.rawValue): \(put.text)") }
                    print("  MISSED \(want.kinds.sorted().joined(separator: "|")): \(said)")
                    continue
                }
                found += 1
                now[one.title, default: []].append(said)
                if isPromise { promises.found += 1 }
                used.insert(hit.id)
                if let owner = want.owner, hit.ownerID != owner { owners += 1; print("  OWNER  \(hit.ownerID ?? "nobody") not \(owner): \(hit.text)") }
                if let due = want.due, due != "*" {
                    let got = hit.dueDate.map { $0.formatted(stamp) } ?? "-"
                    if got != due { dates += 1; print("  DATE   \(got) not \(due) (\(hit.duePhrase ?? "nothing said")): \(hit.text)") }
                }
            }
            listed += prominent.count
            for part in result.outline?.parts ?? [] { print("  part   \(formatDuration(part.start)) \(part.title)\(part.isChat ? " (chat)" : ""): \(part.gist)") }
            for one in folded { print("  \(one.verdict == .trivial ? "small " : "odd   ") \(one.kind.rawValue): \(one.text)") }
            for said in earlier[one.title] ?? [] where now[one.title]?.contains(said) != true { lost.append("\(one.title): \(said)") }
            if let refused = result.refused, refused > 0 { print("  could not be proved: \(refused)") }
            for insight in prominent where !used.contains(insight.id) {
                extra += 1
                print("  also   \(insight.kind.rawValue)\(insight.ownerID.map { " (\($0))" } ?? ""): \(insight.text)")
            }
            for topic in result.alsoDiscussed { print("  topic  \(topic)") }
            // Everything in a summary is to be in English.
            for evidence in result.insights.flatMap(\.evidence) { if let english = evidence.english { print("  said   \(evidence.quote)\n         \(english)") } }
            let left = EnglishSummary.missing(in: result)
            foreign += left.count
            for text in left { print("  NOT ENGLISH \(text)") }
            let minutes = Dictionary(grouping: result.coverage, by: \.status).mapValues { Int($0.reduce(0) { $0 + $1.end - $1.start }) }
            print("  seconds: " + CoverageSpan.Status.allCases.map { "\($0.rawValue) \(minutes[$0] ?? 0)" }.joined(separator: ", "))
        }
        print("\n\(name): found \(found)/\(wanted), promises \(promises.found)/\(promises.wanted), wrong owner \(owners), wrong date \(dates), traps \(traps), others listed \(extra) of \(listed) (\(listed == 0 ? 0 : 100 * extra / listed)%), not in English \(foreign)")
        await model.unload()
        if let keep { try JSONEncoder().encode(kept).write(to: keep) }
        if let record {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(now).write(to: record)
        }
        for one in lost { print("LOST since last time: \(one)") }
        if !lost.isEmpty || traps > 0 && against != nil { exit(1) }
    }

    /// Whether a real library can still be opened, all of it. Reads, writes nothing, and prints
    /// only numbers.
    static func check(_ library: URL) {
        let store = SessionStore(root: library), began = Date(), all = store.loadAll(), took = Date().timeIntervalSince(began)
        let folders = ((try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)) ?? []).filter { UUID(uuidString: $0.lastPathComponent) != nil && FileManager.default.fileExists(atPath: $0.appendingPathComponent("session.json").path) }
        let insights = InsightStore(store: store), read = all.filter { FileManager.default.fileExists(atPath: insights.url(for: $0.id).path) }, opened = insights.loadAll(read.map(\.id))
        let same = all.filter { one in (try? JSONEncoder().encode(one)).flatMap { try? JSONDecoder().decode(Session.self, from: $0) } == one }.count
        print("\(folders.count) meetings in the folder, \(all.count) opened in \(String(format: "%.2f", took)) s, \(same) the same after saving and opening again")
        print("\(read.count) have been read, \(opened.count) of those results opened, \(opened.reduce(0) { $0 + $1.insights.count }) findings")
        let ledger = PromiseLedger.build(from: opened.compactMap { found in all.first { $0.id == found.sessionID }.map { LedgerMeeting(id: $0.id, title: $0.title, date: $0.createdAt, people: $0.people ?? [], insights: found) } })
        print("\(ledger.count) promises, \(all.reduce(0) { $0 + $1.transcript.count }) lines, \(all.count { store.soundIsInCloud($0) }) with their sound only in iCloud")
    }

    /// Real meetings. Nothing anybody said is printed.
    static func runReal(_ library: URL, _ ids: [UUID], model name: String = OllamaClient.defaultModel) async throws {
        let store = SessionStore(root: library), model = OllamaClient(model: name)
        for id in ids {
            let session = try store.load(id: id), clock = ContinuousClock().now
            let deep = (try? Data(contentsOf: store.directory(for: id).appendingPathComponent("deep-transcript.json")))
                .flatMap { try? JSONDecoder().decode(DeepResult.self, from: $0) }
            let result = try await MeetingAnalyst(model: model).understand(MeetingText(session: session, deep: deep), id: id)
            let seconds = clock.duration(to: ContinuousClock().now).components.seconds
            let kinds = Dictionary(grouping: result.insights, by: \.kind).mapValues(\.count)
            let minutes = Dictionary(grouping: result.coverage, by: \.status).mapValues { Int($0.reduce(0) { $0 + $1.end - $1.start }) }
            print("\(id.uuidString.prefix(8)) \(Int(session.duration))s, \(session.transcript.count) lines, read in \(seconds)s")
            print("  " + InsightKind.allCases.map { "\($0.rawValue) \(kinds[$0] ?? 0)" }.joined(separator: ", "))
            print("  owners \(result.insights.count { $0.ownerID != nil }), dates \(result.insights.count { $0.dueDate != nil }), brief \(result.brief.count), topics \(result.alsoDiscussed.count)")
            print("  seconds: " + CoverageSpan.Status.allCases.map { "\($0.rawValue) \(minutes[$0] ?? 0)" }.joined(separator: ", "))
        }
        await model.unload()
    }
}
