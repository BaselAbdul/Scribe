import AVFoundation
import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore

/// Proof that container-level segment stitching works, on whichever platform
/// the suite is run.
///
/// This is the most intricate code in the project and the least obvious. Three
/// other approaches were measured and rejected before
/// `AVMutableMovieTrack.insertTimeRange(of:at:copySampleData:)` worked --
/// passthrough export refuses the job outright, `AVAssetExportPresetAppleM4A`
/// re-encodes, and an `AVAssetReader`/`AVAssetWriter` passthrough dies at the
/// first segment boundary. The surviving approach is a macOS container-editing
/// API that happens to exist on iOS too, and "happens to exist" is not the same
/// as "behaves the same", which is what these tests are for.
///
/// The interesting assertion is not that a file comes out. It is that the
/// **compressed AAC frames in the output are byte-for-byte the ones from the
/// inputs**. Anything that re-encodes would produce different bytes, and would
/// do so while still yielding a plausible-looking file of roughly the right
/// duration -- which is exactly how a lossy fallback would go unnoticed.
@Suite("Segment stitching")
struct SegmentStitchingTests {

    // MARK: Fixtures

    /// Writes `seconds` of a tone through the real `SegmentedRecorder`, so the
    /// segments under test are produced by the same code that produces them in
    /// a meeting rather than by a simplified stand-in.
    private func recordSegments(seconds: Double,
                                segmentSeconds: Double,
                                in directory: URL) async throws -> SegmentedRecorder.Output {
        let recorder = try SegmentedRecorder(directory: directory,
                                             source: .microphone,
                                             channels: 1,
                                             segmentSeconds: segmentSeconds,
                                             bitRatePerChannel: 64_000)
        let rate = AudioFormats.sampleRate
        let blockFrames = Int(rate * 0.1)
        let blocks = Int((seconds / 0.1).rounded())
        var phase = 0.0
        let increment = 2 * Double.pi * 440 / rate
        var block = [Float](repeating: 0, count: blockFrames)
        for _ in 0..<blocks {
            for index in 0..<blockFrames {
                // A tone rather than silence or noise: silence compresses to
                // almost nothing, which would make the size comparisons
                // meaningless, and noise would make them noisy.
                block[index] = Float(sin(phase)) * 0.5
                phase += increment
                if phase > 2 * Double.pi { phase -= 2 * Double.pi }
            }
            block.withUnsafeBufferPointer { buffer in
                recorder.write(buffer.baseAddress!, frames: blockFrames, channels: 1)
            }
        }
        // `finish` is dispatched onto the recorder's own serial queue behind
        // every `write` above, so the writes are guaranteed to have landed.
        guard let output = await recorder.finish(keepSegments: true) else {
            throw StitchTestError.recorderProducedNothing
        }
        return output
    }

    private enum StitchTestError: Error { case recorderProducedNothing, noAudioTrack }

