import Foundation
import ScribeCore

/// Whether some words are English.
public enum EnglishText {

    /// Roman letters are not enough. "Ye zaroori hai" is in Roman letters too.
    public static func isEnglish(_ text: String) -> Bool {
        guard !hasOtherLetters(text) else { return false }
        let words = EvidenceMatcher.plainWords(text)
        return words.filter(roman.contains).count < max(1, words.count / 6 + 1)
    }

    /// One Urdu word in an English sentence is enough to stop somebody who cannot read it.
    public static func hasOtherLetters(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F && !(0x1E00...0x1EFF).contains($0.value) }
    }

    /// Urdu and Hindi as people type them. Nothing here is an English word, so "main" is
    /// not, although it is one of the commonest.
    private static let roman = Set("""
        hai hain ka ki ke ko nahi nahin kya aur mein ye yeh woh wo karo karna karunga karenge karega dunga denge dega bhej gaya tha thi kar acha accha theek thik haan ji
        bhi toh abhi kal aaj parso parson tak se hum aap bohot bahut agle agla agli hafte hafta subah shaam raat mahine somwar mangalwar budhwar jumerat jummah itwar
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}

extension Evidence {
    /// The words to show in a summary, which are always English. `nil` while there is no
    /// English for them yet.
    public var shown: String? { EnglishText.isEnglish(quote) ? quote : english }

    /// What it was said in, for as long as that is all there is to show.
    public var language: String {
        quote.unicodeScalars.contains { (0x900...0x97F).contains($0.value) } ? "Hindi" : EnglishText.hasOtherLetters(quote) ? "Urdu" : "Urdu or Hindi"
    }
}

/// Puts the whole of a summary into English.
///
/// A summary is for whoever has to act on it, and it is one thing: half of it in letters
/// that the reader may not know is half a summary. What was really said stays beside the
/// English for checking, and stays in the transcript.
public enum EnglishSummary {

    /// Every piece of it that is not in English yet, once each.
    public static func missing(in insights: MeetingInsights) -> [String] {
        var seen: Set<String> = [], found: [String] = []
        func look(_ text: String?) { if let text, !EnglishText.isEnglish(text), seen.insert(text).inserted { found.append(text) } }
        for line in insights.brief { look(line.text) }
        for one in insights.insights {
            look(one.text)
            look(one.duePhrase)
            for change in one.history { look(change.from); look(change.to) }
            for evidence in one.evidence where evidence.shown == nil { look(evidence.quote) }
        }
        for note in insights.notes ?? [] { look(note.text); if note.evidence.shown == nil { look(note.evidence.quote) } }
        for part in insights.outline?.parts ?? [] { look(part.title); look(part.gist) }
        insights.alsoDiscussed.forEach(look)
        return found
    }

    public static func filling(_ insights: MeetingInsights, with english: [String: String]) -> MeetingInsights {
        var after = insights
        func put(_ text: String) -> String { EnglishText.isEnglish(text) ? text : english[text] ?? text }
        for index in after.brief.indices { after.brief[index].text = put(after.brief[index].text) }
        for index in after.insights.indices {
            after.insights[index].text = put(after.insights[index].text)
            after.insights[index].duePhrase = after.insights[index].duePhrase.map(put)
            after.insights[index].history = after.insights[index].history.map { InsightChange(from: put($0.from), to: put($0.to), at: $0.at) }
            for at in after.insights[index].evidence.indices where after.insights[index].evidence[at].shown == nil {
                after.insights[index].evidence[at].english = english[after.insights[index].evidence[at].quote]
            }
        }
        for index in (after.notes ?? []).indices {
            after.notes![index].text = put(after.notes![index].text)
            if after.notes![index].evidence.shown == nil { after.notes![index].evidence.english = english[after.notes![index].evidence.quote] }
        }
        for index in (after.outline?.parts ?? []).indices {
            after.outline!.parts[index].title = put(after.outline!.parts[index].title)
            after.outline!.parts[index].gist = put(after.outline!.parts[index].gist)
        }
        after.alsoDiscussed = after.alsoDiscussed.map(put)
        return after
    }
}
