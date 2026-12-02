import AVFoundation
import Accelerate
import Foundation

/// YIN pitch tracker (de Cheveigné & Kawahara, 2002) built on vDSP.
///
/// 30 ms frames, 10 ms hop, 75–500 Hz. The difference function is computed
/// from one cross-correlation (`vDSP_conv`) and running energies, so a frame
/// costs one vectorised pass instead of a loop per lag.
public struct PitchTracker: Sendable {
    public struct Config: Sendable, Hashable {
        public var sampleRate: Double = 16_000
        public var minHz: Double = 75
        public var maxHz: Double = 500
        public var frameDuration: Double = 0.03
        public var hopDuration: Double = 0.01
        /// YIN absolute threshold on the normalised difference.
        public var threshold: Float = 0.15
        /// Frames whose best normalised difference is above this are unvoiced.
        public var voicingLimit: Float = 0.35
        /// Frames quieter than this (dBFS RMS) are unvoiced.
        public var silenceDB: Float = -50

        public init(sampleRate: Double = 16_000) { self.sampleRate = sampleRate }

        /// Singing: 65 Hz (C2) to about 1,050 Hz (C6), so high voices and
        /// head voice still track.
        public static func singing(sampleRate: Double = 16_000) -> Config {
            var c = Config(sampleRate: sampleRate)
            c.minHz = 65
            c.maxHz = 1050
            return c
        }
    }

    public let config: Config
    let frameLength: Int
    let hop: Int
    let tauMin: Int
    let tauMax: Int

    public init(config: Config = Config()) {
        self.config = config
        frameLength = Int((config.frameDuration * config.sampleRate).rounded())
        hop = max(1, Int((config.hopDuration * config.sampleRate).rounded()))
        tauMin = max(2, Int((config.sampleRate / config.maxHz).rounded(.down)))
        tauMax = Int((config.sampleRate / config.minHz).rounded(.up))
    }

    /// Samples needed to analyse one frame (the frame plus the longest lag).
    var span: Int { frameLength + tauMax + 1 }

    /// Pitch contour of `samples` (mono). Point `i` is centred on
    /// `timeOffset + i·hop + frame/2`.
    public func track(_ samples: [Float], timeOffset: TimeInterval = 0, silenceDB: Float? = nil) -> [PitchPoint] {
        guard samples.count >= span else { return [] }
        let gate = silenceDB ?? config.silenceDB
        var scratch = Scratch(tauMax: tauMax)
        var points: [PitchPoint] = []
        points.reserveCapacity((samples.count - span) / hop + 1)
        samples.withUnsafeBufferPointer { buf in
            var start = 0
            while start + span <= samples.count {
                let (hz, conf) = estimate(buf.baseAddress! + start, gateDB: gate, scratch: &scratch)
                let t = timeOffset + (Double(start) + Double(frameLength) / 2) / config.sampleRate
                points.append(PitchPoint(time: t, frequencyHz: hz, confidence: conf))
                start += hop
            }
        }
        return PitchTracker.clean(points)
    }

    struct Scratch {
        var corr: [Float]
        var cmnd: [Float]
        init(tauMax: Int) {
            corr = [Float](repeating: 0, count: tauMax + 1)
            cmnd = [Float](repeating: 1, count: tauMax + 1)
        }
    }

