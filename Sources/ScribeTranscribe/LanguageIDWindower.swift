import Foundation
import ScribeCore

/// Decides *when* to ask the language-ID model a question, and over which
/// audio.
///
/// Three jobs, none of which belongs in the model wrapper:
///
/// **Don't ask about silence.** The language posterior over a window with no
/// speech in it is meaningless but still looks confident. Calibration showed
/// exactly this: the windows the model got wrong were disproportionately ones
/// where most of the audio was an inter-sentence gap.
///
/// **Clip the window to the current utterance.** A fixed rolling window that
/// straddles a language change is part old language and part new, and the vote
/// is diluted in proportion. Starting each window no earlier than the speech
/// onset means the first window after someone starts talking contains only
/// what they just said. This is the utterance-boundary behaviour
/// `SpeechDetector` provides, derived from the audio envelope instead, because
/// the detector's results arrive through the same analyzer whose latency this
/// whole change exists to escape.
///
/// **Don't ask before there is enough audio to answer.** Measured on the
/// code-switched clip, `tiny` gets 82.3% of Hindustani windows right at 0.75 s
/// and 94.9% at 1.0 s, against 100% of English windows at every length. Worse
/// than the rate, at 0.75 s two of the wrong windows were *adjacent*, which is
/// exactly what the two-agreeing-windows rule cannot catch. 1.0 s is the floor
/// that measurement supports, not a round number.
public final class LanguageIDWindower {

    public struct Configuration: Sendable {
        /// Longest window handed to the model. Accuracy is still climbing at
        /// 2 s, but every extra 0.25 s of window is 0.25 s of the old language
        /// diluting the first window after a mid-utterance switch, so this is a
        /// latency/accuracy trade rather than a free parameter.
        public var windowSeconds: TimeInterval = 1.5
        /// Shortest window worth asking about.
        public var minimumWindowSeconds: TimeInterval = 1.0
        /// How often a window is emitted.
        ///
        /// Two agreeing windows are needed to commit, so this is added directly
        /// to switch latency. Measured on the code-switched clip: 0.25 s gives a
        /// worst-case switch of 1.99 s, 0.15 s gives 1.44 s, and 0.10 s gives
        /// 1.29 s. 0.15 s is where the curve flattens: going to 0.10 s buys
        /// 0.15 s for 50% more inference, which at 33 ms a window is the
        /// difference between holding roughly 22% and 33% of one GPU's time for
        /// as long as the recording lasts.
        public var hopSeconds: TimeInterval = 0.15
        /// Granularity of the voiced/unvoiced envelope.
        public var frameSeconds: TimeInterval = 0.05
        /// Silence needed to end an utterance.
        ///
        /// Shorter than the 0.35 s gaps between sentences in the test material,
        /// on purpose: a gap that long should genuinely start a new window
        /// rather than be bridged. Longer than the pauses *inside* a spoken
        /// sentence, so ordinary speech is not chopped up.
        public var silenceHangoverSeconds: TimeInterval = 0.20
        public var silenceEnergyThreshold: Double = AcousticLanguageIdentifier.silenceEnergyThreshold

        public init() {}
    }

    /// A window of audio ready to be identified, with the bookkeeping the
    /// hysteresis needs alongside it.
    public struct Window: Sendable {
        public let samples: [Float]
        public let startMediaTime: TimeInterval
        public let endMediaTime: TimeInterval
        /// Voiced seconds inside this window. Less than its duration whenever
        /// the window spans a pause.
        public let voicedSeconds: TimeInterval
        /// Voiced seconds in the whole recording up to `endMediaTime`.
        ///
        /// Monotonic, so the difference between two of these is the voiced
        /// audio between them however much the windows overlap. That is what
        /// lets the hysteresis ask "how much of the new language have I
        /// actually heard" without double-counting.
        public let cumulativeVoicedSeconds: TimeInterval
        /// Where the utterance this window sits in began.
        public let speechOnsetMediaTime: TimeInterval

        public var duration: TimeInterval { max(0, endMediaTime - startMediaTime) }
    }

    private let configuration: Configuration
    private var buffer: [Float] = []
    /// Media time of `buffer[0]`.
    private var bufferStartMediaTime: TimeInterval = 0
    /// Media time up to which frames have been classified.
    private var analysedUpTo: TimeInterval = 0
    private var cumulativeVoiced: TimeInterval = 0
    private var currentOnset: TimeInterval?
    private var silenceRun: TimeInterval = 0
    private var lastEmittedEnd: TimeInterval = -.greatestFiniteMagnitude
    /// Samples not yet forming a whole analysis frame.
    private var framePending: [Float] = []
    private var framePendingStart: TimeInterval = 0

    public private(set) var windowsEmitted = 0
    public private(set) var framesAnalysed = 0

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public func reset() {
        buffer.removeAll(keepingCapacity: true)
        bufferStartMediaTime = 0
        analysedUpTo = 0
        cumulativeVoiced = 0
        currentOnset = nil
        silenceRun = 0
        lastEmittedEnd = -.greatestFiniteMagnitude
        framePending.removeAll(keepingCapacity: true)
        framePendingStart = 0
        windowsEmitted = 0
        framesAnalysed = 0
    }

