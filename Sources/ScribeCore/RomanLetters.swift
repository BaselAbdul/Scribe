import Foundation

/// Urdu and Hindi as people type them in messages.
///
/// For comparing what two recognisers heard, when one writes میٹنگ, the other मीटिंग and a
/// third "meeting". It is not for reading a whole transcript: Urdu leaves its short vowels
/// out, and where no other reading has the word they are guessed.
public enum RomanLetters {

    /// - Parameter other: another reading of the same words. A word that sounds the same
    ///   in it is spelled the same.
    public static func write(_ text: String, like other: String = "") -> String {
        // Only from a word whose vowels are written, or both would end up with the guesses.
        var typed: [String: String] = [:], spelled: [String: String] = [:]
        for word in words(other) where !isUrdu(word) {
            let key = sound(word)
            guard key.count > 1 else { continue }
            if isRoman(word) { typed[key] = typed[key] ?? word } else { spelled[key] = spelled[key] ?? plain(word) }
        }
        let all = words(text)
        var out: [String] = [], index = 0
        while index < all.count {
            let word = all[index], known = isUrdu(word) ? typed.merging(spelled) { a, _ in a } : typed
            index += 1
            // دیں گے and देंगे, ان کا and उनका.
            if isUrdu(word), index < all.count, isUrdu(all[index]), let one = known[sound(word) + sound(all[index])], sound(word).count > 0, joins.contains(all[index]) {
                out.append(one)
                index += 1
            } else if index < all.count, ["گا", "گی"].contains(all[index]), case let guess = spell(word, known), word.hasSuffix("وں"), guess.hasSuffix("on") {
                // "I will do": کروں گا.
                out.append(guess.dropLast(2) + "un")
            } else { out.append(spell(word, known)) }
        }
        return out.joined(separator: " ")
    }

    private static let joins: Set<String> = ["گا", "گی", "گے", "کا", "کی", "کے", "کو", "سے", "نے"]

    /// A c is a k in "client", and only the letter is different.
    private static func sound(_ word: String) -> String {
        let key = SoundSkeleton.wordKey(word)
        return isRoman(word) && word.first == "c" && !word.hasPrefix("ch") && !word.hasPrefix("ce") && !word.hasPrefix("ci") ? "k" + key.dropFirst() : key
    }

    private static func isUrdu(_ word: String) -> Bool { word.unicodeScalars.contains { (0x600...0x6FF).contains($0.value) } }

    private static func spell(_ word: String, _ known: [String: String]) -> String {
        if isRoman(word) { return word }
        if let common = common[word], word != "میں" { return common }
        let key = sound(word)
        if let same = known[key] { return same }
        // "budget" has a d that بجٹ leaves out, and it is still the same word heard.
        let near = key.count < 3 ? nil : known.filter { $0.key.first == key.first && $0.key.count >= 3 }.map { (SoundSkeleton.similarity($0.key, key), $0.value) }.max { $0 < $1 }
        return near.flatMap { $0.0 >= 0.5 ? $0.1 : nil } ?? plain(word)
    }

