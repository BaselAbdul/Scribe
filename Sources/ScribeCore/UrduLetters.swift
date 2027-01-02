import Foundation

/// Writes in Urdu letters what was heard in Hindi ones.
///
/// It is one spoken language with two alphabets, and the recogniser that hears it best
/// writes the other one. Most letters have a counterpart. What has none is which of four
/// letters an s or a z is, so every word is first looked for in a list, then among the
/// same words as somebody else spelled them, and only then put together by rule.
///
/// This is for reading. What was heard is kept as it was, and that is what the AI gets.
public enum UrduLetters {

    /// - Parameter others: readings of the same moment in Urdu letters, most trusted first.
    /// - Returns: also the words that were only put together by rule.
    public static func write(_ text: String, like others: [String] = []) -> (text: String, unsure: [String]) {
        var words: [(text: String, before: String)] = [], between = "", word = ""
        for character in text {
            if belongs(character) { word.append(character) } else {
                if !word.isEmpty { words.append((word, between)); word = ""; between = "" }
                between.append(character)
            }
        }
        if !word.isEmpty { words.append((word, between)); between = "" }
        guard words.contains(where: { isHindi($0.text) }) || words.contains(where: { isUrdu($0.text) }) else { return (text, []) }

        let spelled = others.map { WordVote.spellings(of: words.map(\.text), in: $0) }
        var out = "", unsure: [String] = [], before = false
        for (index, word) in words.enumerated() {
            var new = word.text
            if isHindi(word.text) {
                if let known = list[folded(word.text)] { new = known } else if let same = spelled.lazy.compactMap({ $0[index] }).first { new = same } else {
                    let (made, isKnown) = spell(word.text)
                    new = made
                    if !isKnown { unsure.append(word.text) }
                }
            }
            let isRight = isUrdu(new)
            out += marks(word.before, isRight: before || index == 0 && isRight) + new
            before = isRight
        }
        return (out + marks(between, isRight: before), unsure)
    }

    private static func marks(_ text: String, isRight: Bool) -> String {
        guard isRight else { return text.replacingOccurrences(of: "।", with: ".") }
        return String(text.map { ["।": "۔", ",": "،", "?": "؟", ";": "؛", ".": "۔"][$0] ?? $0 })
    }

