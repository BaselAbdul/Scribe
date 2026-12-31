import AVFoundation
import Foundation
import os
import ScribeCore

/// Joins AAC `.m4a` segments into one file at the container level, copying
/// compressed frames without ever decoding them.
///
/// Extracted from `SegmentedRecorder` so that crash recovery can reuse the
/// exact same code path as a normal stop. A second implementation would be a
/// second thing to get wrong, and this one took four attempts to get right —
/// see the note on `join` for the three approaches that do not work.
public struct AudioConcatenator: Sendable {

    public enum Result: Sendable {
        case success(URL)
        case failure(String)

        public var url: URL? {
            if case .success(let url) = self { return url }
            return nil
        }

        public var errorMessage: String? {
            if case .failure(let message) = self { return message }
            return nil
        }
    }

    /// What a join actually managed to include.
    public struct Report: Sendable {
        public var result: Result
        /// Segments that were handed in.
        public var offered: Int
        /// Segments that had a readable audio track and were inserted.
        public var inserted: Int
        /// Segments that could not be read at all. After a crash this is
        /// normally exactly one — the segment that was still being written,
        /// whose container was never finalised.
        public var unreadable: [URL]
        /// The subset of `unreadable` that presented no audio track at all,
        /// because the writer was killed before it wrote the container's
        /// index. Kept apart from the truncated-sample case so a failure can
        /// be explained to the user in terms of what actually happened
        /// instead of a single undifferentiated "could not read".
        public var unfinalised: [URL] = []
        public var duration: TimeInterval

        public var url: URL? { result.url }

        /// Segments that indexed their audio but could not hand over the
        /// samples behind it.
        public var truncatedSampleCount: Int { unreadable.count - unfinalised.count }
    }

    private static let log = Logger(subsystem: "com.scribe.app", category: "AudioConcatenator")

    /// Failure message for "every segment was unreadable".
    ///
    /// Named so callers can recognise it and say something better. It is a
    /// restatement of the per-segment failures they already know about, and
    /// repeating it once per source under an explanation the user can actually
    /// read only makes that explanation look like an error dump.
    public static let nothingInsertedMessage = "no audio track was inserted"

    /// Segment files for one capture source in `directory`, in index order.
    ///
    /// Matches the `<source>-NNNN.m4a` names `SegmentedRecorder` writes and
    /// nothing else, so a stray file in the folder cannot end up spliced into
    /// the middle of a recording.
    public static func segmentURLs(in directory: URL, source: AudioSource) -> [URL] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        let prefix = "\(source.rawValue)-"
        return names
            .compactMap { name -> (Int, URL)? in
                guard name.hasPrefix(prefix), name.hasSuffix(".m4a") else { return nil }
                let middle = name.dropFirst(prefix.count).dropLast(".m4a".count)
                guard middle.count == 4, let index = Int(middle) else { return nil }
                return (index, directory.appendingPathComponent(name))
            }
            // Sorted numerically rather than lexically. Both agree at four
            // digits, but relying on that would make a five-digit segment —
            // which a long enough meeting produces — silently reorder.
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    /// Drops files too small to hold audio. A segment under ~1 KB is container
    /// headers and nothing else.
    public static func usableSegments(_ urls: [URL], minimumBytes: Int64 = 1024) -> [URL] {
        urls.filter { fileSize($0) > minimumBytes }
    }

    public static func fileSize(_ url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap(Int64.init) ?? 0
    }

