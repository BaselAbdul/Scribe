import Foundation
import ScribeCore
import ScribeInsight
import ScribeMind

/// Tests how well meetings are understood, on ones whose answers are known.
///
/// `--mind <cases.txt> [model] [joined]` for the invented meetings, printed in full.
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

    static func run(_ url: URL, model name: String, together: Bool) async throws {
        let model = OllamaClient(model: name)
        let health = await model.health()
        guard health == .ready else { print(health.explanation); exit(1) }
        let all = parse(try String(contentsOf: url, encoding: .utf8))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 10))!
        let stamp = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        var found = 0, wanted = 0, promises = (found: 0, wanted: 0), owners = 0, dates = 0, traps = 0, extra = 0, foreign = 0

        for one in together ? [joined(all)] : all {
            let names = Array(Set(one.lines.map(\.who))).sorted()
            var session = Session(title: one.title, createdAt: start, duration: Double(one.lines.count) * 5, tracks: [],
                                  transcript: one.lines.enumerated().map { index, line in
                                      TranscriptSegment(text: line.text, startMediaTime: Double(index) * 5, endMediaTime: Double(index) * 5 + 4.5,
                                                        source: .mixed, speakerID: line.who)
                                  })
            session.people = names.map { SessionPerson(id: $0, name: $0 == "You" ? nil : $0, isUser: $0 == "You") }
            let clock = ContinuousClock().now
            let result = try await MeetingAnalyst(model: model).understand(MeetingText(session: session, deep: nil), id: session.id)
            let seconds = clock.duration(to: ContinuousClock().now).components.seconds
            let numbers = Dictionary(uniqueKeysWithValues: session.transcript.enumerated().map { ($1.id, $0) })
            func lines(_ insight: Insight) -> Set<Int> { Set(insight.evidence.flatMap(\.lineIDs).compactMap { numbers[$0] }) }

            print("\n== \(one.title) (\(one.lines.count) lines, \(seconds)s)")
            for line in result.brief { print("   | \(line.text)") }
            var used: Set<UUID> = []
            for want in one.expected {
                let hits = result.insights.filter { want.kinds.contains($0.kind.rawValue) && !lines($0).isDisjoint(with: want.lines) }
                let said = want.lines.sorted().map { one.lines[$0].text }.joined(separator: " / ")
                if want.isTrap {
                    if let hit = hits.first { traps += 1; print("  TRAP   \(hit.kind.rawValue): \(hit.text)") }
                    continue
                }
                wanted += 1
                let isPromise = want.kinds == ["commitment"]
                if isPromise { promises.wanted += 1 }
                guard let hit = hits.first(where: { want.owner == nil || $0.ownerID == want.owner }) ?? hits.first else {
                    print("  MISSED \(want.kinds.sorted().joined(separator: "|")): \(said)")
                    continue
                }
                found += 1
                if isPromise { promises.found += 1 }
                used.insert(hit.id)
                if let owner = want.owner, hit.ownerID != owner { owners += 1; print("  OWNER  \(hit.ownerID ?? "nobody") not \(owner): \(hit.text)") }
                if let due = want.due, due != "*" {
                    let got = hit.dueDate.map { $0.formatted(stamp) } ?? "-"
                    if got != due { dates += 1; print("  DATE   \(got) not \(due) (\(hit.duePhrase ?? "nothing said")): \(hit.text)") }
                }
            }
            for insight in result.insights where !used.contains(insight.id) {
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
        print("\n\(name): found \(found)/\(wanted), promises \(promises.found)/\(promises.wanted), wrong owner \(owners), wrong date \(dates), traps \(traps), others listed \(extra), not in English \(foreign)")
        await model.unload()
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
