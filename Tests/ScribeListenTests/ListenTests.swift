import AVFoundation
import Foundation
import Testing
@testable import ScribeListen

/// How long to listen for.
@Suite("ListenClock")
struct ListenClockTests {
    static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    static func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    @Test("With no limit it is never over")
    func untilStopped() {
        let clock = ListenClock(startedAt: Self.start, limit: nil)
        #expect(clock.elapsed(at: Self.at(9_000)) == 9_000 && clock.remaining(at: Self.at(9_000)) == nil && !clock.isOver(at: Self.at(9_000)))
    }

    @Test("A timer counts what was recorded and not the pauses")
    func pauses() {
        var clock = ListenClock(startedAt: Self.start, limit: 600)
        clock.pause(at: Self.at(100))
        #expect(clock.elapsed(at: Self.at(400)) == 100 && clock.isPaused)
        clock.pause(at: Self.at(300))
        clock.resume(at: Self.at(400))
        clock.resume(at: Self.at(450))
        #expect(clock.elapsed(at: Self.at(500)) == 200)
        #expect(clock.remaining(at: Self.at(500)) == 400 && !clock.isOver(at: Self.at(899)) && clock.isOver(at: Self.at(900)))
    }

    @Test("More time can be given while it runs, and a limit can be taken away")
    func extending() {
        var clock = ListenClock(startedAt: Self.start, limit: 600)
        clock.extend(by: 900)
        #expect(clock.remaining(at: Self.at(500)) == 1_000)
        clock.limit = nil
        #expect(clock.remaining(at: Self.at(500)) == nil)
    }

    @Test("Setting the watch's clock back does not count backwards")
    func clockChange() {
        #expect(ListenClock(startedAt: Self.start, limit: nil).elapsed(at: Self.at(-50)) == 0)
    }

    @Test("Choices read the way somebody would say them")
    func words() {
        #expect(ListenLimit.allCases.map(\.title) == ["Until I stop", "15 minutes", "30 minutes", "1 hour", "1½ hours", "2 hours"])
        #expect(ListenLimit(rawValue: 3_600) == .hour && ListenLimit.untilStopped.seconds == nil)
    }
}

/// Parts on the watch, until the phone has them.
@Suite("Outbox")
struct OutboxTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)")
    let id = UUID()

    func part(_ index: Int, _ box: Outbox, _ text: String = "sound") throws -> ListenPart {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("\(text) \(index)".utf8).write(to: file)
        return try box.add(file, recording: id, startedAt: Date(timeIntervalSince1970: 1_798_700_000), index: index, start: Double(index) * 120, duration: 120)
    }

    @Test("A part is kept until the phone answers with the same checksum")
    func confirmation() throws {
        let box = Outbox(folder: folder), part = try part(0, box)
        #expect(box.waiting(excluding: []) == [part] && FileManager.default.fileExists(atPath: box.file(of: part).path))
        #expect(!box.confirm(id, 0, checksum: "wrong") && box.waiting(excluding: []).count == 1)
        #expect(box.confirm(id, 0, checksum: part.checksum) && box.waiting(excluding: []).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.file(of: part).path))
    }

    @Test("What is already on its way is not sent twice, and everything survives a restart")
    func resending() throws {
        let box = Outbox(folder: folder), first = try part(0, box), second = try part(1, box)
        #expect(box.waiting(excluding: [first.key]) == [second])
        #expect(Outbox(folder: folder).waiting(excluding: []) == [first, second])
    }

    @Test("A recording is finished with when its note and every part have arrived")
    func finishing() throws {
        let box = Outbox(folder: folder), part = try part(0, box)
        let note = ListenNote(id: id, startedAt: Date(timeIntervalSince1970: 1_798_700_000), parts: 1, duration: 100, marks: [4], gaps: [], ending: .stopped)
        try box.finish(note)
        #expect(box.unsentNotes == [note])
        _ = box.confirm(id, 0, checksum: part.checksum)
        #expect(box.recordings.map(\.id) == [id])
        box.confirmNote(id)
        #expect(box.recordings.isEmpty && box.unsentNotes.isEmpty)
    }

    @Test("Progress is what has arrived, of what there is")
    func progress() throws {
        let box = Outbox(folder: folder), first = try part(0, box)
        _ = try part(1, box); _ = try part(2, box)
        _ = box.confirm(id, 0, checksum: first.checksum)
        #expect(box.recordings.first?.sent == 1 && box.recordings.first?.made == 3)
    }

    /// The battery died, or the system ended the app. The sound was written as it was
    /// heard, so it is sent like any other.
    @Test("A part left open by a crash is rescued, and the recording gets an ending")
    func rescue() throws {
        let box = Outbox(folder: folder)
        _ = try part(0, box)
        let open = box.openFile(recording: id, index: 1)
        try FileManager.default.createDirectory(at: open.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("half a part".utf8).write(to: open)
        let again = Outbox(folder: folder)
        again.rescue(active: nil) { _ in 41 }
        #expect(again.waiting(excluding: []).map(\.index) == [0, 1] && again.waiting(excluding: []).last?.duration == 41)
        #expect(again.unsentNotes.first?.parts == 2 && again.unsentNotes.first?.ending == .cutOff && again.unsentNotes.first?.duration == 161)
        #expect(!FileManager.default.fileExists(atPath: open.path))
    }

    @Test("What is being recorded now is left alone by a rescue")
    func active() throws {
        let box = Outbox(folder: folder)
        _ = try part(0, box)
        box.rescue(active: id) { _ in 1 }
        #expect(box.unsentNotes.isEmpty)
    }
}

