import Foundation
import Testing
@testable import ScribeCore

/// Searching 48 transcripts without touching a single audio file.
@Suite("TranscriptIndex")
struct TranscriptIndexTests {

    func session(_ title: String,
                 _ texts: [String],
                 id: UUID = UUID(),
                 daysAgo: Double = 0,
                 source: AudioSource = .mixed) -> Session {
        Session(id: id,
                title: title,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000 - daysAgo * 86_400),
                duration: Double(texts.count) * 3,
                tracks: [Session.Track(source: source, fileName: "a.m4a", duration: 30,
                                       sampleRate: 48_000, channelCount: 1,
                                       byteCount: 1, segmentCount: 1)],
                transcript: texts.enumerated().map { offset, text in
                    TranscriptSegment(text: text,
                                      startMediaTime: Double(offset) * 3,
                                      endMediaTime: Double(offset) * 3 + 2.5,
                                      localeIdentifier: "en_US",
                                      source: source)
                })
    }

    // MARK: Staying valid between launches

    /// A literal rather than two calls compared with each other. `Hasher` is
    /// seeded once per process, so two calls in one test run always agreed while
    /// every launch of the app disagreed with the last and rebuilt the index.
    @Test("The fingerprint is the same in every launch")
    func fingerprintIsStable() {
        let segment = TranscriptSegment(text: "ship it", startMediaTime: 1.5, endMediaTime: 2)
        #expect(TranscriptIndex.fingerprint(of: [segment]) == "1-0-4ebc70dd81c6436a")
    }

    @Test("Different words or a different number of lines change the fingerprint")
    func fingerprintNoticesChanges() {
        let one = TranscriptSegment(text: "a", startMediaTime: 1, endMediaTime: 2)
        let two = TranscriptSegment(text: "ab", startMediaTime: 1, endMediaTime: 2)
        #expect(TranscriptIndex.fingerprint(of: [one]) != TranscriptIndex.fingerprint(of: [two]))
        #expect(TranscriptIndex.fingerprint(of: [one, one]) != TranscriptIndex.fingerprint(of: [one]))
    }

    // MARK: Finding things

    @Test("A word said in a meeting is findable")
    func findsAWord() {
        var index = TranscriptIndex()
        index.update(session("Stand-Up", ["we agreed the deadline is Friday"]))
        #expect(index.search("deadline").count == 1)
    }

    @Test("A result carries where and when it was said")
    func resultsCarryLocation() throws {
        let id = UUID()
        var index = TranscriptIndex()
        index.update(session("Stand-Up", ["nothing", "the deadline slipped"], id: id))
        let hit = try #require(index.search("deadline").first)
        #expect(hit.sessionID == id)
        #expect(hit.sessionTitle == "Stand-Up")
        #expect(hit.mediaTime == 3)
    }

    /// Segments are often three or four words. A hit shown on its own is
    /// unreadable, so the neighbours come with it.
    @Test("A result shows the words either side of the match")
    func resultsCarryContext() throws {
        var index = TranscriptIndex()
        index.update(session("Sync", ["before the match", "the deadline", "after the match"]))
        let hit = try #require(index.search("deadline").first)
        #expect(hit.context.contains("before the match"))
        #expect(hit.context.contains("after the match"))
    }

    @Test("Every term has to appear, so extra words narrow the search")
    func termsAreAnded() {
        var index = TranscriptIndex()
        index.update(session("A", ["the deadline is Friday"]))
        index.update(session("B", ["the deadline is unclear"]))
        #expect(index.search("deadline").count == 2)
        #expect(index.search("deadline friday").count == 1)
    }

    @Test("Case and accents do not have to be typed exactly")
    func searchIsForgiving() {
        var index = TranscriptIndex()
        index.update(session("A", ["we discussed the Café résumé"]))
        #expect(index.search("cafe resume").count == 1)
        #expect(index.search("CAFÉ").count == 1)
    }

    /// This corpus is bilingual and a good deal of it is Nastaliq. Folding must
    /// not mangle a script it does not understand.
    @Test("Urdu text is searchable in its own script")
    func urduIsSearchable() {
        var index = TranscriptIndex()
        index.update(session("Stand-Up", ["یہ رپورٹ کل تک تیار ہو جائے گی"]))
        #expect(index.search("رپورٹ").count == 1)
    }

    @Test("An empty or whitespace query matches nothing rather than everything")
    func emptyQueryMatchesNothing() {
        var index = TranscriptIndex()
        index.update(session("A", ["anything at all"]))
        #expect(index.search("").isEmpty)
        #expect(index.search("   ").isEmpty)
    }

    /// "When did we discuss the deadline?" is nearly always about the last time.
    @Test("The most recent mention comes first")
    func newestFirst() throws {
        var index = TranscriptIndex()
        index.update(session("Old", ["the deadline"], daysAgo: 30))
        index.update(session("Recent", ["the deadline"], daysAgo: 1))
        #expect(index.search("deadline").first?.sessionTitle == "Recent")
    }

    @Test("Speaker attribution survives into the results")
    func hitsCarrySpeaker() throws {
        var mixed = session("Call", ["I will send it"], source: .microphone)
        mixed.tracks.append(Session.Track(source: .systemAudio, fileName: "s.m4a", duration: 30,
                                          sampleRate: 48_000, channelCount: 1,
                                          byteCount: 1, segmentCount: 1))
        mixed.transcript.append(TranscriptSegment(text: "please do",
                                                  startMediaTime: 5, endMediaTime: 6,
                                                  localeIdentifier: "en_US",
                                                  source: .systemAudio))
        var index = TranscriptIndex()
        index.update(mixed)
        #expect(index.search("send").first?.speaker == .you)
        #expect(index.search("please").first?.speaker == .others)
    }

    // MARK: Staying incremental

    @Test("An unchanged session is not re-indexed")
    func unchangedIsSkipped() {
        let one = session("A", ["hello"])
        var index = TranscriptIndex()
        #expect(index.rebuild(from: [one]) == 1)
        #expect(index.rebuild(from: [one]) == 0)
    }

    /// Measured on the real library: 23 of 47 recordings have no transcript,
    /// and treating those as always-stale reported 23 changes on every pass.
    /// Correct output, but a rescan calling itself incremental — and it would
    /// have rewritten the index on every keystroke in the search field.
    @Test("Recordings with no transcript do not make every pass look dirty")
    func untranscribedSessionsAreNotPerpetuallyStale() {
        let transcribed = session("A", ["hello"])
        let untranscribed = session("B", [])
        var index = TranscriptIndex()
        #expect(index.rebuild(from: [transcribed, untranscribed]) == 1)
        #expect(index.rebuild(from: [transcribed, untranscribed]) == 0)
        #expect(index.rebuild(from: [transcribed, untranscribed]) == 0)
    }

    /// The other half: once that recording is transcribed it must be picked up.
    @Test("A recording that gains a transcript is indexed")
    func newlyTranscribedIsPickedUp() {
        let id = UUID()
        var index = TranscriptIndex()
        _ = index.rebuild(from: [session("A", [], id: id)])
        #expect(index.rebuild(from: [session("A", ["now transcribed"], id: id)]) == 1)
        #expect(index.search("transcribed").count == 1)
    }

    @Test("An edited title re-indexes, so results are not stale")
    func renameIsPickedUp() {
        var one = session("A", ["hello"])
        var index = TranscriptIndex()
        _ = index.rebuild(from: [one])
        one.title = "Renamed"
        #expect(index.rebuild(from: [one]) == 1)
        #expect(index.search("hello").first?.sessionTitle == "Renamed")
    }

    /// The bulk repair replaces a transcript with a different one of a similar
    /// size. A fingerprint based on the segment count alone would miss it, and
    /// search would keep answering from the transcript that was missing the
    /// user's own voice.
    @Test("A replaced transcript of the same length is re-indexed")
    func retranscriptionIsPickedUp() {
        let id = UUID()
        var index = TranscriptIndex()
        _ = index.rebuild(from: [session("A", ["they spoke"], id: id)])
        #expect(index.search("they").count == 1)
        _ = index.rebuild(from: [session("A", ["I spoke too"], id: id)])
        #expect(index.search("they").isEmpty)
        #expect(index.search("spoke").count == 1)
    }

    @Test("A deleted recording stops being findable")
    func deletionIsPickedUp() {
        let keep = session("Keep", ["kept text"])
        let drop = session("Drop", ["dropped text"])
        var index = TranscriptIndex()
        _ = index.rebuild(from: [keep, drop])
        _ = index.rebuild(from: [keep])
        #expect(index.search("dropped").isEmpty)
        #expect(index.search("kept").count == 1)
    }

    /// A transcript that is cleared must clear the index too, or search keeps
    /// answering from text the user believes they removed.
    @Test("A cleared transcript is removed rather than kept empty")
    func clearedTranscriptIsRemoved() {
        let id = UUID()
        var index = TranscriptIndex()
        index.update(session("A", ["something"], id: id))
        index.update(session("A", [], id: id))
        #expect(index.sessionCount == 0)
        #expect(index.search("something").isEmpty)
    }

    @Test("Reading around a hit comes from the index, not the recording")
    func passageComesFromTheIndex() {
        let id = UUID()
        var index = TranscriptIndex()
        index.update(session("A", (0..<12).map { "line \($0)" }, id: id))
        let passage = index.passage(in: id, around: 15, radius: 2)
        #expect(passage.map(\.text) == ["line 3", "line 4", "line 5", "line 6", "line 7"])
    }

    // MARK: Persistence

    @Test("The index round-trips through disk")
    func roundTrips() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scribe.index.\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = TranscriptIndexStore(url: url)
        var index = TranscriptIndex()
        index.update(session("A", ["the deadline is Friday"]))
        store.save(index)
        #expect(store.load().search("deadline").count == 1)
    }

    /// The index is a cache of something already on disk, so anything wrong
    /// with it is answered by starting again — never by an error the user can
    /// do nothing about.
    @Test("A corrupt index rebuilds instead of failing")
    func corruptIndexIsDiscarded() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scribe.index.\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("this is not json".utf8).write(to: url)
        #expect(TranscriptIndexStore(url: url).load().sessionCount == 0)
    }

    @Test("A missing index is simply an empty one")
    func missingIndexIsEmpty() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scribe.index.\(UUID().uuidString).json")
        #expect(TranscriptIndexStore(url: url).load().sessionCount == 0)
    }

    /// Not a detail: the recordings folder is synced to iCloud, and an index
    /// rewritten on every pass does not belong in it.
    @Test("The index lives outside the synced recordings folder")
    func indexIsNotInTheLibrary() {
        let path = TranscriptIndexStore().url.path
        #expect(path.contains("Application Support"))
        #expect(!path.contains("Documents/Scribe"))
    }

    // MARK: One word, three alphabets

    /// The same recogniser writes "zaroori" in Roman, Urdu or Hindi letters
    /// depending on the sentence, and nobody searching knows which it chose.
    @Test("Searching in one script finds the word in the others, after exact matches")
    func soundSearch() {
        func session(_ text: String, day: Double) -> Session {
            Session(createdAt: Date(timeIntervalSince1970: day * 86_400), duration: 10, tracks: [],
                    transcript: [TranscriptSegment(text: text, startMediaTime: 1, endMediaTime: 2, source: .mixed)])
        }
        let roman = session("ye zaroori hai", day: 1), urdu = session("یہ ضروری ہے", day: 2), hindi = session("यह ज़रूरी है", day: 3)
        var index = TranscriptIndex()
        index.rebuild(from: [roman, urdu, hindi])
        let hits = index.search("zaroori")
        #expect(hits.map(\.sessionID) == [roman.id, hindi.id, urdu.id])
        #expect(hits.map(\.isBySound) == [false, true, true])
        #expect(hits[2].matchRange.map { String(hits[2].context[$0]) } == "ضروری")
    }

    @Test("Short words are never matched by sound, or everything would match")
    func shortWords() {
        var index = TranscriptIndex()
        index.rebuild(from: [Session(duration: 10, tracks: [], transcript: [
            TranscriptSegment(text: "کیا بات ہے", startMediaTime: 1, endMediaTime: 2, source: .mixed)])])
        #expect(index.search("kab").isEmpty)
    }
}