    private static func words(_ text: String) -> [String] {
        text.precomposedStringWithCompatibilityMapping.lowercased().split { character in
            !character.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil || $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark }
        }.map(String.init)
    }

    private static func isRoman(_ word: String) -> Bool { word.unicodeScalars.allSatisfy(\.isASCII) }

    private static func plain(_ word: String) -> String {
        if let common = common[word] { return common }
        if isRoman(word) { return word }
        let roman = word.unicodeScalars.contains { (0x900...0x97F).contains($0.value) } ? hindi(word) : urdu(word)
        return String(String.UnicodeScalarView(roman.unicodeScalars.filter(\.isASCII)))
    }

    // MARK: Hindi

    private static func hindi(_ word: String) -> String {
        // A consonant carries an "a" unless another vowel follows it.
        var sounds: [(consonant: String, vowel: String?)] = []      // nil is the "a" nobody wrote
        for scalar in word.decomposedStringWithCanonicalMapping.unicodeScalars {
            let letter = Character(scalar)
            if scalar.value == 0x93C {
                if let last = sounds.last, let other = dotted[last.consonant] { sounds[sounds.count - 1].consonant = other }
            } else if let consonant = hindiConsonants[letter] { sounds.append((consonant, nil)) } else if let vowel = hindiSigns[letter], !sounds.isEmpty {
                sounds[sounds.count - 1].vowel = vowel
            } else if let vowel = hindiVowels[letter] { sounds.append(("", vowel)) } else if scalar.value == 0x901 || scalar.value == 0x902, !sounds.isEmpty {
                sounds.append(("n", ""))
            } else if let digit = scalar.properties.numericValue { sounds.append((String(Int(digit)), "")) }
        }
        // It is not said at the end, or between two syllables that have vowels of their own.
        if sounds.count > 1, sounds[sounds.count - 1].vowel == nil { sounds[sounds.count - 1].vowel = "" }
        for index in sounds.indices.reversed() where index > 0 && index + 1 < sounds.count && sounds[index].vowel == nil {
            if sounds[index - 1].vowel != "", sounds[index + 1].vowel != "" { sounds[index].vowel = "" }
        }
        return sounds.map { $0.consonant + ($0.vowel ?? "a") }.joined()
    }

    private static let hindiConsonants: [Character: String] = [
        "क": "k", "ख": "kh", "ग": "g", "घ": "gh", "ङ": "n", "च": "ch", "छ": "chh", "ज": "j", "झ": "jh", "ञ": "n", "ट": "t", "ठ": "th", "ड": "d", "ढ": "dh", "ण": "n",
        "त": "t", "थ": "th", "द": "d", "ध": "dh", "न": "n", "प": "p", "फ": "ph", "ब": "b", "भ": "bh", "म": "m", "य": "y", "र": "r", "ल": "l", "व": "v",
        "श": "sh", "ष": "sh", "स": "s", "ह": "h",
    ]
    private static let dotted = ["k": "q", "kh": "kh", "g": "gh", "j": "z", "ph": "f", "d": "r", "dh": "rh"]
    private static let hindiSigns: [Character: String] = ["ा": "a", "ि": "i", "ी": "i", "ु": "u", "ू": "u", "े": "e", "ै": "ai", "ो": "o", "ौ": "au", "ॉ": "o", "ॅ": "a", "ृ": "ri", "्": ""]
    private static let hindiVowels: [Character: String] = ["अ": "a", "आ": "a", "इ": "i", "ई": "i", "उ": "u", "ऊ": "u", "ए": "e", "ऐ": "ai", "ओ": "o", "औ": "au", "ऑ": "o", "ऋ": "ri"]

    // MARK: Urdu

    private static func urdu(_ word: String) -> String {
        var out = ""
        let letters = Array(word)
        func isVowel(_ character: Character?) -> Bool { character.map { "aeiou".contains($0) } ?? false }
        for (index, letter) in letters.enumerated() {
            let isLast = index == letters.count - 1, isFirst = index == 0
            var sound: String
            switch letter {
            case "ا", "آ", "أ": sound = isVowel(out.last) ? "" : "a"
            case "و": sound = isFirst || isVowel(out.last) ? "w" : "o"
            case "ی", "ي", "ئ": sound = isFirst || (isVowel(out.last) && !isLast) ? "y" : "i"
            case "ے": sound = "e"
            case "ہ", "ه", "ۃ": sound = isLast ? (isVowel(out.last) ? "h" : "a") : "h"
            case "ھ": sound = "h"
            case "ع": sound = isFirst ? "a" : ""
            default: sound = urduLetters[letter] ?? letter.unicodeScalars.first?.properties.numericValue.map { String(Int($0)) } ?? ""
            }
            // Two consonants in a row have a short vowel between them that is not written.
            if let first = sound.first, first.isLetter, !isVowel(first), let last = out.last, last.isLetter, !isVowel(last), letter != "ھ", !isLast || letters.count <= 3 { sound = "a" + sound }
            out += sound
        }
        return out
    }

    private static let urduLetters: [Character: String] = [
        "ب": "b", "پ": "p", "ت": "t", "ٹ": "t", "ث": "s", "ج": "j", "چ": "ch", "ح": "h", "خ": "kh", "د": "d", "ڈ": "d", "ذ": "z", "ر": "r", "ڑ": "r", "ز": "z", "ژ": "zh",
        "س": "s", "ش": "sh", "ص": "s", "ض": "z", "ط": "t", "ظ": "z", "غ": "gh", "ف": "f", "ق": "q", "ک": "k", "ك": "k", "گ": "g", "ل": "l", "م": "m", "ن": "n", "ں": "n",
    ]

    /// The words that come up in every sentence, whose spelling follows no rule.
    private static let common: [String: String] = Dictionary("""
        میں main|ہے hai|ہیں hain|نہیں nahin|یہ ye|وہ wo|کہ ke|کی ki|کا ka|کے ke|کو ko|سے se|نے ne|پر par|اور aur|تو to|بھی bhi|ہی hi|جی ji|ہاں han|نہ na|کیا kya|ہو ho|گا ga|گی gi|گے ge|دوں dun|
        کر kar|کل kal|آج aj|اب ab|ہم ham|آپ ap|تم tum|اس is|ان un|جو jo|کچھ kuchh|ایک ek|دو do|اسے ise|انہیں unhen|تین tin|ٹھیک thik|بات bat|کام kam|تھا tha|تھی thi|تھے the|رہا raha|رہی rahi|رہے rahe|گیا gaya|گئی gai|گئے gae|
        دیا diya|دی di|دے de|لیا liya|لے le|کیوں kyun|کب kab|کہاں kahan|کون kaun|مجھے mujhe|ہمیں hamen|انہوں unhon|اچھا achchha|بہت bahut|پھر phir|بھیج bhej|جائے jae|ہوا hua|ہوئی hui|سب sab|ساتھ sath|لیکن lekin|
        में mein|मैं main|है hai|हैं hain|नहीं nahin|यह ye|ये ye|वह wo|वो wo|कि ke|और aur|जी ji|हाँ han|हां han|न na|हम ham|आज aj|आप ap|बात bat|काम kam|क्या kya|ठीक thik|क्यों kyun|मुझे mujhe|गई gai|गए gae|जाए jae|हमें hamen|अच्छा achchha
        """.split(whereSeparator: { $0 == "|" || $0 == "\n" }).compactMap { entry -> (String, String)? in
            let parts = entry.split(separator: " ")
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }, uniquingKeysWith: { a, _ in a })
}