/// What the watch may never do is delete sound that is nowhere else.
@Suite("Outbox keeps everything")
struct OutboxSafetyTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)")
    let id = UUID()
    var home: URL { folder.appendingPathComponent(id.uuidString) }

    func part(_ index: Int, _ box: Outbox) throws -> ListenPart {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("sound \(index)".utf8).write(to: file)
        return try box.add(file, recording: id, startedAt: Date(timeIntervalSince1970: 1_798_700_000), index: index, start: Double(index) * 120, duration: 120)
    }
    func note(_ parts: Int) -> ListenNote { ListenNote(id: id, startedAt: Date(timeIntervalSince1970: 1_798_700_000), parts: parts, duration: Double(parts) * 120, marks: [], gaps: [], ending: .stopped) }

    @Test("Sound without a card keeps the recording on the watch, whatever the phone has said")
    func uncarded() throws {
        let box = Outbox(folder: folder), first = try part(0, box), second = try part(1, box)
        // The app was ended between the sound and its card.
        try FileManager.default.removeItem(at: home.appendingPathComponent("0001.json"))
        try box.finish(note(2))
        _ = box.confirm(id, 0, checksum: first.checksum)
        box.confirmNote(id)
        #expect(FileManager.default.fileExists(atPath: box.file(of: second).path))
        box.rescue(active: nil) { _ in 120 }
        let found = try #require(box.waiting(excluding: []).first)
        #expect(found.index == 1 && found.start == 120 && found.checksum == second.checksum)
        _ = box.confirm(id, 1, checksum: found.checksum)
        box.confirmNote(id)
        #expect(!FileManager.default.fileExists(atPath: home.path))
    }

    @Test("A part that stayed open in the middle is given its own number and place")
    func middle() throws {
        let box = Outbox(folder: folder)
        _ = try part(0, box); _ = try part(2, box)
        try Data("sound one".utf8).write(to: box.openFile(recording: id, index: 1))
        box.rescue(active: nil) { _ in 118 }
        let all = box.waiting(excluding: [])
        #expect(all.map(\.index) == [0, 1, 2] && all[1].start == 120)
        #expect(box.unsentNotes.first?.parts == 3 && box.unsentNotes.first?.duration == 360)
    }

    /// Before the first unlock after a restart, no file can be read.
    @Test("What cannot be read now is left for later, and never deleted")
    func locked() throws {
        let box = Outbox(folder: folder), sound = try part(0, box), open = box.openFile(recording: id, index: 1)
        try Data(repeating: 1, count: 9_000).write(to: open)
        for file in [home.appendingPathComponent("0000.json"), open, box.file(of: sound)] { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path) }
        box.rescue(active: nil) { _ in 0 }
        #expect(FileManager.default.fileExists(atPath: open.path) && FileManager.default.fileExists(atPath: box.file(of: sound).path))
        for file in [home.appendingPathComponent("0000.json"), open, box.file(of: sound)] { try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        box.rescue(active: nil) { _ in 90 }
        #expect(box.waiting(excluding: []).map(\.index) == [0, 1])
    }

    @Test("Sound that will not open is sent as it is, and a few empty bytes are not")
    func unreadable() throws {
        let box = Outbox(folder: folder)
        _ = try part(0, box)
        try Data(repeating: 1, count: 60_000).write(to: box.openFile(recording: id, index: 1))
        try Data(repeating: 1, count: 40).write(to: box.openFile(recording: id, index: 2))
        box.rescue(active: nil) { _ in 0 }
        let all = box.waiting(excluding: [])
        #expect(all.map(\.index) == [0, 1] && abs(all[1].duration - 10) < 0.01)
        #expect(!FileManager.default.fileExists(atPath: box.openFile(recording: id, index: 2).path))
    }

    @Test("Stopping before there was any sound leaves nothing behind, and never takes sound with it")
    func nothing() throws {
        let box = Outbox(folder: folder)
        try box.prepare(id)
        box.discardIfEmpty(id)
        #expect(!FileManager.default.fileExists(atPath: home.path))
        _ = try part(0, box)
        box.discardIfEmpty(id)
        #expect(FileManager.default.fileExists(atPath: home.path))
    }
}

