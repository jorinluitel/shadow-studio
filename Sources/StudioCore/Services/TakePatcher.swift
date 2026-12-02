import AVFoundation
import Accelerate
import Foundation

/// Joins a short re-recorded stretch into an existing take: cut at the
/// pauses around the stretch, match the loudness, blend both joins. The
/// result is written as a new file; the original take isn't touched.
public enum TakePatcher {
    public struct Result: Sendable, Hashable {
        public var duration: TimeInterval
        /// Gain applied to the inserted audio to match the take (dB).
        public var gainDB: Double
        /// Where the take was cut (seconds in the original).
        public var cutIn: TimeInterval
        public var cutOut: TimeInterval
    }

    /// Where to look for the pauses to cut at, from where the take's words
    /// were heard: before the section's first word, after its last.
    public static func cutWindows(
        timings: [WordTiming?], range: ClosedRange<Int>, takeDuration: TimeInterval
    ) -> (cutIn: ClosedRange<TimeInterval>, cutOut: ClosedRange<TimeInterval>)? {
        guard timings.indices.contains(range.lowerBound), timings.indices.contains(range.upperBound),
              let first = timings[range.lowerBound], let last = timings[range.upperBound] else { return nil }
        let before = range.lowerBound > 0 ? timings[range.lowerBound - 1] : nil
        let after = range.upperBound + 1 < timings.count ? timings[range.upperBound + 1] : nil
        let inHi = first.start + 0.02
        var inLo = before.map { min($0.end, inHi - 0.03) } ?? max(0, first.start - 0.3)
        if inHi - inLo < 0.06 { inLo = max(0, inHi - 0.12) }
        let outLo = max(last.end - 0.02, inHi + 0.05)
        var outHi = after.map { max($0.start, outLo + 0.03) } ?? min(takeDuration, last.end + 0.4)
        if outHi - outLo < 0.06 { outHi = min(takeDuration, outLo + 0.12) }
        guard inLo < inHi, outLo < outHi else { return nil }
        return (inLo ... inHi, outLo ... outHi)
    }

    /// Cut-window moves (seconds) to try, best guess first.
    public static let candidateShifts: [(cutIn: TimeInterval, cutOut: TimeInterval)] = [
        (0, 0), (0, 0.08), (0.08, 0), (0, -0.08), (-0.08, 0), (0, 0.16), (0.08, 0.08),
        (-0.08, 0.08), (0, 0.24), (0.16, 0), (0, -0.16), (-0.16, 0),
    ]

    /// The recogniser's word times drift (often ending a few tenths early).
    /// Stretches them so the first word starts and the last ends where the
    /// speech in the audio does.
    public static func fitTimings(_ timings: [WordTiming?], toSpeech speech: ClosedRange<TimeInterval>) -> [WordTiming?] {
        guard let first = timings.compactMap({ $0 }).first, let last = timings.compactMap({ $0 }).last, last.end > first.start + 0.1 else { return timings }
        let scale = (speech.upperBound - speech.lowerBound) / (last.end - first.start)
        guard scale > 0.7, scale < 1.4 else { return timings }  // way off: leave them alone
        func map(_ t: TimeInterval) -> TimeInterval { speech.lowerBound + (t - first.start) * scale }
        return timings.map { $0.map { WordTiming(start: map($0.start), end: map($0.end)) } }
    }

    /// Where the speech starts and ends in a file (40 dB below its peak).
    public static func speechSpan(of url: URL) throws -> ClosedRange<TimeInterval>? {
        let (x, rate) = try loadMono(url, sampleRate: nil)
        let trimmedStart = firstSound(x, sampleRate: rate)
        let trimmedEnd = firstSound(Array(x.reversed()), sampleRate: rate)
        guard let a = trimmedStart, let b = trimmedEnd else { return nil }
        let start = Double(a) / rate, end = Double(x.count - b) / rate
        return end > start ? start ... end : nil
    }

    private static func firstSound(_ x: [Float], sampleRate rate: Double) -> Int? {
        let w = max(1, Int(rate * 0.01))
        var levels: [Float] = []
        x.withUnsafeBufferPointer { p in
            var i = 0
            while i + w <= x.count {
                var ms: Float = 0
                vDSP_measqv(p.baseAddress! + i, 1, &ms, vDSP_Length(w))
                levels.append(ms)
                i += w
            }
        }
        let peakDB = 10 * log10(max(levels.max() ?? 0, 1e-12))
        guard peakDB > -60 else { return nil }
        let gate = powf(10, max(-65, peakDB - 40) / 10)
        return levels.firstIndex(where: { $0 > gate }).map { $0 * w }
    }

    /// A window moved by `seconds` (never before 0).
    public static func shift(_ w: ClosedRange<TimeInterval>, by seconds: TimeInterval) -> ClosedRange<TimeInterval> {
        max(0, w.lowerBound + seconds) ... max(0, w.upperBound + seconds)
    }