    /// Stitches `segments` into `output`.
    ///
    /// Three other approaches were tried and measured first:
    ///
    ///   * `AVAssetExportSession` + `AVAssetExportPresetPassthrough` on an
    ///     `AVMutableComposition` refuses the job outright: -11838 "Operation
    ///     Stopped", underlying -16976 "not supported for this media".
    ///   * `AVAssetExportPresetAppleM4A` succeeds but re-encodes. Measured
    ///     1 148 752 bytes out for 715 956 bytes in — lossy *and* 60% larger.
    ///   * `AVAssetReader` → `AVAssetWriterInput(outputSettings: nil)`
    ///     passthrough dies with -11800 / -17545 at the first segment boundary,
    ///     with or without a `sourceFormatHint`, and refuses to be added at all
    ///     for m4a without one.
    ///
    /// `AVMutableMovieTrack.insertTimeRange(of:at:copySampleData:)` is the
    /// macOS container-editing API and does exactly what is needed. Verified
    /// lossless: the stitched file's peak amplitude matches the source segment
    /// bit-for-bit (-16.1 dBFS) and it is the sum of the segments' audio
    /// payloads minus their redundant container headers.
    ///
    /// Note the movie-level `insertTimeRange` variant is NOT equivalent — it
    /// copies the media correctly but writes a header describing only the first
    /// segment, yielding a 10 s file from 37 s of audio. The track-level call
    /// is required.
    public static func join(_ segments: [URL], into output: URL) async -> Report {
        var report = Report(result: .failure("no segments"),
                            offered: segments.count,
                            inserted: 0,
                            unreadable: [],
                            duration: 0)
        guard !segments.isEmpty else { return report }

        try? FileManager.default.removeItem(at: output)
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
            report.result = .failure("could not create \(output.lastPathComponent)")
            return report
        }

        do {
            let movie = try AVMutableMovie(settingsFrom: nil, options: nil)
            movie.defaultMediaDataStorage = AVMediaDataStorage(url: output, options: nil)

            var destination: AVMutableMovieTrack?
            // Insert at the running sum of source durations rather than at the
            // destination track's end. Each AAC segment carries ~2112 frames of
            // encoder priming, so trusting the destination end accumulates
            // ~44 ms of drift per boundary.
            var cursor = CMTime.zero

            for url in segments {
                let asset = AVURLAsset(url: url)
                // A segment whose container was never finalised — the one the
                // process died inside — has no moov atom and no loadable
                // track. Recording that fact is the difference between "we
                // recovered everything" and "we recovered everything we could".
                guard let sourceTrack = try? await asset.loadTracks(withMediaType: .audio).first,
                      let duration = try? await asset.load(.duration),
                      duration.isValid, duration.seconds > 0
                else {
                    log.error("""
                        segment \(url.lastPathComponent) has no readable audio track; its \
                        container was never finalised, so the index describing its samples \
                        was never written
                        """)
                    report.unreadable.append(url)
                    report.unfinalised.append(url)
                    continue
                }

                if destination == nil {
                    destination = movie.addMutableTrack(withMediaType: .audio,
                                                        copySettingsFrom: sourceTrack,
                                                        options: nil)
                    destination?.mediaDataStorage = AVMediaDataStorage(url: output, options: nil)
                }
                guard let destination else { continue }

                do {
                    try destination.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                                    of: sourceTrack,
                                                    at: cursor,
                                                    copySampleData: true)
                } catch {
                    // Loading the track is not enough to know a segment is
                    // whole. A container truncated by a kill can still present
                    // a valid moov describing audio whose sample data is
                    // missing, because the header is written before the mdat is
                    // complete; the failure then surfaces here, at the copy.
                    //
                    // This has to be per-segment. Letting it reach the outer
                    // catch aborted the entire join and deleted the output, so
                    // one damaged segment lost every intact segment with it —
                    // the exact opposite of what crash recovery is for, and the
                    // likeliest way to lose a recording on iOS, where jetsam
                    // kills without warning mid-write.
                    log.error("""
                        segment \(url.lastPathComponent) has a readable track but unreadable \
                        samples, skipping: \(error.localizedDescription)
                        """)
                    report.unreadable.append(url)
                    continue
                }
                cursor = CMTimeAdd(cursor, duration)
                report.inserted += 1
            }

            guard destination != nil, cursor.seconds > 0 else {
                try? FileManager.default.removeItem(at: output)
                report.result = .failure(Self.nothingInsertedMessage)
                return report
            }

            try movie.writeHeader(to: output, fileType: .m4a,
                                  options: .addMovieHeaderToDestination)
            report.duration = cursor.seconds
            report.result = .success(output)
            log.info("joined \(report.inserted)/\(report.offered) segments into \(cursor.seconds)s")
            return report
        } catch {
            try? FileManager.default.removeItem(at: output)
            report.result = .failure("\(type(of: error)): \(error.localizedDescription) [\(error)]")
            return report
        }
    }
}