    private static func belongs(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil || $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark } || "'’-%".contains(character)
    }
    private static func isHindi(_ word: String) -> Bool { word.unicodeScalars.contains { (0x900...0x97F).contains($0.value) && $0.value != 0x964 } }
    private static func isUrdu(_ word: String) -> Bool { word.unicodeScalars.contains { (0x600...0x6FF).contains($0.value) } }

    // MARK: One word

    static func spell(_ word: String) -> (text: String, isKnown: Bool) {
        let plain = folded(word)
        if let known = list[plain] { return (known, true) }
        // ان کو, کریں گے: one word there and two here.
        // By code point: to Swift the vowel that an ending begins with belongs to the letter
        // before it.
        func stem(without end: String) -> String? {
            let all = Array(plain.unicodeScalars), last = Array(end.unicodeScalars)
            return all.count > last.count && Array(all.suffix(last.count)) == last ? String(String.UnicodeScalarView(all.dropLast(last.count))) : nil
        }
        for (end, urdu) in endings { if let stem = stem(without: end), let first = pronouns[stem] { return (first + " " + urdu, true) } }
        for (end, urdu) in futures { if let stem = stem(without: end) { return (byRule(stem) + urdu, true) } }
        // لکھ کر, "having written".
        if let stem = stem(without: "कर"), stem.unicodeScalars.count > 1 { return (spell(stem).text + " کر", true) }
        return (byRule(plain), !plain.unicodeScalars.contains { "सजहतफखगकअ".unicodeScalars.contains($0) } || plain.count <= 3)
    }

    /// Without what people write in different ways: the dots, and the moon for the n.
    private static func folded(_ word: String) -> String {
        String(String.UnicodeScalarView(word.decomposedStringWithCanonicalMapping.unicodeScalars.map { $0.value == 0x901 ? Unicode.Scalar(0x902)! : $0 }))
    }

    private static func byRule(_ word: String) -> String {
        let letters = Array(word.unicodeScalars)
        var out = "", vowelBefore = false, index = 0
        while index < letters.count {
            let letter = letters[index], next = index + 1 < letters.count ? letters[index + 1] : nil, isLast = index == letters.count - 1
            if next?.value == 0x93C, let sound = dotted[letter] {
                out += sound
                index += 2
                vowelBefore = false
                continue
            }
            if let sound = consonants[letter] {
                // A doubled letter is written once: बच्चा, अच्छा.
                if next?.value == 0x94D, index + 2 < letters.count, let after = consonants[letters[index + 2]], after.hasPrefix(sound) { index += 2; continue }
                out += sound
                vowelBefore = false
            } else if let sign = signs[letter] {
                // तैयार has one y, and not two.
                out += isLast && (letter == "े" || letter == "ै") ? "ے" : letter == "ै" && next == "य" ? "" : sign
                vowelBefore = true
            } else if let first = vowels[letter] {
                if index == 0 { out += isLast && letter == "ए" ? "اے" : first } else if vowelBefore || letter != "आ" {
                    let joined = switch letter {
                    case "ई", "इ": "ئی"
                    case "ए", "ऐ": isLast ? "ئے" : "ئی"
                    case "ओ", "औ", "उ", "ऊ": "ؤ"
                    default: "ا"
                    }
                    out += joined
                } else { out += "ا" }
                vowelBefore = true
            } else if letter.value == 0x902 { out += isLast ? "ں" : "ن" } else if let digit = letter.properties.numericValue { out += String(Int(digit)) }
            // हुआ has a w that is only heard.
            if letter == "ु", let next, "आईएओ".unicodeScalars.contains(next) { out += "و" }
            index += 1
        }
        return out
    }

    private static let consonants: [Unicode.Scalar: String] = [
        "क": "ک", "ख": "کھ", "ग": "گ", "घ": "گھ", "ङ": "ن", "च": "چ", "छ": "چھ", "ज": "ج", "झ": "جھ", "ञ": "ن", "ट": "ٹ", "ठ": "ٹھ", "ड": "ڈ", "ढ": "ڈھ", "ण": "ن",
        "त": "ت", "थ": "تھ", "द": "د", "ध": "دھ", "न": "ن", "प": "پ", "फ": "پھ", "ब": "ب", "भ": "بھ", "म": "م", "य": "ی", "र": "ر", "ल": "ل", "व": "و",
        "श": "ش", "ष": "ش", "स": "س", "ह": "ہ",
    ]
    private static let dotted: [Unicode.Scalar: String] = ["क": "ق", "ख": "خ", "ग": "غ", "ज": "ز", "फ": "ف", "ड": "ڑ", "ढ": "ڑھ"]
    private static let signs: [Unicode.Scalar: String] = ["ा": "ا", "ि": "", "ी": "ی", "ु": "", "ू": "و", "े": "ی", "ै": "ی", "ो": "و", "ौ": "و", "ॉ": "ا", "ॅ": "ی", "ृ": "ر", "्": ""]
    private static let vowels: [Unicode.Scalar: String] = ["अ": "ا", "आ": "آ", "इ": "ا", "ई": "ای", "उ": "ا", "ऊ": "او", "ए": "ای", "ऐ": "ای", "ओ": "او", "औ": "او", "ऑ": "آ", "ऋ": "ر"]

    private static let pronouns = ["उन": "ان", "इन": "ان", "उस": "اس", "इस": "اس", "आप": "آپ", "जिस": "جس", "किस": "کس", "जिन": "جن", "किन": "کن", "सब": "سب", "हम": "ہم", "तुम": "تم", "मैं": "میں", "उन्हों": "انہوں", "इन्हों": "انہوں", "जिन्हों": "جنہوں", "कर": "کر"]
    private static let endings = [("को", "کو"), ("ने", "نے"), ("से", "سے"), ("का", "کا"), ("की", "کی"), ("के", "کے"), ("में", "میں"), ("पर", "پر"), ("लिए", "لیے")]
    private static let futures = [
        ("ाऊंगा", "اؤں گا"), ("ाऊंगी", "اؤں گی"), ("ाएंगे", "ائیں گے"), ("ाएंगी", "ائیں گی"), ("ाएगा", "ائے گا"), ("ाएगी", "ائے گی"), ("ूंगा", "وں گا"), ("ूंगी", "وں گی"),
        ("ेंगे", "یں گے"), ("ेंगी", "یں گی"), ("ेगा", "ے گا"), ("ेगी", "ے گی"), ("ोगे", "و گے"), ("ोगी", "و گی"),
    ]

    /// Words whose Urdu spelling does not follow from how they sound.
    private static let list: [String: String] = Dictionary("""
        यह یہ|ये یہ|वह وہ|वो وہ|कि کہ|न نہ|ना نہ|छह چھ|छः چھ|छे چھ|क्योंकि کیونکہ|इसलिए اس لیے|लिए لیے|चाहिए چاہیے|चाहिये چاہیے|कीजिए کیجیے|दीजिए دیجیے|लीजिए لیجیے|बताइए بتائیے|होगा ہوگا|होगी ہوگی|होंगे ہوں گے|कैसे کیسے|
        पैसा پیسہ|पैसे پیسے|महीना مہینہ|महीने مہینے|घंटा گھنٹہ|घंटे گھنٹے|रास्ता راستہ|बच्चा بچہ|कमरा کمرہ|हफ़्ता ہفتہ|हफ्ता ہفتہ|हफ़्ते ہفتے|हफ्ते ہفتے|ज़्यादा زیادہ|ज्यादा زیادہ|मसला مسئلہ|मसले مسئلے|मामला معاملہ|मामले معاملے|मुआमला معاملہ|मुआमलात معاملات|
        फ़ैसला فیصلہ|फैसला فیصلہ|फ़ैसले فیصلے|फैसले فیصلے|तरीक़ा طریقہ|तरीका طریقہ|तरीक़े طریقے|तरीके طریقے|शुक्रिया شکریہ|दफ़्तर دفتر|दफ्तर دفتر|क़ीमत قیمت|कीमत قیمت|ख़र्चा خرچہ|खर्चा خرچہ|ख़र्च خرچ|खर्च خرچ|हिसाब حساب|सही صحیح|सुबह صبح|सिर्फ़ صرف|सिर्फ صرف|साहब صاحب|साहिब صاحب|
        वक़्त وقت|वक्त وقت|शहर شہر|बाद بعد|तरफ़ طرف|तरफ طرف|तय طے|शुरू شروع|ख़त्म ختم|खत्म ختم|ग़लत غلط|गलत غلط|ग़लती غلطی|गलती غلطی|ग़लतियां غلطیاں|गलतियां غلطیاں|मतलब مطلب|इजाज़त اجازت|इजाजत اجازت|ज़रूरी ضروری|जरूरी ضروری|ज़रूरत ضرورت|जरूरत ضرورت|ज़रूर ضرور|जरूर ضرور|ज़रा ذرا|जरा ذرا|
        ज़िम्मेदारी ذمہ داری|जिम्मेदारी ذمہ داری|ज़िम्मेदार ذمہ دار|जिम्मेदार ذمہ دار|मुलाक़ात ملاقات|मुलाकात ملاقات|क़रीब قریب|करीब قریب|बाक़ी باقی|बाकी باقی|सवाल سوال|जवाब جواب|ख़बर خبر|खबर خبر|ख़याल خیال|खयाल خیال|ख्याल خیال|ख़राब خراب|खराब خراب|ख़ुद خود|खुद خود|ख़ुदा خدا|खुदा خدا|हाफ़िज़ حافظ|हाफिज حافظ|
        जुमेरात جمعرات|जुम्मेरात جمعرات|जुमा جمعہ|जुम्मा جمعہ|इतवार اتوار|पीर پیر|तारीख़ تاریخ|तारीख تاریخ|हाल حال|हालत حالت|हालांकि حالانکہ|बिल्कुल بالکل|बिलकुल بالکل|वग़ैरह وغیرہ|वगैरह وغیرہ|मसलन مثلاً|फ़ौरन فوراً|फौरन فوراً|तक़रीबन تقریباً|तकरीबन تقریباً|यक़ीन یقین|यकीन یقین|कोशिश کوشش|इंतज़ार انتظار|इंतजार انتظار|इंतज़ाम انتظام|इंतजाम انتظام|
        अस्सलाम السلام|असलाम السلام|अलैकुम علیکم|वालैकुम وعلیکم|इंशाअल्लाह ان شاء اللہ|इंशाल्लाह ان شاء اللہ|माशाअल्लाह ماشاء اللہ|माशाल्लाह ماشاء اللہ|अल्हम्दुलिल्लाह الحمد للہ|अलहमदुलिल्लाह الحمد للہ|अलैहम्दुलिलाह الحمد للہ|इंशावलाह ان شاء اللہ|इंशाअल्ला ان شاء اللہ|इंशाल्ला ان شاء اللہ|अल्लाह اللہ|मुबारक مبارک|तबीयत طبیعت|
        ताल्लुक़ تعلق|ताल्लुक تعلق|तालीम تعلیم|इल्म علم|मालूम معلوم|मालूमात معلومات|इत्तिला اطلاع|इत्तला اطلاع|वज़ाहत وضاحت|वजाहत وضاحت|मुआहिदा معاہدہ|मुआहिदे معاہدے|तनख़्वाह تنخواہ|तनख्वाह تنخواہ|इमारत عمارت|हुकूमत حکومت|दरख़्वास्त درخواست|दरख्वास्त درخواست|जमा جمع|शिकायत شکایت|मुद्दत مدت|रक़म رقم|रकम رقم|
        पैग़ाम پیغام|पैगाम پیغام|मशवरा مشورہ|मुनासिब مناسب|दुरुस्त درست|उम्मीद امید|ख़ास خاص|खास خاص|असल اصل|असली اصلی|हिस्सा حصہ|हिस्से حصے|सूरत صورت|साफ़ صاف|साफ صاف|सब्र صبر|नुक़सान نقصان|नुकसान نقصان|फ़ायदा فائدہ|फायदा فائدہ|ग़ौर غور|गौर غور|जल्द جلد|सामान سامان|सिलसिला سلسلہ|सिलसिले سلسلے|
        अक्सर اکثر|ऐतराज़ اعتراض|ऐतराज اعتراض|एतबार اعتبار|इस्तेमाल استعمال|इस्तमाल استعمال|कमज़ोर کمزور|कमजोर کمزور|मज़बूत مضبوط|मजबूत مضبوط|मौक़ा موقع|मौका موقع|मौक़े موقعے|नज़र نظر|नजर نظر|लफ़्ज़ لفظ|लफ्ज لفظ|हज़रत حضرت|मर्ज़ी مرضی|मर्जी مرضی|राज़ी راضی|राजी راضی|अर्ज़ عرض|क़र्ज़ قرض|कर्ज قرض|वजह وجہ|जगह جگہ|
        हासिल حاصل|मेहनत محنت|मोहब्बत محبت|सेहत صحت|हिफ़ाज़त حفاظت|हिफाजत حفاظت|इत्तेफ़ाक़ اتفاق|इत्तेफाक اتفاق|अहम اہم|आम عام|अलग الگ|औरत عورت|उम्र عمر|अमल عمل|इलाक़ा علاقہ|इलाका علاقہ|इलाज علاج|अजीब عجیب|आदत عادت|सूबा صوبہ|सफ़ा صفحہ|सफा صفحہ|मेहरबानी مہربانی|ग्राहक گاہک|पांच پانچ|ज्यादातर زیادہ تر|वाला والا|मैं میں|वे وہ|ताकि تاکہ|बजाय بجائے|दोबारा دوبارہ|दुबारा دوبارہ|अदायगी ادائیگی|राब्ता رابطہ|ताख़ीर تاخیر|ताखीर تاخیر|ताखिर تاخیر|तहरीर تحریر|तहरीरी تحریری|नाराज़ ناراض|नाराज ناراض|इस्तीफ़ा استعفیٰ|इस्तीफा استعفیٰ|मुसव्विदा مسودہ|
        तफ़सील تفصیل|तफसील تفصیل|ख़ैरियत خیریت|खैरियत خیریت|बेचैनी بے چینی|ख़ुश خوش|खुश خوش|ख़ुशी خوشی|खुशी خوشی|फ़र्क़ فرق|फर्क فرق|फ़िक्र فکر|फिक्र فکر|फ़ोन فون|फोन فون|फ़ाइल فائل|फाइल فائل|सफ़र سفر|सफर سفر|माफ़ معاف|माफ معاف|माफ़ी معافی|माफी معافی|
        इजलास اجلاس|मुलाज़िम ملازم|मुलाजिम ملازم|मुलाज़िमीन ملازمین|मुलाजिमीन ملازمین|मुश्किल مشکل|आख़िर آخر|आखिर آخر|आख़िरी آخری|आखिरी آخری|दाख़िल داخل|दाखिल داخل|शख़्स شخص|शख्स شخص|ख़रीद خرید|खरीद خرید|ख़रीदना خریدنا|खरीदना خریدنا|दरख़्त درخت|मुख़्तलिफ़ مختلف|मुख्तलिफ مختلف|
        क़दम قدم|कदम قدم|क़िस्म قسم|किस्म قسم|मक़सद مقصد|मकसद مقصد|क़ानून قانون|कानून قانون|क़ाबिल قابل|काबिल قابل|मुक़र्रर مقرر|मुकर्रर مقرر|हक़ حق|हक حق|सादा سادہ|ज़्यादातर زیادہ تر|इरादा ارادہ|वादा وعدہ|वादे وعدے|इशारा اشارہ|मशहूर مشہور|मौजूद موجود|मौजूदा موجودہ|दाम دام
        """.split(whereSeparator: { $0 == "|" || $0 == "\n" }).compactMap { entry -> (String, String)? in
            guard let cut = entry.firstIndex(of: " ") else { return nil }
            return (folded(String(entry[..<cut])), entry[entry.index(after: cut)...].trimmingCharacters(in: .whitespaces))
        }, uniquingKeysWith: { a, _ in a })
}