    /// Writes `output`: `original` with the part between the two cut windows
    /// replaced by the speech in `insert`.
    public static func patch(
        original: URL, cutInWindow: ClosedRange<TimeInterval>, cutOutWindow: ClosedRange<TimeInterval>,
        insert: URL, output: URL, crossfade: TimeInterval = 0.025
    ) throws -> Result {
        let (orig, rate) = try loadMono(original, sampleRate: nil)
        let (ins, _) = try loadMono(insert, sampleRate: rate)
        let r = splice(original: orig, insert: ins, sampleRate: rate, cutInWindow: cutInWindow, cutOutWindow: cutOutWindow, crossfade: crossfade)
        let file = try StudioAudioFormat.createWAV(at: output, sampleRate: rate, channels: 1, bitDepth: 24)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, r.samples.count))) else {
            throw StudioAudioError.formatConversionFailed("buffer allocation")
        }
        buffer.frameLength = AVAudioFrameCount(r.samples.count)
        r.samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: r.samples.count) }
        try file.write(from: buffer)
        return Result(duration: Double(r.samples.count) / rate, gainDB: r.gainDB, cutIn: r.cutIn, cutOut: r.cutOut)
    }

    /// The splice itself, on samples.
    static func splice(
        original: [Float], insert rawInsert: [Float], sampleRate rate: Double,
        cutInWindow: ClosedRange<TimeInterval>, cutOutWindow: ClosedRange<TimeInterval>, crossfade: TimeInterval
    ) -> (samples: [Float], gainDB: Double, cutIn: TimeInterval, cutOut: TimeInterval) {
        let frame = max(1, Int(rate * 0.01))
        func index(_ t: TimeInterval) -> Int { min(original.count, max(0, Int(t * rate))) }
        let cutIn = quietest(original, in: index(cutInWindow.lowerBound) ..< index(cutInWindow.upperBound), frame: frame)
        var cutOut = quietest(original, in: index(cutOutWindow.lowerBound) ..< index(cutOutWindow.upperBound), frame: frame)
        cutOut = max(cutOut, cutIn)

        // Keep only the speech of the attempt, with a little air either side.
        var insert = trimToSpeech(rawInsert, sampleRate: rate, padding: 0.06)
        // Match loudness to the take's own speech.
        let gainDB: Double = {
            guard let a = LoudnessMeter.loudness(of: original, sampleRate: rate),
                  let b = LoudnessMeter.loudness(of: insert, sampleRate: rate) else { return 0 }
            return min(12, max(-12, a - b))
        }()
        var g = Float(pow(10, gainDB / 20))
        vDSP_vsmul(insert, 1, &g, &insert, 1, vDSP_Length(insert.count))

        let head = Array(original[..<cutIn]), tail = Array(original[cutOut...])
        let xf = min(Int(crossfade * rate), head.count, tail.count, insert.count / 2)
        var out: [Float] = []
        out.reserveCapacity(head.count + insert.count + tail.count)
        out.append(contentsOf: head.dropLast(xf))
        // Equal-power blends at both joins.
        for k in 0 ..< xf {
            let p = Float(k) / Float(max(xf, 1)) * .pi / 2
            out.append(head[head.count - xf + k] * cos(p) + insert[k] * sin(p))
        }
        out.append(contentsOf: insert[xf ..< insert.count - xf])
        for k in 0 ..< xf {
            let p = Float(k) / Float(max(xf, 1)) * .pi / 2
            out.append(insert[insert.count - xf + k] * cos(p) + tail[k] * sin(p))
        }
        out.append(contentsOf: tail.dropFirst(xf))
        return (out, gainDB, Double(cutIn) / rate, Double(cutOut) / rate)
    }

    /// Centre of the quietest 10 ms frame in `range` (the start of the range when it's empty).
    static func quietest(_ x: [Float], in range: Range<Int>, frame: Int) -> Int {
        let lo = max(0, range.lowerBound), hi = min(x.count, range.upperBound)
        guard hi - lo >= frame else { return min(x.count, lo) }
        var best = lo, bestEnergy = Float.greatestFiniteMagnitude
        x.withUnsafeBufferPointer { p in
            var i = lo
            while i + frame <= hi {
                var ms: Float = 0
                vDSP_measqv(p.baseAddress! + i, 1, &ms, vDSP_Length(frame))
                if ms < bestEnergy { bestEnergy = ms; best = i }
                i += frame / 2
            }
        }
        return min(x.count, best + frame / 2)
    }

    /// From just before the first sound to just after the last (40 dB below the peak).
    static func trimToSpeech(_ x: [Float], sampleRate rate: Double, padding: TimeInterval) -> [Float] {
        let w = max(1, Int(rate * 0.01))
        guard x.count >= w else { return x }
        var levels: [Float] = []
        x.withUnsafeBufferPointer { p in
            var i = 0
            while i + w <= x.count {
                var ms: Float = 0
                vDSP_measqv(p.baseAddress! + i, 1, &ms, vDSP_Length(w))
                levels.append(ms)
                i += w
            }
        }
        let peakDB = 10 * log10(max(levels.max() ?? 0, 1e-12))
        guard peakDB > -60 else { return x }
        let gate = powf(10, max(-65, peakDB - 40) / 10)
        guard let first = levels.firstIndex(where: { $0 > gate }), let last = levels.lastIndex(where: { $0 > gate }) else { return x }
        let pad = Int(padding * rate)
        return Array(x[max(0, first * w - pad) ..< min(x.count, (last + 1) * w + pad)])
    }

    /// A file as mono Float samples, at `sampleRate` (or its own rate).
    static func loadMono(_ url: URL, sampleRate: Double?) throws -> ([Float], Double) {
        let file = try AVAudioFile(forReading: url)
        let rate = sampleRate ?? file.processingFormat.sampleRate
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
            throw StudioAudioError.emptyAudio(url)
        }
        try file.read(into: buffer)
        let out = try StudioAudioFormat.convert(buffer, to: mono)
        guard let ch = out.floatChannelData else { throw StudioAudioError.emptyAudio(url) }
        return (Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength))), rate)
    }
}