    /// One frame starting at `x` (needs `span` samples). Returns (Hz, confidence); Hz = 0 when unvoiced.
    func estimate(_ x: UnsafePointer<Float>, gateDB: Float, scratch: inout Scratch) -> (Float, Float) {
        let w = frameLength
        var meanSquare: Float = 0
        vDSP_measqv(x, 1, &meanSquare, vDSP_Length(w))
        let db = 10 * log10(max(meanSquare, 1e-12))
        guard db > gateDB else { return (0, 0) }

        // r(τ) = Σ_{j<w} x[j]·x[j+τ] for τ = 0…tauMax.
        scratch.corr.withUnsafeMutableBufferPointer { c in
            vDSP_conv(x, 1, x, 1, c.baseAddress!, 1, vDSP_Length(tauMax + 1), vDSP_Length(w))
        }
        // d(τ) = e(0) + e(τ) − 2 r(τ), with e(τ) = Σ_{j<w} x[j+τ]².
        let e0 = scratch.corr[0]
        var eTau = e0
        var running: Float = 0
        var cmnd: [Float] = []
        swap(&cmnd, &scratch.cmnd)
        defer { swap(&cmnd, &scratch.cmnd) }
        cmnd[0] = 1
        for tau in 1...tauMax {
            let out = x[tau - 1], inn = x[tau - 1 + w]
            eTau += inn * inn - out * out
            let d = max(0, e0 + eTau - 2 * scratch.corr[tau])
            running += d
            cmnd[tau] = running > 0 ? d * Float(tau) / running : 1
        }
        // First dip under the threshold, followed down to its local minimum;
        // otherwise the global minimum if it's periodic enough.
        var best = -1
        for tau in tauMin...tauMax where cmnd[tau] < config.threshold {
            var t = tau
            while t + 1 <= tauMax, cmnd[t + 1] < cmnd[t] { t += 1 }
            best = t
            break
        }
        if best < 0 {
            var globalTau = tauMin
            for tau in tauMin...tauMax where cmnd[tau] < cmnd[globalTau] { globalTau = tau }
            guard cmnd[globalTau] < config.voicingLimit else { return (0, 0) }
            best = globalTau
        }
        let bestValue = cmnd[best]
        // Parabolic interpolation on the difference function.
        var refined = Float(best)
        if best > tauMin, best < tauMax {
            let a = cmnd[best - 1], b = cmnd[best], c = cmnd[best + 1]
            let denom = a - 2 * b + c
            if abs(denom) > 1e-9 { refined += 0.5 * (a - c) / denom }
        }
        let hz = Float(config.sampleRate) / refined
        guard hz >= Float(config.minHz) * 0.97, hz <= Float(config.maxHz) * 1.03 else { return (0, 0) }
        return (hz, max(0, min(1, 1 - bestValue)))
    }

    /// Drops voiced runs shorter than 3 frames and median-filters the rest
    /// (5 frames) to remove single-frame octave jumps.
    public static func clean(_ points: [PitchPoint]) -> [PitchPoint] {
        var out = points
        var i = 0
        while i < out.count {
            guard out[i].isVoiced else { i += 1; continue }
            var j = i
            while j < out.count, out[j].isVoiced { j += 1 }
            if j - i < 3 {
                for k in i..<j { out[k].frequencyHz = 0; out[k].confidence = 0 }
            } else {
                let run = points[i..<j].map(\.frequencyHz)
                for k in i..<j {
                    let lo = max(i, k - 2) - i, hi = min(j - 1, k + 2) - i
                    let window = run[lo...hi].sorted()
                    out[k].frequencyHz = window[window.count / 2]
                }
            }
            i = j
        }
        return out
    }
}

/// File-level pitch analysis and helpers for drawing contours.
public enum PitchTrackerService {
    /// Pitch contour of an audio file (any format; analysed at 16 kHz mono).
    public static func contour(of url: URL, singing: Bool = false) async throws -> [PitchPoint] {
        try await Task.detached(priority: .utility) {
            try contour(samples: AudioSampleLoader.mono16k(url), singing: singing)
        }.value
    }

    /// Pitch contour of 16 kHz mono samples. The silence gate follows the
    /// clip's own loudness so quiet recordings still track. `singing`
    /// widens the range to 65–1,050 Hz.
    public static func contour(samples: [Float], singing: Bool = false) -> [PitchPoint] {
        let tracker = PitchTracker(config: singing ? .singing() : .init())
        return tracker.track(samples, silenceDB: adaptiveGate(samples))
    }

    /// 35 dB below the loudest 30 ms stretch, never below −60 dBFS.
    static func adaptiveGate(_ samples: [Float]) -> Float {
        let w = 480
        guard samples.count >= w else { return -50 }
        var loudest: Float = 0
        samples.withUnsafeBufferPointer { buf in
            var i = 0
            while i + w <= samples.count {
                var ms: Float = 0
                vDSP_measqv(buf.baseAddress! + i, 1, &ms, vDSP_Length(w))
                loudest = max(loudest, ms)
                i += w / 2
            }
        }
        let peakDB = 10 * log10(max(loudest, 1e-12))
        return max(-60, peakDB - 35)
    }

    /// Median of the voiced frequencies (Hz), or nil when nothing is voiced.
    public static func medianHz(_ points: [PitchPoint]) -> Float? {
        let voiced = points.filter(\.isVoiced).map(\.frequencyHz).sorted()
        guard !voiced.isEmpty else { return nil }
        return voiced[voiced.count / 2]
    }

