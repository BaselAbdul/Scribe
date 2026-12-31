import Testing
@testable import ScribeCore

/// Recognisers sometimes get stuck and say the same thing until time runs out.
@Suite("SpeechLoop")
struct SpeechLoopTests {

    @Test("Text that goes round and round is a fault, not speech", arguments: [
        "we will do it we will do it we will do it we will do it",
        "اور جلد فیصلہ کرنا چاہیے اور جلد فیصلہ کرنا چاہیے اور جلد فیصلہ کرنا چاہیے",
        "so the plan, so the plan, so the plan, so the plan, so the plan is",
        "no no no no no no no no no no no no",
        // Three and two thirds times round.
        "تو پھر رپورٹ بھیج دی کہ رپورٹ بھیج دی کہ رپورٹ بھیج دی کہ رپورٹ بھیج دی۔ ٹھیک ہے",
    ])
    func loops(text: String) { #expect(SpeechLoop.isStuck(text)) }

    @Test("People repeat themselves too", arguments: [
        "", "yes yes yes", "no no no no", "haan haan theek hai haan",
        "we will do it, I said we will do it",
        "theek hai theek hai theek hai, kar lenge",
        "we need to check the build and we need to check the logs and then ship it",
    ])
    func speech(text: String) { #expect(!SpeechLoop.isStuck(text)) }
}
