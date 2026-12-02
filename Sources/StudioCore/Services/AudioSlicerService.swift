import AVFoundation
import Accelerate
import Foundation
import UniformTypeIdentifiers

/// A phrase's time range in the source file.
public struct PhraseRange: Hashable, Sendable, CustomStringConvertible {
    public var start: TimeInterval
    public var end: TimeInterval
    public var duration: TimeInterval { end - start }
    public init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }
    public var description: String { String(format: "%.2f–%.2f (%.2fs)", start, end, duration) }
}

/// The RMS level of the source in fixed windows.
public struct LevelProfile: Sendable {
    /// dBFS per window.
    public var levelsDB: [Float]
    public var windowDuration: TimeInterval
    public var totalDuration: TimeInterval
    public var sampleRate: Double
    public var channelCount: AVAudioChannelCount
}

/// Cuts a long reference recording into short phrase clips at natural pauses.
///
/// Memory use is flat regardless of file length: the source is streamed from
/// disk in ~10 s chunks for analysis and again for writing.
public struct AudioSlicerService: Sendable {
    public static let supportedTypes: [UTType] = {
        var types: [UTType] = [.wav, .mp3, .mpeg4Audio]
        if let aac = UTType(filenameExtension: "aac") { types.append(aac) }
        if let m4a = UTType(filenameExtension: "m4a"), !types.contains(m4a) { types.append(m4a) }
        return types
    }()

    public init() {}

    public struct SliceResult: Sendable {
        public var clips: [PhraseClip]
        /// The settings actually used (with the chosen threshold when automatic).
        public var settings: SlicerSettings
    }

    /// Scans `sourceURL`, writes one `.wav` per phrase into `outputDirectory`,
    /// and returns the clips. Progress: 0–0.4 analysis, 0.4–1 writing.
    public func slice(
        sourceURL: URL,
        outputDirectory: URL,
        settings: SlicerSettings = .init()
    ) -> ProgressJob<SliceResult> {
        ProgressJob.run { report in
            let profile = try Self.analyzeLevels(of: sourceURL, windowDuration: settings.windowDuration) { p in
                report(p * 0.4)
            }
            var used = settings
            if settings.automaticThreshold {
                used.silenceThresholdDB = Self.automaticThreshold(for: profile, settings: settings)
            }
            let ranges = Self.detectPhrases(in: profile, settings: used)
            guard !ranges.isEmpty else { throw StudioAudioError.noSpeechFound }
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            let urls = try Self.writeClips(from: sourceURL, ranges: ranges, to: outputDirectory) { p in
                report(0.4 + p * 0.6)
            }
            let clips = zip(ranges.indices, ranges).map { i, r in
                PhraseClip(index: i, startTime: r.start, endTime: r.end, referenceClipURL: urls[i])
            }
            return SliceResult(clips: clips, settings: used)
        }
    }

    // MARK: - Automatic threshold

    /// Share of phrase boundaries that had to be forced (no real pause).
    public static func forcedCutRatio(_ ranges: [PhraseRange]) -> Double {
        guard ranges.count > 1 else { return 0 }
        let touching = zip(ranges, ranges.dropFirst()).filter { abs($0.end - $1.start) < 1e-6 }.count
        return Double(touching) / Double(ranges.count - 1)
    }

    /// Picks a silence threshold that suits this recording's background level.
    ///
    /// A fixed threshold fails on recordings with a music bed or room noise:
    /// the "silences" never get quiet enough, so phrases are cut at forced
    /// points, often mid-word. This tries thresholds from −55 dB upwards (but
    /// never above the loud end of the speech) and takes the most cautious one
    /// — the one that treats the least audio as silence — whose share of
    /// forced cuts is within 5 points of the best achievable.
    public static func automaticThreshold(for profile: LevelProfile, settings: SlicerSettings) -> Float {
        let sorted = profile.levelsDB.sorted()
        guard sorted.count > 20 else { return settings.silenceThresholdDB }
        let p90 = sorted[Int(Double(sorted.count - 1) * 0.9)]
        // Stay at least 4 dB under typical loud speech so words aren't eaten.
        let ceiling = min(-12, p90 - 4)
        var candidates: [(threshold: Float, forced: Double)] = []
        var t: Float = -55
        while t <= ceiling {
            var s = settings
            s.silenceThresholdDB = t
            let ranges = detectPhrases(in: profile, settings: s)
            if !ranges.isEmpty { candidates.append((t, forcedCutRatio(ranges))) }
            t += 1
        }
        guard let best = candidates.map(\.forced).min() else { return settings.silenceThresholdDB }
        return candidates.first { $0.forced <= best + 0.05 }?.threshold ?? settings.silenceThresholdDB
    }

    // MARK: - Step 1: level analysis (streamed)

    public static func analyzeLevels(
        of url: URL,
        windowDuration: TimeInterval,
        progress: (Double) -> Void = { _ in }
    ) throws -> LevelProfile {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw StudioAudioError.unreadableFile(url) }
        let format = file.processingFormat
        let total = file.length
        guard total > 0 else { throw StudioAudioError.emptyAudio(url) }

