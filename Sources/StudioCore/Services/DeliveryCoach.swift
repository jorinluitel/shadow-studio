import Accelerate
import Foundation

/// Pace and loudness of a take, compared with your own average, so a
/// `[slow]` or `[whisper]` line gets a note when it came out too fast or loud.
public enum DeliveryCoach {
    public struct Measurement: Hashable, Sendable {
        /// Script words per minute of speech (silence at both ends trimmed).
        public var wordsPerMinute: Double
        /// Average loudness of the speech, dBFS RMS.
        public var loudnessDB: Double
        public var speechDuration: TimeInterval
    }

    /// Measures 16 kHz mono samples of a take against a script of `wordCount` words.
    public static func measure(samples: [Float], wordCount: Int, sampleRate: Double = 16_000) -> Measurement? {
        let window = Int(sampleRate * 0.02)
        guard wordCount > 0, samples.count >= window * 5 else { return nil }
        var levels: [Float] = []
        levels.reserveCapacity(samples.count / window)
        samples.withUnsafeBufferPointer { buf in
            var i = 0
            while i + window <= buf.count {
                var ms: Float = 0
                vDSP_measqv(buf.baseAddress! + i, 1, &ms, vDSP_Length(window))
                levels.append(ms)
                i += window
            }
        }
        let peakDB = 10 * log10(max(levels.max() ?? 0, 1e-12))
        guard peakDB > -55 else { return nil }  // nothing but silence
        let gate = powf(10, max(-55, peakDB - 35) / 10)
        guard let first = levels.firstIndex(where: { $0 > gate }),
              let last = levels.lastIndex(where: { $0 > gate }) else { return nil }
        let span = Double(last - first + 1) * 0.02
        guard span >= 0.3 else { return nil }
        let voiced = levels[first...last].filter { $0 > gate }
        let meanSquare = voiced.reduce(0, +) / Float(max(voiced.count, 1))
        return Measurement(
            wordsPerMinute: Double(wordCount) / span * 60,
            loudnessDB: Double(10 * log10(max(meanSquare, 1e-12))),
            speechDuration: span
        )
    }

    /// Your usual delivery, from earlier checked takes.
    public struct Baseline: Hashable, Sendable {
        /// Your pace with style adjustments removed (WPM ÷ the style's multiplier).
        public var paceWPM: Double?
        /// Average loudness of normal / fast / slow lines.
        public var loudnessDB: Double?
        public var takeCount: Int
        public static let minimumTakes = 3
        public var isReady: Bool { takeCount >= Self.minimumTakes && paceWPM != nil }
    }

    /// Baseline from every checked take that was mostly said right (score ≥ 60%),
    /// leaving out `excludingTake` (the one being judged).
    public static func baseline(from clips: [PhraseClip], excludingTake: String? = nil) -> Baseline {
        var paces: [Double] = []
        var loudness: [Double] = []
        for clip in clips {
            for (name, e) in clip.takeEvaluations where name != excludingTake {
                guard e.accuracy >= PhraseStatus.checkThreshold, let wpm = e.wordsPerMinute else { continue }
                let style = e.style ?? clip.deliveryStyle
                paces.append(wpm / style.sweepMultiplier)
                if let db = e.loudnessDB, style == .normal || style == .fast || style == .slow { loudness.append(db) }
            }
        }
        func median(_ v: [Double]) -> Double? {
            guard !v.isEmpty else { return nil }
            let s = v.sorted()
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        return Baseline(paceWPM: median(paces), loudnessDB: median(loudness), takeCount: paces.count)
    }

    public struct Note: Hashable, Sendable {
        public enum Kind: Sendable { case onTarget, adjust, info }
        public var kind: Kind
        public var text: String
    }

    /// Pace may be this far off the target before a note says so.
    public static let paceTolerance = 0.10
    /// A `[whisper]` line should be at least this much quieter than your usual level (dB).
    public static let whisperDrop = 4.0

    /// One short coaching note for a take, or nil when there's nothing measured.
    public static func note(wordsPerMinute wpm: Double?, loudnessDB: Double?, style: DeliveryStyle, baseline: Baseline) -> Note? {
        guard let wpm else { return nil }
        let pace = Int(wpm.rounded())
        guard baseline.isReady, let usual = baseline.paceWPM else {
            let n = baseline.takeCount
            return Note(kind: .info, text: "\(pace) WPM · learning your usual pace (\(n) of \(Baseline.minimumTakes) clear takes)")
        }
        let target = usual * style.sweepMultiplier
        let aim = Int(target.rounded())
        var problems: [String] = []
        switch style {
        case .fast:
            if wpm < target * (1 - paceTolerance) { problems.append("too slow for [fast]: \(pace) WPM, aim for about \(aim)") }
        case .slow, .whisper, .dramatic:
            if wpm > target * (1 + paceTolerance) { problems.append("too fast for \(style.tag): \(pace) WPM, aim for about \(aim)") }
        case .normal:
            if abs(wpm - target) > target * 0.2 {
                problems.append("\(wpm > target ? "faster" : "slower") than your usual pace: \(pace) vs \(aim) WPM")
            }
        }
        if style == .whisper, let db = loudnessDB, let usualDB = baseline.loudnessDB, db > usualDB - whisperDrop {
            problems.append(String(format: "too loud for [whisper]: %.0f dB vs your usual %.0f dB, drop at least %.0f dB", db, usualDB, whisperDrop))
        }
        if problems.isEmpty {
            let label = style == .normal ? "your usual pace" : style.tag
            return Note(kind: .onTarget, text: "On target for \(label): \(pace) WPM (aim \(aim))")
        }
        let text = problems.joined(separator: "; ")
        return Note(kind: .adjust, text: text.prefix(1).uppercased() + text.dropFirst())
    }
}