    /// Feeds 16 kHz mono audio and returns whichever windows are now due.
    ///
    /// Returns an array rather than one window because a caller that hands over
    /// a backlog — the ring holds up to thirty seconds while the engines start
    /// up — should get every window that backlog contains, not just the last.
    public func append(_ samples: [Float], startMediaTime: TimeInterval) -> [Window] {
        let rate = TranscriptionAudioFormat.sampleRate
        if buffer.isEmpty {
            resync(to: startMediaTime)
        } else {
            // The feed's language-ID carry is bounded and drops its oldest audio
            // if nothing drains it, so a chunk can legitimately begin later than
            // where the last one ended. Everything below tracks media time by
            // counting frames, which would then be silently wrong for the rest of
            // the recording — every window mislabelled by the size of the gap.
            // Half a frame of tolerance covers ordinary rounding.
            let expected = framePendingStart + Double(framePending.count) / rate
            if abs(startMediaTime - expected) > configuration.frameSeconds / 2 {
                resync(to: startMediaTime)
            }
        }
        buffer.append(contentsOf: samples)

        // Only ever keep as much as the longest window can ask for, plus a hop
        // of slack. The full recording is retained by `AudioHistory` for
        // whisper; this is a working set, and bounding it keeps the cost flat
        // over a long meeting.
        let keep = Int((configuration.windowSeconds + configuration.hopSeconds * 2) * rate)
        if buffer.count > keep {
            let excess = buffer.count - keep
            buffer.removeFirst(excess)
            bufferStartMediaTime += Double(excess) / rate
        }

        var due: [Window] = []
        let frameSamples = Int(configuration.frameSeconds * rate)
        framePending.append(contentsOf: samples)
        while framePending.count >= frameSamples {
            let frame = Array(framePending[0..<frameSamples])
            framePending.removeFirst(frameSamples)
            let frameStart = framePendingStart
            let frameEnd = frameStart + configuration.frameSeconds
            framePendingStart = frameEnd
            framesAnalysed += 1
            analysedUpTo = frameEnd

            let energy = AcousticLanguageIdentifier.speechEnergy(frame)
            if energy >= configuration.silenceEnergyThreshold {
                if currentOnset == nil { currentOnset = frameStart }
                silenceRun = 0
                cumulativeVoiced += configuration.frameSeconds
            } else {
                silenceRun += configuration.frameSeconds
                if silenceRun >= configuration.silenceHangoverSeconds { currentOnset = nil }
            }

            if let window = windowIfDue(at: frameEnd) {
                due.append(window)
                lastEmittedEnd = frameEnd
                windowsEmitted += 1
            }
        }
        return due
    }

    private func windowIfDue(at end: TimeInterval) -> Window? {
        guard let onset = currentOnset else { return nil }
        guard end - lastEmittedEnd >= configuration.hopSeconds - 1e-9 else { return nil }
        let start = max(onset, end - configuration.windowSeconds, bufferStartMediaTime)
        guard end - start >= configuration.minimumWindowSeconds - 1e-9 else { return nil }

        let rate = TranscriptionAudioFormat.sampleRate
        let startIndex = Int(((start - bufferStartMediaTime) * rate).rounded())
        let endIndex = Int(((end - bufferStartMediaTime) * rate).rounded())
        guard startIndex >= 0, endIndex <= buffer.count, endIndex > startIndex else { return nil }
        let samples = Array(buffer[startIndex..<endIndex])

        return Window(samples: samples,
                      startMediaTime: start,
                      endMediaTime: end,
                      voicedSeconds: voicedSeconds(in: samples),
                      cumulativeVoicedSeconds: cumulativeVoiced,
                      speechOnsetMediaTime: onset)
    }

    /// Restarts the media-time bookkeeping at `time`, discarding audio that can
    /// no longer be placed on the timeline.
    ///
    /// The onset is cleared as well as the buffers: audio is missing, so whatever
    /// utterance was in progress cannot be treated as continuing across the hole.
    /// `cumulativeVoiced` is deliberately *not* reset — it is a monotonic counter
    /// that the hysteresis only ever reads differences of, and restarting it would
    /// make the challenger's voiced total negative.
    private func resync(to time: TimeInterval) {
        buffer.removeAll(keepingCapacity: true)
        framePending.removeAll(keepingCapacity: true)
        bufferStartMediaTime = time
        analysedUpTo = time
        framePendingStart = time
        currentOnset = nil
        silenceRun = configuration.silenceHangoverSeconds
        lastEmittedEnd = time - configuration.hopSeconds
    }

    /// Voiced seconds inside an already-extracted window.
    ///
    /// Recomputed over the window rather than accumulated from the running
    /// envelope because the window's edges do not line up with frame edges,
    /// and the hysteresis compares this against a threshold near one second
    /// where a frame's worth of slop would matter.
    private func voicedSeconds(in samples: [Float]) -> TimeInterval {
        let rate = TranscriptionAudioFormat.sampleRate
        let frameSamples = max(1, Int(configuration.frameSeconds * rate))
        var voiced = 0
        var offset = 0
        while offset + frameSamples <= samples.count {
            let energy = AcousticLanguageIdentifier
                .speechEnergy(Array(samples[offset..<(offset + frameSamples)]))
            if energy >= configuration.silenceEnergyThreshold { voiced += 1 }
            offset += frameSamples
        }
        return Double(voiced) * configuration.frameSeconds
    }
}