    /// Semitones relative to `reference` Hz (nil for unvoiced points).
    public static func semitones(_ hz: Float, relativeTo reference: Float) -> Float? {
        guard hz > 0, reference > 0 else { return nil }
        return 12 * log2(hz / reference)
    }
}

/// Reads any audio file into 16 kHz mono Float samples (WhisperKit's input
/// format, and the pitch tracker's analysis rate).
public enum AudioSampleLoader {
    public static let format16k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    /// Audio already in memory (the Mac voice) as 16 kHz mono samples.
    public static func mono16k(buffer: AVAudioPCMBuffer) throws -> [Float] {
        let out = try StudioAudioFormat.convert(buffer, to: format16k)
        guard let ch = out.floatChannelData, out.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }

    public static func mono16k(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        guard let converter = AVAudioConverter(from: inFormat, to: format16k) else {
            throw StudioAudioError.formatConversionFailed("\(inFormat) → 16 kHz mono")
        }
        converter.downmix = true
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) * 16_000 / inFormat.sampleRate) + 1024)
        let chunk: AVAudioFrameCount = 32_768
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk),
              let outBuf = AVAudioPCMBuffer(pcmFormat: format16k, frameCapacity: AVAudioFrameCount(Double(chunk) * 16_000 / inFormat.sampleRate) + 1024)
        else { throw StudioAudioError.formatConversionFailed("buffer allocation") }

        let reader = ChunkReader(file: file, buffer: inBuf)
        while true {
            outBuf.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: outBuf, error: &error) { _, outStatus in
                reader.next(outStatus)
            }
            if status == .error { throw StudioAudioError.formatConversionFailed(error?.localizedDescription ?? "convert") }
            if outBuf.frameLength > 0, let ch = outBuf.floatChannelData {
                samples.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: Int(outBuf.frameLength)))
            }
            if status == .endOfStream || (status == .inputRanDry && reader.finished) { break }
        }
        return samples
    }
}

/// Feeds an AVAudioConverter from a file, one chunk at a time.
final class ChunkReader: @unchecked Sendable {
    let file: AVAudioFile
    let buffer: AVAudioPCMBuffer
    private(set) var finished = false

    init(file: AVAudioFile, buffer: AVAudioPCMBuffer) {
        self.file = file
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if finished { status.pointee = .endOfStream; return nil }
        do {
            buffer.frameLength = 0
            try file.read(into: buffer)
        } catch {
            finished = true
            status.pointee = .endOfStream
            return nil
        }
        if buffer.frameLength == 0 {
            finished = true
            status.pointee = .endOfStream
            return nil
        }
        status.pointee = .haveData
        return buffer
    }
}

/// Pitch tracking while recording. Fed from the audio tap thread; hands new
/// points to `onPoints`. All state is behind a lock.
final class LivePitchTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let tracker: PitchTracker
    private var pending: [Float] = []
    private var consumed = 0  // samples already dropped from the front of `pending`
    private var scratch: PitchTracker.Scratch
    private var recent: [PitchPoint] = []
    private let onPoints: @Sendable ([PitchPoint]) -> Void

    init(sampleRate: Double, singing: Bool = false, onPoints: @escaping @Sendable ([PitchPoint]) -> Void) {
        tracker = PitchTracker(config: singing ? .singing(sampleRate: sampleRate) : .init(sampleRate: sampleRate))
        scratch = .init(tauMax: tracker.tauMax)
        self.onPoints = onPoints
    }

    /// Appends mono samples and analyses every complete frame.
    func append(_ samples: UnsafeBufferPointer<Float>) {
        lock.lock()
        pending.append(contentsOf: samples)
        var produced: [PitchPoint] = []
        let span = tracker.span, hop = tracker.hop
        pending.withUnsafeBufferPointer { buf in
            var start = 0
            while start + span <= buf.count {
                let (hz, conf) = tracker.estimate(buf.baseAddress! + start, gateDB: -50, scratch: &scratch)
                let t = (Double(consumed + start) + Double(tracker.frameLength) / 2) / tracker.config.sampleRate
                produced.append(PitchPoint(time: t, frequencyHz: hz, confidence: conf))
                start += hop
            }
            if start > 0 {
                consumed += start
            }
        }
        let drop = (produced.count) * hop
        if drop > 0 { pending.removeFirst(drop) }
        lock.unlock()
        if !produced.isEmpty { onPoints(produced) }
    }
}