/// The microphone stops for many reasons, and not all of them are announced.
@Suite("SoundWatch")
struct SoundWatchTests {
    static func at(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: 800_000_000 + seconds) }

    /// What it says at each look: seconds gone by, and seconds written.
    func looks(_ looks: [(Double, Double)], _ watch: inout SoundWatch) -> [Bool] {
        var said: [Bool] = []
        for (now, written) in looks { said.append(watch.hasStopped(written: written, at: Self.at(now))) }
        return said
    }

    @Test("Three seconds without anything new is a microphone that has stopped")
    func stops() {
        var watch = SoundWatch()
        #expect(looks([(0, 1), (0.2, 1.2), (3, 1.2), (3.3, 1.2)], &watch) == [false, false, false, true])
        watch.reset()
        #expect(looks([(9, 1.2), (11.9, 1.4), (14, 1.4)], &watch) == [false, false, false])
    }

    /// The watch slept between two looks. The first look after that proves nothing.
    @Test("A long time between two looks is not a silence")
    func sleep() {
        var watch = SoundWatch()
        #expect(looks([(0, 1), (400, 400), (600, 400), (603.5, 400)], &watch) == [false, false, false, true])
    }
}

/// Parts on the phone, in whatever order they come.
@Suite("Inbox")
struct InboxTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)")
    let id = UUID()
    var inbox: Inbox { Inbox(folder: root.appendingPathComponent("in")) }

    func send(_ index: Int, text: String? = nil) throws -> (URL, ListenPart) {
        let box = Outbox(folder: root.appendingPathComponent("out")), file = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data((text ?? "sound \(index)").utf8).write(to: file)
        let part = try box.add(file, recording: id, startedAt: Date(timeIntervalSince1970: 1_798_700_000), index: index, start: Double(index) * 120, duration: 120)
        return (box.file(of: part), part)
    }

    func note(_ parts: Int) -> ListenNote { ListenNote(id: id, startedAt: Date(timeIntervalSince1970: 1_798_700_000), parts: parts, duration: Double(parts) * 120, marks: [], gaps: [], ending: .stopped) }

    @Test("Any order, and only complete when everything is there")
    func order() throws {
        let second = try send(1), first = try send(0)
        #expect(inbox.accept(second.0, second.1) == .stored)
        inbox.accept(note(2))
        #expect(inbox.complete.isEmpty)
        #expect(inbox.accept(first.0, first.1) == .stored)
        let done = try #require(inbox.complete.first)
        #expect(try done.files.map { try String(contentsOf: $0, encoding: .utf8) } == ["sound 0", "sound 1"] && done.missing.isEmpty)
    }

    @Test("The same part twice is one part, and is answered both times")
    func twice() throws {
        let part = try send(0)
        #expect(inbox.accept(part.0, part.1) == .stored && inbox.accept(part.0, part.1) == .alreadyHere)
    }

    @Test("A damaged part is refused, so the watch keeps its copy")
    func damaged() throws {
        var part = try send(0)
        part.1.checksum = "0000"
        #expect(inbox.accept(part.0, part.1) == .damaged)
        inbox.accept(note(1))
        #expect(inbox.complete.isEmpty)
    }

    @Test("A recording that has been made is not made again when a late copy arrives")
    func late() throws {
        let part = try send(0)
        _ = inbox.accept(part.0, part.1); inbox.accept(note(1))
        inbox.close(id)
        #expect(inbox.complete.isEmpty && inbox.accept(part.0, part.1) == .alreadyHere && inbox.arriving.isEmpty)
        inbox.accept(note(1))
        #expect(inbox.complete.isEmpty)
    }

    @Test("When the rest will never come, what is there can still be used, with the hole marked")
    func incomplete() throws {
        let first = try send(0), third = try send(2)
        _ = inbox.accept(first.0, first.1); _ = inbox.accept(third.0, third.1); inbox.accept(note(3))
        #expect(inbox.complete.isEmpty && inbox.arriving.first?.have == 2 && inbox.arriving.first?.of == 3)
        let partial = try #require(inbox.whatThereIs(id))
        #expect(partial.missing == [1] && partial.files.count == 2)
        #expect(partial.gaps == [ListenNote.Gap(at: 120, seconds: 120, reason: "This part never arrived from the watch")])
    }

    /// The watch deletes a part the moment the phone says that it has it.
    @Test("A part that comes after the rest was used is still taken in, and completes the recording")
    func lateButWanted() throws {
        let first = try send(0), second = try send(1)
        _ = inbox.accept(first.0, first.1); inbox.accept(note(2))
        inbox.use(id)
        #expect(inbox.arriving.isEmpty && inbox.complete.isEmpty && inbox.isUsed(id))
        #expect(inbox.accept(second.0, second.1) == .stored)
        #expect(inbox.complete.first?.files.count == 2 && inbox.isUsed(id))
        inbox.close(id)
        #expect(inbox.complete.isEmpty && inbox.accept(second.0, second.1) == .alreadyHere)
    }

    @Test("Going on without the rest is only offered when nothing has come for half an hour")
    func stuck() throws {
        let first = try send(0)
        _ = inbox.accept(first.0, first.1)
        #expect(inbox.arriving.first?.isStuck(at: Date().addingTimeInterval(9_000)) == false, "the watch is still listening")
        inbox.accept(note(3))
        let one = try #require(inbox.arriving.first)
        #expect(!one.isStuck(at: Date()) && one.isStuck(at: Date().addingTimeInterval(1_900)))
    }

    @Test("A note about nothing is not something to wait for")
    func empty() throws {
        inbox.accept(note(0))
        #expect(inbox.arriving.isEmpty)
    }
}

