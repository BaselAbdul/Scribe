import Foundation
import ScribeInsight

// Started by Claude or ChatGPT, and ended by them. One message on each line, until the
// line is closed.
let arguments = CommandLine.arguments
let author = arguments.firstIndex(of: "--for").flatMap { arguments.indices.contains($0 + 1) ? InsightAuthor(rawValue: arguments[$0 + 1]) : nil } ?? .claude
let connector = Connector(author: author == .chatGPT ? .chatGPT : .claude)

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty, let reply = connector.answer(Data(line.utf8)) else { continue }
    FileHandle.standardOutput.write(reply + Data("\n".utf8))
}