        let windowFrames = max(1, Int((format.sampleRate * windowDuration).rounded()))
        let chunkFrames = AVAudioFrameCount(windowFrames * 200)  // 10 s at 50 ms windows
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            throw StudioAudioError.unreadableFile(url)
        }
        let channels = Int(format.channelCount)
        var levels: [Float] = []
        levels.reserveCapacity(Int(total) / windowFrames + 1)
        var framesRead: Int64 = 0

        while true {
            try Task.checkCancellation()
            do { try file.read(into: buffer, frameCount: chunkFrames) } catch {
                if framesRead > 0 { break }  // some decoders throw at EOF
                throw StudioAudioError.unreadableFile(url)
            }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            var offset = 0
            while offset < n {
                let len = min(windowFrames, n - offset)
                var sum: Float = 0
                for c in 0..<channels {
                    var ms: Float = 0
                    vDSP_measqv(data[c] + offset, 1, &ms, vDSP_Length(len))
                    sum += ms
                }
                levels.append(10 * log10(max(sum / Float(channels), 1e-16)))
                offset += len
            }
            framesRead += Int64(n)
            progress(Double(framesRead) / Double(max(total, framesRead)))
        }
        guard framesRead > 0 else { throw StudioAudioError.emptyAudio(url) }
        return LevelProfile(
            levelsDB: levels,
            windowDuration: Double(windowFrames) / format.sampleRate,
            totalDuration: Double(framesRead) / format.sampleRate,
            sampleRate: format.sampleRate,
            channelCount: format.channelCount
        )
    }

    // MARK: - Step 2: phrase detection (pure)

    /// Turns a level profile into phrase ranges (already padded).
    public static func detectPhrases(in profile: LevelProfile, settings: SlicerSettings) -> [PhraseRange] {
        let w = profile.windowDuration
        let db = profile.levelsDB
        guard !db.isEmpty else { return [] }
        let voiced = db.map { $0 > settings.silenceThresholdDB }

        // 1. Runs of voiced windows.
        var runs: [(Int, Int)] = []  // [first, last] window indices
        var i = 0
        while i < voiced.count {
            if voiced[i] {
                var j = i
                while j + 1 < voiced.count, voiced[j + 1] { j += 1 }
                runs.append((i, j))
                i = j + 1
            } else {
                i += 1
            }
        }

        // 2. Bridge gaps shorter than the minimum pause (breaths inside a phrase).
        let minPauseWindows = Int((settings.minimumPauseDuration / w).rounded(.up) - 1e-9)
        var segments: [(Int, Int)] = []
        for run in runs {
            if let last = segments.last, run.0 - last.1 - 1 < minPauseWindows {
                segments[segments.count - 1].1 = run.1
            } else {
                segments.append(run)
            }
        }

        // 3. Drop clicks.
        let minBurstWindows = max(1, Int((settings.minimumBurstDuration / w).rounded()))
        segments.removeAll { $0.1 - $0.0 + 1 < minBurstWindows }

        var ranges = segments.map { PhraseRange(start: Double($0.0) * w, end: Double($0.1 + 1) * w) }

        // 4. Split phrases that run too long at their quietest moment.
        ranges = ranges.flatMap { splitLong($0, db: db, window: w, settings: settings) }

        // 5. Merge phrases that are too short with a neighbour.
        ranges = mergeShort(ranges, settings: settings)

        // 6. Pad, without overlapping neighbours.
        var padded: [PhraseRange] = []
        for (k, r) in ranges.enumerated() {
            let prevEnd = k > 0 ? ranges[k - 1].end : 0
            let nextStart = k + 1 < ranges.count ? ranges[k + 1].start : profile.totalDuration
            let lowerLimit = k > 0 ? (prevEnd + r.start) / 2 : 0
            let upperLimit = k + 1 < ranges.count ? (r.end + nextStart) / 2 : profile.totalDuration
            padded.append(PhraseRange(
                start: max(r.start - settings.leadPadding, lowerLimit),
                end: min(r.end + settings.tailPadding, upperLimit)
            ))
        }
        return padded
    }

    private static func splitLong(_ r: PhraseRange, db: [Float], window w: TimeInterval, settings: SlicerSettings) -> [PhraseRange] {
        guard r.duration > settings.targetMaxPhraseDuration else { return [r] }
        // Search for a cut point that leaves at least the minimum on both sides
        // (or a quarter of the phrase, if the minimum doesn't fit).
        let margin = min(settings.targetMinPhraseDuration, r.duration / 4)
        let lo = Int(((r.start + margin) / w).rounded(.up))
        let hi = Int(((r.end - margin) / w).rounded(.down)) - 1
        guard lo <= hi else { return [r] }
        // Smooth over 3 windows so a single dip doesn't win.
        let candidates = (lo...hi).map { k -> (k: Int, level: Float) in
            let a = db[max(k - 1, 0)], b = db[k], c = db[min(k + 1, db.count - 1)]
            return (k, (a + b + c) / 3)
        }
        let quietest = candidates.map(\.level).min() ?? 0
        // Among the (near-)quietest points, prefer the one closest to the middle
        // so the two halves come out balanced.
        let middle = Double(lo + hi) / 2
        let best = candidates
            .filter { $0.level <= quietest + 0.5 }
            .min { abs(Double($0.k) - middle) < abs(Double($1.k) - middle) }?.k ?? lo
        let cut = (Double(best) + 0.5) * w
        return splitLong(PhraseRange(start: r.start, end: cut), db: db, window: w, settings: settings)
            + splitLong(PhraseRange(start: cut, end: r.end), db: db, window: w, settings: settings)
    }

    /// Joins each too-short phrase to the neighbour across the shorter pause,
    /// as long as the result stays within the maximum length.
    private static func mergeShort(_ ranges: [PhraseRange], settings: SlicerSettings) -> [PhraseRange] {
        var out = ranges
        func canMerge(_ a: Int, _ b: Int) -> Bool {  // a < b, adjacent
            out[b].end - out[a].start <= settings.targetMaxPhraseDuration
                && out[b].start - out[a].end <= settings.maximumMergeGap
        }
        var i = 0
        while i < out.count {
            guard out[i].duration < settings.targetMinPhraseDuration else { i += 1; continue }
            var prevGap: TimeInterval? = nil
            var nextGap: TimeInterval? = nil
            if i > 0, canMerge(i - 1, i) { prevGap = out[i].start - out[i - 1].end }
            if i + 1 < out.count, canMerge(i, i + 1) { nextGap = out[i + 1].start - out[i].end }
            let mergeBackward: Bool
            switch (prevGap, nextGap) {
            case let (p?, n?): mergeBackward = p <= n
            case (.some, nil): mergeBackward = true
            case (nil, .some): mergeBackward = false
            case (nil, nil):
                i += 1  // nothing fits; keep it short
                continue
            }
            if mergeBackward {
                out[i - 1].end = out[i].end
                out.remove(at: i)
                i -= 1  // the merged phrase may still be short
            } else {
                out[i].end = out[i + 1].end
                out.remove(at: i + 1)  // re-check i
            }
        }
        return out
    }

    // MARK: - Step 3: write clips (streamed)

    /// Bit depth for reference clips: 16-bit for compressed (MP3/AAC) and
    /// 16-bit sources, 24-bit for higher-resolution PCM. Compressed audio has
    /// no detail beyond 16 bits, so this halves disk use at no audible cost.
    static func clipBitDepth(for file: AVAudioFile) -> Int {
        let settings = file.fileFormat.settings
        guard (settings[AVFormatIDKey] as? UInt32) == kAudioFormatLinearPCM,
              let depth = settings[AVLinearPCMBitDepthKey] as? Int else { return 16 }
        return depth <= 16 ? 16 : 24
    }

    /// Writes each range to `phrase_0001.wav`, … in the source's own sample
    /// rate and channel count (16- or 24-bit PCM, see `clipBitDepth`).
    public static func writeClips(
        from sourceURL: URL,
        ranges: [PhraseRange],
        to directory: URL,
        progress: (Double) -> Void = { _ in }
    ) throws -> [URL] {
        let source: AVAudioFile
        do { source = try AVAudioFile(forReading: sourceURL) } catch { throw StudioAudioError.unreadableFile(sourceURL) }
        let format = source.processingFormat
        let rate = format.sampleRate
        let chunk: AVAudioFrameCount = AVAudioFrameCount(rate)  // 1 s
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw StudioAudioError.unreadableFile(sourceURL)
        }
        let bitDepth = clipBitDepth(for: source)
        let totalFrames = ranges.reduce(0.0) { $0 + $1.duration * rate }
        var written = 0.0
        var urls: [URL] = []

        for (i, r) in ranges.enumerated() {
            try Task.checkCancellation()
            let url = directory.appending(path: String(format: "phrase_%04d.wav", i + 1))
            let out = try StudioAudioFormat.createWAV(at: url, sampleRate: rate, channels: format.channelCount, bitDepth: bitDepth)
            let startFrame = AVAudioFramePosition((r.start * rate).rounded())
            let endFrame = min(AVAudioFramePosition((r.end * rate).rounded()), source.length)
            source.framePosition = startFrame
            var remaining = endFrame - startFrame
            while remaining > 0 {
                let want = AVAudioFrameCount(min(Int64(chunk), remaining))
                do { try source.read(into: buffer, frameCount: want) } catch { break }
                if buffer.frameLength == 0 { break }
                try out.write(from: buffer)
                remaining -= Int64(buffer.frameLength)
                written += Double(buffer.frameLength)
                progress(written / max(totalFrames, 1))
            }
            urls.append(url)
        }
        return urls
    }
}