    /// The stored, still-compressed bytes of an `.m4a`'s audio track.
    ///
    /// `outputSettings: nil` is what makes this a passthrough read: the reader
    /// hands back the AAC packets exactly as they sit in the file, with no
    /// decode. Comparing these is the difference between "the audio sounds the
    /// same" and "the audio *is* the same data".
    private func compressedBytes(of url: URL) async throws -> Data {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw StitchTestError.noAudioTrack
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var data = Data()
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block,
                                              atOffset: 0,
                                              lengthAtOffsetOut: nil,
                                              totalLengthOut: &length,
                                              dataPointerOut: &pointer) == noErr,
                  let pointer else { continue }
            data.append(UnsafeRawPointer(pointer).assumingMemoryBound(to: UInt8.self),
                        count: length)
        }
        return data
    }

    private func audioFormat(of url: URL) async throws -> AudioStreamBasicDescription? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let description = try await track.load(.formatDescriptions).first else { return nil }
        return CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
    }

    // MARK: Tests

    @Test func stitchedOutputHasTheSummedDurationAndTheSourceEncoding() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-stitch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let recorded = 5.0
        let output = try await recordSegments(seconds: recorded,
                                              segmentSeconds: 1.0,
                                              in: directory)

        // More than one segment, or the join never ran and the test proves
        // nothing.
        #expect(output.segmentCount > 1)
        #expect(output.stitchError == nil)

        let asset = AVURLAsset(url: output.url)
        let duration = try await asset.load(.duration).seconds

        // Never short: audio must not go missing at a boundary.
        #expect(duration >= recorded,
                "stitched duration \(duration)s is under the \(recorded)s recorded")

        // Long by a bounded amount, and the bound is derived rather than
        // tuned until it passed. Each segment is encoded independently, so its
        // last AAC frame is padded out to the full 1024 samples and its first
        // carries encoder priming. Joining N segments therefore accumulates up
        // to about two frames of padding per boundary; at 48 kHz one frame is
        // 21.3 ms.
        //
        // Worth stating in real terms: this is ~37 ms per boundary. These
        // one-second test segments make it look large at 3.7%, but the shortest
        // segment length the app ever uses is 120 s on iOS, where the same
        // 37 ms is 0.03% -- about a second of drift across a full day of
        // recording. It is inherent to concatenating AAC without re-encoding,
        // and re-encoding to avoid it would cost far more than it saves.
        let framesPerBoundary = 2.0
        let bound = Double(output.segmentCount) * framesPerBoundary * 1024 / AudioFormats.sampleRate
        #expect(duration - recorded < bound,
                "stitched duration \(duration)s exceeds \(recorded)s by more than \(bound)s")

        // Passthrough must preserve the encoding. A re-encode would very
        // likely still be AAC at 48 kHz, so this is a necessary rather than a
        // sufficient check -- the byte comparison below is the sufficient one.
        let format = try #require(await audioFormat(of: output.url))
        #expect(format.mFormatID == kAudioFormatMPEG4AAC)
        #expect(format.mSampleRate == AudioFormats.sampleRate)
        #expect(format.mChannelsPerFrame == 1)
    }

    /// The claim that matters: the frames were copied, not re-encoded.
    @Test func stitchingCopiesCompressedFramesRatherThanReEncodingThem() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-stitch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let output = try await recordSegments(seconds: 5.0, segmentSeconds: 1.0, in: directory)
        // `usableSegments` rather than every matching name, because the last
        // roll leaves a header-only container behind and the recorder's own
        // join drops it by the same rule.
        let segments = AudioConcatenator.usableSegments(
            AudioConcatenator.segmentURLs(in: directory, source: .microphone))
        #expect(segments.count > 1)

        var sourceBytes = Data()
        for segment in segments {
            sourceBytes.append(try await compressedBytes(of: segment))
        }
        let joinedBytes = try await compressedBytes(of: output.url)

        print("stitch: \(segments.count) segments, source frames \(sourceBytes.count) B, "
              + "joined frames \(joinedBytes.count) B, "
              + "joined file \(AudioConcatenator.fileSize(output.url)) B")

        // The whole claim, in one line: the compressed payload of the stitched
        // file is byte-for-byte the concatenation of its inputs' payloads.
        //
        // Nothing that decodes and re-encodes can pass this. Apple's AAC
        // encoder is not bit-reproducible across runs, and even if it were,
        // joining at the PCM level would place frame boundaries differently
        // and change every byte after the first one.
        #expect(joinedBytes.count == sourceBytes.count,
                "stitched payload is \(joinedBytes.count) B against \(sourceBytes.count) B in")
        #expect(joinedBytes == sourceBytes,
                "the stitched file's AAC frames are not the input's frames")

        // Deliberately *not* comparing file sizes. `AVAudioFile` reserves
        // roughly 64 KB of mdat per container regardless of what is written to
        // it, so a one-second segment holding 2968 B of AAC occupies 64408 B on
        // disk. Comparing sizes would compare reservations, and would call a
        // correct stitch a 95% saving. The payload comparison above is the
        // claim; this is the number that would have misled.
        let onDisk = AudioConcatenator.fileSize(output.url)
        #expect(onDisk >= Int64(joinedBytes.count))
        // Container overhead on the joined file, as opposed to the encoder's
        // reservation on the segments. A re-encode via
        // AVAssetExportPresetAppleM4A measured 60% *larger* than its input, so
        // an output within a few KB of its own payload is the opposite
        // signature.
        #expect(onDisk - Int64(joinedBytes.count) < 32_768)
    }

    /// A segment whose container was never finalised -- the one the process
    /// died inside -- must be reported rather than silently dropped or allowed
    /// to fail the whole join.
    @Test func anUnreadableSegmentIsReportedAndTheRestAreRecovered() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-stitch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        _ = try await recordSegments(seconds: 4.0, segmentSeconds: 1.0, in: directory)
        let segments = AudioConcatenator.usableSegments(
            AudioConcatenator.segmentURLs(in: directory, source: .microphone))
        #expect(segments.count > 2)

        // Truncated, not deleted, and left well above the 1 KB "usable"
        // threshold, because that is what a kill mid-write leaves: a container
        // whose header claims a second of audio that was never flushed. A file
        // small enough to be filtered out by size would test the easy case.
        let victim = segments[1]
        let truncated = try Data(contentsOf: victim).prefix(3000)
        try truncated.write(to: victim)

        let target = directory.appendingPathComponent("recovered.m4a")
        let report = await AudioConcatenator.join(segments, into: target)

        #expect(report.unreadable.count == 1)
        #expect(report.unreadable.first?.lastPathComponent == victim.lastPathComponent)
        #expect(report.inserted == segments.count - 1)
        // The point of the test: the surviving segments are still recovered.
        #expect(report.url != nil)
        #expect(report.duration > 0)
    }

    /// A segment with no container index at all is a different failure from one
    /// whose index survived without its samples, and the two are told apart so
    /// the user can be given an accurate reason rather than "could not read".
    @Test func aSegmentWithNoContainerIndexIsDistinguishedFromATruncatedOne() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("scribe-stitch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        _ = try await recordSegments(seconds: 3.0, segmentSeconds: 1.0, in: directory)
        let segments = AudioConcatenator.usableSegments(
            AudioConcatenator.segmentURLs(in: directory, source: .microphone))
        #expect(segments.count > 1)

        // Exactly what a kill before finalisation leaves, taken from a real
        // one: a 28-byte `ftyp`, the writer's reserved header space still all
        // zeroes, and encoded audio after it with no `moov` to index it.
        try RecoveryFixtures.headerlessSegment(bytes: 200_000).write(to: segments[0])

        let target = directory.appendingPathComponent("recovered.m4a")
        let report = await AudioConcatenator.join(segments, into: target)

        #expect(report.unfinalised.count == 1)
        #expect(report.unfinalised.first?.lastPathComponent == segments[0].lastPathComponent)
        #expect(report.truncatedSampleCount == 0)
        // And still per-segment: the intact segments came back.
        #expect(report.url != nil)
        #expect(report.inserted == segments.count - 1)
    }
}
