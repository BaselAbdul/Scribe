import Testing
@testable import ScribeCore

/// Hindi letters to Urdu ones, spelled as a dictionary does.
@Suite("UrduLetters")
struct UrduLettersTests {

    static let common = """
        मैं میں|है ہے|हैं ہیں|नहीं نہیں|यह یہ|वह وہ|और اور|का کا|की کی|के کے|को کو|से سے|में میں|ने نے|पर پر|भी بھی|तो تو|ही ہی|हो ہو|था تھا|थी تھی|थे تھے|कर کر|करना کرنا|किया کیا|क्या کیا|क्यों کیوں|कैसे کیسے|कब کب|कहाँ کہاں|कौन کون|
        अब اب|आज آج|कल کل|परसों پرسوں|सुबह صبح|शाम شام|रात رات|दिन دن|महीना مہینہ|साल سال|वक़्त وقت|घंटा گھنٹہ|बात بات|काम کام|नाम نام|घर گھر|लोग لوگ|आदमी آدمی|औरत عورت|बच्चा بچہ|पैसा پیسہ|पानी پانی|खाना کھانا|रास्ता راستہ|शहर شہر|
        मुझे مجھے|हमें ہمیں|आपको آپ کو|उनको ان کو|उसने اس نے|किसी کسی|कुछ کچھ|सब سب|सबसे سب سے|बहुत بہت|थोड़ा تھوڑا|ज़्यादा زیادہ|कम کم|अच्छा اچھا|बड़ा بڑا|छोटा چھوٹا|नया نیا|पुराना پرانا|पहले پہلے|बाद بعد|अभी ابھی|फिर پھر|जल्दी جلدی|
        ठीक ٹھیک|ज़रूरी ضروری|मसला مسئلہ|मामला معاملہ|फ़ैसला فیصلہ|इजाज़त اجازت|मदद مدد|ख़बर خبر|सवाल سوال|जवाब جواب|मतलब مطلب|तरीक़ा طریقہ|तरफ़ طرف|साथ ساتھ|सामने سامنے|अंदर اندر|बाहर باہر|ऊपर اوپر|नीचे نیچے|आगे آگے|पीछे پیچھے|
        दो دو|तीन تین|चार چار|पाँच پانچ|छह چھ|सात سات|आठ آٹھ|नौ نو|दस دس|बीस بیس|सौ سو|हज़ार ہزار|लाख لاکھ|करोड़ کروڑ|आधा آدھا|एक ایک|पहला پہلا|दूसरा دوسرا|
        देखना دیکھنا|देखो دیکھو|सुनो سنو|बोलना بولنا|कहा کہا|कहना کہنا|आना آنا|आए آئے|आई آئی|जाना جانا|जाए جائے|जाओ جاؤ|गया گیا|गई گئی|गए گئے|हुआ ہوا|हुई ہوئی|लेना لینا|देना دینا|दिया دیا|लिया لیا|भेजना بھیجنا|भेज بھیج|रखना رکھنا|मिलना ملنا|
        चाहिए چاہیے|चाहते چاہتے|सकता سکتا|सकते سکتے|रहा رہا|रही رہی|रहे رہے|होगा ہوگا|करेंगे کریں گے|दूँगा دوں گا|करूँगी کروں گی|लूँगा لوں گا|जाएगा جائے گا|हूँ ہوں|
        भाई بھائی|कोई کوئی|शायद شاید|लेकिन لیکن|अगर اگر|मगर مگر|क्योंकि کیونکہ|इसलिए اس لیے|जैसे جیسے|वैसे ویسے|सिर्फ़ صرف|बिल्कुल بالکل|शुरू شروع|ख़त्म ختم|पूरा پورا|बाक़ी باقی|तैयार تیار|ग़लत غلط|सही صحیح|ग़लती غلطی|वजह وجہ|
        सोमवार سوموار|मंगल منگل|बुध بدھ|जुमेरात جمعرات|जुमा جمعہ|हफ़्ता ہفتہ|इतवार اتوار|तारीख़ تاریخ|मुलाक़ात ملاقات|दफ़्तर دفتر|कमरा کمرہ|किताब کتاب|दोस्त دوست|ज़िम्मेदारी ذمہ داری|मुश्किल مشکل|आसान آسان|हिसाब حساب|ख़र्चा خرچہ|क़ीमत قیمت|शुक्रिया شکریہ|इमारत عمارت|उम्मीद امید|ख़ुद خود|सोचना سوچنا|लिखना لکھنا|पूछना پوچھنا|समझना سمجھنا|बताना بتانا
        """.split(whereSeparator: { $0 == "|" || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        .map { entry -> (hindi: String, urdu: String) in let cut = entry.firstIndex(of: " ")!; return (String(entry[..<cut]), String(entry[entry.index(after: cut)...])) }

    @Test("Two hundred common words, at least 95 in a hundred as a dictionary has them")
    func commonWords() {
        #expect(Self.common.count >= 200)
        let wrong = Self.common.filter { UrduLetters.write($0.hindi).text != $0.urdu }
        #expect(Double(wrong.count) <= 0.05 * Double(Self.common.count), "\(wrong.count) of \(Self.common.count): \(wrong.map { "\($0.hindi) \(UrduLetters.write($0.hindi).text) not \($0.urdu)" }.joined(separator: ", "))")
    }

    @Test("English words stay as they are, and doing it twice changes nothing")
    func english() {
        let once = UrduLetters.write("मुझे client को email भेजना है, budget 40% है।").text
        #expect(once == "مجھے client کو email بھیجنا ہے، budget 40% ہے۔")
        #expect(UrduLetters.write(once).text == once)
        #expect(UrduLetters.write("we ship on Monday.").text == "we ship on Monday.")
    }

    @Test("Another listener's spelling of the same word comes first")
    func known() {
        #expect(UrduLetters.write("उनको मुआहिदा की इत्तिला दूँगा", like: ["ان کو معاہدہ کی اطلاع دوں گا"]).text == "ان کو معاہدہ کی اطلاع دوں گا")
        // Nor is a slip of the other listener, when the word is in the list.
        #expect(UrduLetters.write("गलतियाँ हैं क्योंकि", like: ["خلطیاں ہیں کیوںک"]).text == "غلطیاں ہیں کیونکہ")
        // A different word is not a spelling.
        #expect(UrduLetters.write("कल सुबह", like: ["آج شام"]).text == "کل صبح")
    }

    @Test("It says which words it only guessed")
    func unsure() {
        #expect(UrduLetters.write("करना है").unsure.isEmpty)
        #expect(UrduLetters.write("फुस्फुसाहट है").unsure == ["फुस्फुसाहट"])
    }
}
