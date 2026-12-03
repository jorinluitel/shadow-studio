import AVFoundation
import Accelerate
import Foundation

/// Stitches the selected take of every phrase into one master `.wav`.
public struct AudioExportService: Sendable {
    public enum MissingTakeBehavior: String, CaseIterable, Codable, Sendable, Identifiable {
        /// Leave the phrase out entirely.
        case skip
        /// Insert silence as long as the reference phrase, keeping the timing.
        case silence
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .skip: "Skip"
            case .silence: "Silence"
            }
        }
    }

    /// The audio file an export writes.
    public enum FileFormat: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
        case wav24, wav16, aac
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .wav24: "WAV 24-bit"
            case .wav16: "WAV 16-bit"
            case .aac: "AAC (.m4a)"
            }
        }
        public var fileExtension: String { self == .aac ? "m4a" : "wav" }
        public var bitDepth: Int { self == .wav16 ? 16 : 24 }
    }

    /// Final loudness of the whole export.
    public enum LoudnessTarget: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
        case off, lufs14, lufs16, lufs19, lufs23
        public var id: String { rawValue }
        public var lufs: Double? {
            switch self {
            case .off: nil
            case .lufs14: -14
            case .lufs16: -16
            case .lufs19: -19
            case .lufs23: -23
            }
        }
        public var label: String {
            switch self {
            case .off: "Leave as recorded"
            case .lufs14: "−14 LUFS (YouTube, Spotify)"
            case .lufs16: "−16 LUFS (online video, podcasts)"
            case .lufs19: "−19 LUFS (mono podcast)"
            case .lufs23: "−23 LUFS (broadcast, EBU R128)"
            }
        }
    }

    public struct Options: Codable, Hashable, Sendable {
        /// Silence inserted between phrases (seconds).
        public var pauseDuration: TimeInterval = 0.35
        /// Silence between the last phrase of one chapter and the first of the next.
        public var chapterPauseDuration: TimeInterval = 1.0
        /// Silence at the very start and end of the master (seconds).
        public var headTailSilence: TimeInterval = 0.5
        public var missingTakeBehavior: MissingTakeBehavior = .skip
        public var sampleRate: Double = 48_000
        public var fileFormat: FileFormat = .wav24
        /// Short fade at each take's edges to avoid clicks (seconds).
        public var edgeFade: TimeInterval = 0.005
        /// Cut the silence before and after the speech in each take, so the
        /// pause settings are the real gaps.
        public var trimSilence = false
        /// Speech kept around the trimmed edges (seconds).
        public var trimPadding: TimeInterval = 0.12
        /// Make takes of the same style equally loud. Whisper and dramatic lines
        /// are levelled among themselves, so they stay quieter / bigger.
        public var levelTakes = false
        public var loudnessTarget: LoudnessTarget = .off
        /// Peak ceiling when loudness is changed (dBFS).
        public var peakCeilingDB: Double = -1
        public var bitDepth: Int { fileFormat.bitDepth }
        public init() {}

        public init(from decoder: any Decoder) throws {
            // Lenient: options saved by older versions fill in the defaults.
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pauseDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .pauseDuration) ?? pauseDuration
            chapterPauseDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .chapterPauseDuration) ?? chapterPauseDuration
            headTailSilence = try c.decodeIfPresent(TimeInterval.self, forKey: .headTailSilence) ?? headTailSilence
            missingTakeBehavior = try c.decodeIfPresent(MissingTakeBehavior.self, forKey: .missingTakeBehavior) ?? missingTakeBehavior
            fileFormat = try c.decodeIfPresent(FileFormat.self, forKey: .fileFormat) ?? fileFormat
            trimSilence = try c.decodeIfPresent(Bool.self, forKey: .trimSilence) ?? trimSilence
            levelTakes = try c.decodeIfPresent(Bool.self, forKey: .levelTakes) ?? levelTakes
            loudnessTarget = try c.decodeIfPresent(LoudnessTarget.self, forKey: .loudnessTarget) ?? loudnessTarget
        }

        private enum CodingKeys: String, CodingKey {
            case pauseDuration, chapterPauseDuration, headTailSilence, missingTakeBehavior, sampleRate, fileFormat
            case edgeFade, trimSilence, trimPadding, levelTakes, loudnessTarget, peakCeilingDB
        }
    }

    /// Where one phrase landed in the exported file.
    public struct Marker: Hashable, Sendable {
        public var phraseIndex: Int
        public var start: TimeInterval
        public var duration: TimeInterval
        public var text: String
        public var chapterTitle: String?
        public var style: DeliveryStyle
    }

    public struct Summary: Sendable {
        public var url: URL
        public var duration: TimeInterval
        public var phrasesIncluded: Int
        public var phrasesMissing: Int
        /// One per included phrase, in order.
        public var markers: [Marker] = []
        /// Measured loudness of the finished file (LUFS), when it was changed.
        public var loudnessLUFS: Double?
    }

    public init() {}

    public func exportMaster(
        clips: [PhraseClip],
        to url: URL,
        options: Options = .init()
    ) -> ProgressJob<Summary> {
        ProgressJob.run { report in
            try Self.render(clips: clips, to: url, options: options, progress: report)
        }
    }

    static func render(
        clips: [PhraseClip],
        to requestedURL: URL,
        options: Options,
        progress: (Double) -> Void
    ) throws -> Summary {
        let ordered = clips.sorted { $0.index < $1.index }
        guard ordered.contains(where: { $0.selectedTakeURL != nil }) else {
            throw StudioAudioError.nothingToExport
        }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: options.sampleRate, channels: 1, interleaved: false
        ) else { throw StudioAudioError.formatConversionFailed("output format") }
        let url = requestedURL.deletingPathExtension().appendingPathExtension(options.fileFormat.fileExtension)

        // Pass 1 (only when loudness changes): measure every take, choose gains.
        let changesLoudness = options.levelTakes || options.loudnessTarget != .off
        var gains: [Int: Float] = [:]
        var finalLoudness: Double?
        if changesLoudness {
            var measured: [(index: Int, style: DeliveryStyle, energies: [Double], lufs: Double)] = []
            for (i, clip) in ordered.enumerated() {
                try Task.checkCancellation()
                guard let takeURL = clip.selectedTakeURL, let take = try? loadTake(takeURL, as: format, options: options) else { continue }
                let energies = LoudnessMeter.blockEnergies(UnsafeBufferPointer(start: take.floatChannelData![0], count: Int(take.frameLength)))
                if let lufs = LoudnessMeter.integratedLoudness(energies) {
                    measured.append((clip.index, clip.deliveryStyle, energies, lufs))
                }
                progress(0.4 * Double(i + 1) / Double(ordered.count))
            }
            var takeGainDB: [Int: Double] = [:]
            if options.levelTakes {
                let groups = Dictionary(grouping: measured) { m -> Int in
                    switch m.style { case .whisper: 1; case .dramatic: 2; default: 0 }
                }
                for (_, group) in groups {
                    let target = median(group.map(\.lufs))
                    for m in group { takeGainDB[m.index] = min(12, max(-12, target - m.lufs)) }
                }
            }
            var masterGainDB = 0.0
            if let target = options.loudnessTarget.lufs {
                let scaled = measured.flatMap { m -> [Double] in
                    let g = pow(10, (takeGainDB[m.index] ?? 0) / 10)
                    return m.energies.map { $0 * g }
                }
                if let current = LoudnessMeter.integratedLoudness(scaled) {
                    masterGainDB = target - current
                    finalLoudness = target
                }
            }
            for m in measured {
                gains[m.index] = Float(pow(10, ((takeGainDB[m.index] ?? 0) + masterGainDB) / 20))
            }
        }
        let progressBase = changesLoudness ? 0.4 : 0
        let progressSpan = (options.fileFormat == .aac ? 0.8 : 1) - progressBase

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = url.deletingPathExtension().appendingPathExtension("partial.wav")
        var out: AVAudioFile? = try StudioAudioFormat.createWAV(
            at: partial, sampleRate: options.sampleRate, channels: 1, bitDepth: options.bitDepth
        )
        // Stopped or failed: don't leave a half-written file behind.
        var finished = false
        defer { if !finished { out = nil; try? FileManager.default.removeItem(at: partial) } }
        var limiter = PeakLimiter(ceilingDB: options.peakCeilingDB, sampleRate: options.sampleRate)
        var included = 0, missing = 0, wroteAny = false
        var frames: AVAudioFramePosition = 0
        var markers: [Marker] = []
        var lastChapter: Int?

        func writeSilence(_ seconds: TimeInterval) throws {
            var remaining = AVAudioFrameCount((seconds * options.sampleRate).rounded())
            let block: AVAudioFrameCount = 48_000
            while remaining > 0 {
                let n = min(block, remaining)
                guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { return }
                buf.frameLength = n
                vDSP_vclr(buf.floatChannelData![0], 1, vDSP_Length(n))  // explicit zeroes
                try out?.write(from: buf)
                frames += AVAudioFramePosition(n)
                remaining -= n
            }
        }
        /// The gap before a phrase: longer when a new chapter starts.
        func gap(before clip: PhraseClip) -> TimeInterval {
            guard wroteAny else { return 0 }
            let newChapter = clip.chapterTitle != nil && lastChapter != nil && lastChapter != clip.chapterIndex
            return newChapter ? options.chapterPauseDuration : options.pauseDuration
        }

        try writeSilence(options.headTailSilence)
        for (i, clip) in ordered.enumerated() {
            try Task.checkCancellation()
            if let takeURL = clip.selectedTakeURL, let take = try? loadTake(takeURL, as: format, options: options) {
                try writeSilence(gap(before: clip))
                if changesLoudness {
                    limiter.process(take.floatChannelData![0], count: Int(take.frameLength), gain: gains[clip.index] ?? 1)
                }
                applyEdgeFades(take, seconds: options.edgeFade)
                markers.append(Marker(
                    phraseIndex: clip.index,
                    start: Double(frames) / options.sampleRate,
                    duration: Double(take.frameLength) / options.sampleRate,
                    text: clip.transcriptText,
                    chapterTitle: clip.chapterTitle,
                    style: clip.deliveryStyle
                ))
                try out?.write(from: take)
                frames += AVAudioFramePosition(take.frameLength)
                included += 1
                wroteAny = true
                lastChapter = clip.chapterIndex
            } else {
                missing += 1
                if options.missingTakeBehavior == .silence {
                    try writeSilence(gap(before: clip))
                    try writeSilence(clip.duration)
                    wroteAny = true
                    lastChapter = clip.chapterIndex
                }
            }
            progress(progressBase + progressSpan * Double(i + 1) / Double(ordered.count))
        }
        try writeSilence(options.headTailSilence)
        out = nil  // close & finalise header

        try? FileManager.default.removeItem(at: url)
        if options.fileFormat == .aac {
            defer { try? FileManager.default.removeItem(at: partial) }
            try encodeAAC(from: partial, to: url) { progress(0.8 + 0.2 * $0) }
        } else {
            try FileManager.default.moveItem(at: partial, to: url)
        }
        finished = true
        return Summary(
            url: url,
            duration: Double(frames) / options.sampleRate,
            phrasesIncluded: included,
            phrasesMissing: missing,
            markers: markers,
            loudnessLUFS: finalLoudness
        )
    }

    private static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Re-encodes a finished WAV as AAC (.m4a, 192 kbps).
    private static func encodeAAC(from wav: URL, to url: URL, progress: (Double) -> Void) throws {
        let input = try AVAudioFile(forReading: wav)
        let format = input.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderBitRateKey: 192_000,
        ]
        let partialM4A = url.deletingPathExtension().appendingPathExtension("partial.m4a")
        try? FileManager.default.removeItem(at: partialM4A)
        do {
            var output: AVAudioFile? = try AVAudioFile(forWriting: partialM4A, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let chunk: AVAudioFrameCount = 48_000
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return }
            while input.framePosition < input.length {
                try Task.checkCancellation()
                try input.read(into: buffer, frameCount: chunk)
                if buffer.frameLength == 0 { break }
                try output?.write(from: buffer)
                progress(Double(input.framePosition) / Double(max(input.length, 1)))
            }
            output = nil
            try FileManager.default.moveItem(at: partialM4A, to: url)
        } catch {
            try? FileManager.default.removeItem(at: partialM4A)
            throw error
        }
    }

    /// Reads a take, converts it to the master format and (if asked) trims
    /// the silence before and after the speech.
    private static func loadTake(_ url: URL, as format: AVAudioFormat, options: Options) throws -> AVAudioPCMBuffer {
        let take = try loadTake(url, as: format)
        guard options.trimSilence, let range = speechRange(take, padding: options.trimPadding),
              range.count < Int(take.frameLength),
              let trimmed = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(range.count)) else { return take }
        trimmed.frameLength = AVAudioFrameCount(range.count)
        memcpy(trimmed.floatChannelData![0], take.floatChannelData![0] + range.lowerBound, range.count * MemoryLayout<Float>.size)
        return trimmed
    }

    /// Frames from just before the first sound to just after the last, or nil
    /// when the take is all silence (then it's left as it is).
    static func speechRange(_ buffer: AVAudioPCMBuffer, padding: TimeInterval) -> Range<Int>? {
        let n = Int(buffer.frameLength)
        let rate = buffer.format.sampleRate
        let window = max(1, Int(rate * 0.01))
        guard n >= window, let p = buffer.floatChannelData?[0] else { return nil }
        var levels: [Float] = []
        levels.reserveCapacity(n / window)
        var i = 0
        while i + window <= n {
            var ms: Float = 0
            vDSP_measqv(p + i, 1, &ms, vDSP_Length(window))
            levels.append(ms)
            i += window
        }
        let peakDB = 10 * log10(max(levels.max() ?? 0, 1e-12))
        guard peakDB > -55 else { return nil }
        // Sound = within 40 dB of the loudest moment (and above −60 dBFS).
        let gate = powf(10, max(-60, peakDB - 40) / 10)
        guard let first = levels.firstIndex(where: { $0 > gate }), let last = levels.lastIndex(where: { $0 > gate }) else { return nil }
        let pad = Int(padding * rate)
        return max(0, first * window - pad)..<min(n, (last + 1) * window + pad)
    }

    /// Reads a take (short — a few seconds) and converts it to the master format.
    private static func loadTake(_ url: URL, as format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let capacity = AVAudioFrameCount(file.length)
        guard capacity > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else {
            throw StudioAudioError.emptyAudio(url)
        }
        try file.read(into: buffer)
        return try StudioAudioFormat.convert(buffer, to: format)
    }

    private static func applyEdgeFades(_ buffer: AVAudioPCMBuffer, seconds: TimeInterval) {
        let n = Int(buffer.frameLength)
        let fade = min(Int(seconds * buffer.format.sampleRate), n / 2)
        guard fade > 1, let data = buffer.floatChannelData else { return }
        for c in 0..<Int(buffer.format.channelCount) {
            let p = data[c]
            for k in 0..<fade {
                let g = Float(k) / Float(fade)
                p[k] *= g
                p[n - 1 - k] *= g
            }
        }
    }
}