/// The container the watch writes, and why it is that one.
@Suite("ListenSound")
struct ListenSoundTests {

    static func write(_ url: URL, seconds: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: ListenSound.settings(sampleRate: 48_000))
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_800)!
        _ = format
        for block in 0..<Int(seconds * 10) {
            buffer.frameLength = 4_800
            for i in 0..<4_800 { buffer.floatChannelData![0][i] = 0.3 * sinf(Float(block * 4_800 + i) * 0.05) }
            try file.write(from: buffer)
        }
    }

    /// Not exactly half the time, because quiet and loud take different room.
    @Test("Half a file, as a dead battery leaves it, still plays up to where it stopped")
    func survivesBeingCutOff() throws {
        let whole = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ListenSound.fileExtension)")
        try Self.write(whole, seconds: 20)
        let bytes = try Data(contentsOf: whole), half = whole.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).\(ListenSound.fileExtension)")
        try bytes.prefix(bytes.count / 2).write(to: half)
        #expect(abs(ListenSound.duration(of: whole) - 20) < 0.2)
        #expect(abs(ListenSound.duration(of: half) - 10) < 1.5, "\(ListenSound.duration(of: half)) of \(bytes.count) bytes")
    }

    @Test("An hour takes about as much room as a few photographs")
    func size() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ListenSound.fileExtension)")
        try Self.write(url, seconds: 20)
        let perHour = Double(try Data(contentsOf: url).count) / 20 * 3_600 / 1_000_000
        #expect(perHour < 30, "\(perHour) MB an hour")
    }
}

/// Parts, put back together.
@Suite("ListenJoin")
struct ListenJoinTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("join-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    /// Writes a recording with a click at each of these times, in parts of six seconds.
    func record(_ seconds: Double, clicks: [Double]) -> [ListenPart: URL] {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        nonisolated(unsafe) var parts: [ListenPart: URL] = [:]
        let writer = PartWriter(format: format, partLength: 6, place: { folder.appendingPathComponent("\($0).aac") }) { url, index, start, duration in
            parts[ListenPart(recording: UUID(), startedAt: .now, index: index, start: start, duration: duration, bytes: 0, checksum: "")] = url
        }
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096)!
        var frame = 0
        while frame < Int(seconds * 48_000) {
            buffer.frameLength = 4_096
            for i in 0..<4_096 {
                let t = Double(frame + i) / 48_000
                let click = clicks.contains { t >= $0 && t < $0 + 0.01 }
                buffer.floatChannelData![0][i] = click ? Float(0.8 * sin(t * 6_283 * 2)) : 0
            }
            writer.write(buffer)
            frame += 4_096
        }
        _ = writer.close()
        return parts
    }

    func clicks(in url: URL) throws -> (times: [Double], duration: Double) {
        let file = try AVAudioFile(forReading: url), buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)), rate = file.processingFormat.sampleRate
        var times: [Double] = []
        for (i, sample) in samples.enumerated() where abs(sample) > 0.35 {
            let t = Double(i) / rate
            if t - (times.last ?? -1) > 0.05 { times.append(t) }
        }
        return (times, Double(buffer.frameLength) / rate)
    }

    /// Each part carries a little silence of the encoder's own at its start. Left in,
    /// an hour ends more than a second late and every line plays the wrong moment.
    @Test("Every moment is where it was, on both sides of every join")
    func exact() async throws {
        let wanted = [1.0, 5.9, 6.2, 11.9, 12.1, 19.0], parts = record(20, clicks: wanted), out = folder.appendingPathComponent("whole.m4a")
        #expect(parts.count == 4)
        let duration = try ListenJoin.join(parts.map { (part: $0, url: $1) }, duration: 20, into: out)
        let heard = try clicks(in: out)
        #expect(abs(duration.duration - 20) < 0.1 && abs(heard.duration - 20) < 0.15 && duration.unread.isEmpty)
        #expect(heard.times.count == wanted.count, "\(heard.times)")
        for (a, b) in zip(heard.times, wanted) { #expect(abs(a - b) < 0.02, "\(a) should be \(b)") }
    }

    @Test("A missing part is a silence of the same length, so what follows is still in its place")
    func missing() throws {
        let parts = record(20, clicks: [1, 14]).filter { $0.key.index != 1 }, out = folder.appendingPathComponent("holed.m4a")
        _ = try ListenJoin.join(parts.map { (part: $0, url: $1) }, duration: 20, into: out)
        let heard = try clicks(in: out)
        #expect(heard.times.count == 2 && abs((heard.times.last ?? 0) - 14) < 0.02)
    }

    @Test("A part that cannot be read is treated as missing and not as the end of everything")
    func damaged() throws {
        var parts = record(14, clicks: [1, 13]).map { (part: $0, url: $1) }.sorted { $0.part.index < $1.part.index }
        let broken = folder.appendingPathComponent("broken.aac")
        try Data("not sound".utf8).write(to: broken)
        parts[1].url = broken
        let out = folder.appendingPathComponent("mended.m4a")
        let made = try ListenJoin.join(parts, duration: 14, into: out)
        #expect(try clicks(in: out).times.count == 2)
        // Whoever puts the parts away has to know that this one is not in the recording.
        #expect(made.unread.map(\.index) == [1])
    }

    /// Headphones or a call give the microphone another rate in the middle.
    @Test("Parts at another rate are heard, and in their place", arguments: [24_000.0, 16_000])
    func rates(_ other: Double) throws {
        let folder = folder
        nonisolated(unsafe) var parts: [(part: ListenPart, url: URL)] = []
        func writer(_ rate: Double, after old: PartWriter?) -> PartWriter {
            PartWriter(format: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!, partLength: 6, after: old, place: { folder.appendingPathComponent("r\($0).aac") }) { url, index, start, duration in
                parts.append((ListenPart(recording: UUID(), startedAt: .now, index: index, start: start, duration: duration, bytes: 0, checksum: ""), url))
            }
        }
        func speak(_ writer: PartWriter, _ rate: Double, seconds: Double, click: Double) {
            let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!, frameCapacity: 1_000)!
            for block in 0..<Int(seconds * rate / 1_000) {
                buffer.frameLength = 1_000
                for i in 0..<1_000 {
                    let t = Double(block * 1_000 + i) / rate
                    buffer.floatChannelData![0][i] = t >= click && t < click + 0.02 ? Float(0.8 * sin(t * 6_283 * 2)) : 0
                }
                writer.write(buffer)
            }
        }
        let first = writer(48_000, after: nil)
        speak(first, 48_000, seconds: 4, click: 1)
        _ = first.close()
        let second = writer(other, after: first)
        speak(second, other, seconds: 4, click: 2)
        #expect(second.close() == 2)
        for flipped in [false, true] {
            // Whichever comes first, nothing is made worse than it was.
            var order = parts
            if flipped { order[0].part.start = 4; order[1].part.start = 0; order[0].part.index = 1; order[1].part.index = 0 }
            let out = folder.appendingPathComponent("rates-\(flipped).m4a"), made = try ListenJoin.join(order, duration: 8, into: out), heard = try clicks(in: out)
            #expect(made.unread.isEmpty && made.sampleRate == 48_000 && abs(made.duration - 8) < 0.1)
            let wanted = flipped ? [2.0, 5] : [1.0, 6]
            #expect(heard.times.count == 2, "\(heard.times)")
            for (a, b) in zip(heard.times, wanted) { #expect(abs(a - b) < 0.03, "\(a) should be \(b)") }
        }
    }
}
