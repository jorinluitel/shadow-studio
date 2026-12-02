import Foundation

/// Note names, MIDI numbers and cents.
public enum MusicNote {
    public static let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    /// MIDI note number (A4 = 69) as a real number.
    public static func midi(_ hz: Float) -> Float { 69 + 12 * log2(hz / 440) }
    public static func hz(_ midi: Float) -> Float { 440 * powf(2, (midi - 69) / 12) }

    /// "A4", "C♯5".
    public static func name(_ midi: Int) -> String {
        names[((midi % 12) + 12) % 12] + "\(Int((Double(midi) / 12).rounded(.down)) - 1)"
    }

    /// Without the octave: "A", "C♯".
    public static func pitchClass(_ midi: Int) -> String { names[((midi % 12) + 12) % 12] }

    /// The closest note and how far off it you are (cents, −50…+50).
    public static func nearest(_ hz: Float) -> (midi: Int, cents: Float)? {
        guard hz > 0 else { return nil }
        let m = midi(hz)
        let n = Int(m.rounded())
        return (n, (m - Float(n)) * 100)
    }

    /// A cents difference folded into −600…+600 (octaves don't count).
    public static func foldCents(_ c: Float) -> Float {
        var d = c.truncatingRemainder(dividingBy: 1200)
        if d > 600 { d -= 1200 }
        if d < -600 { d += 1200 }
        return d
    }

    /// One held note of a melody.
    public struct Segment: Hashable, Sendable {
        public var start: TimeInterval
        public var end: TimeInterval
        public var midi: Int
        public var duration: TimeInterval { end - start }
    }

    /// The melody as held notes: runs that stay on one semitone (a frame or
    /// two of wobble allowed), at least `minDuration` long.
    public static func segments(_ points: [PitchPoint], keyShift: Int = 0, minDuration: TimeInterval = 0.08) -> [Segment] {
        var out: [Segment] = []
        var current: (start: TimeInterval, end: TimeInterval, values: [Float])?
        var strays = 0
        func flush() {
            if let c = current, c.end - c.start >= minDuration {
                let sorted = c.values.sorted()
                out.append(Segment(start: c.start, end: c.end, midi: Int(sorted[sorted.count / 2].rounded())))
            }
            current = nil
            strays = 0
        }
        for p in points {
            guard p.isVoiced else { flush(); continue }
            let m = midi(p.frequencyHz) + Float(keyShift)
            if var c = current {
                let center = c.values.sorted()[c.values.count / 2]
                if abs(m - center) <= 0.7 || (strays < 2 && abs(m - center) <= 1.5) {
                    if abs(m - center) > 0.7 { strays += 1 } else { strays = 0 }
                    c.values.append(m)
                    c.end = p.time + 0.005
                    current = c
                    continue
                }
                flush()
            }
            current = (p.time - 0.005, p.time + 0.005, [m])
        }
        flush()
        return out
    }
}

/// Scores a sung take against the singer: pitch in cents and timing.
public enum SingingScorer {
    /// Full credit this close to the note (cents)…
    public static let fullCreditCents: Float = 35
    /// …falling to none this far away.
    public static let noCreditCents: Float = 100
    /// How far either side of the expected place to look for your phrase (s).
    public static let maxLag: TimeInterval = 0.45

    /// - Parameters:
    ///   - reference: the singer's pitch, seconds from the phrase start.
    ///   - user: your pitch, seconds from the take start.
    ///   - userOffset: phrase time of the take's first sample (from when the
    ///     backing started); nil when unknown (it's then searched over the
    ///     whole take).
    ///   - keyShift: semitones you're singing it transposed by.
    public static func score(
        reference: [PitchPoint], user: [PitchPoint], userOffset: TimeInterval?, keyShift: Int = 0, octaveFree: Bool = true
    ) -> SingingEvaluation {
        let ref = reference.filter(\.isVoiced)
        guard !ref.isEmpty else {
            return SingingEvaluation(pitchAccuracy: 0, averageCentsOff: nil, centsBias: nil, timingOffset: nil, coverage: 0, keyShift: keyShift)
        }
        // Your pitch on a 10 ms grid of phrase time (before any lag).
        let hop = 0.01
        let base = userOffset ?? 0
        var grid: [Int: Float] = [:]
        for p in user where p.isVoiced {
            grid[Int(((p.time + base) / hop).rounded())] = MusicNote.midi(p.frequencyHz)
        }
        func userMidi(at t: TimeInterval) -> Float? {
            let k = Int((t / hop).rounded())
            return grid[k] ?? grid[k - 1] ?? grid[k + 1]
        }
        let refMidi = ref.map { (t: $0.time, m: MusicNote.midi($0.frequencyHz) + Float(keyShift)) }
        func diff(_ u: Float, _ r: Float) -> Float {
            let c = (u - r) * 100
            return octaveFree ? MusicNote.foldCents(c) : c
        }
        func credit(_ cents: Float) -> Float {
            let a = abs(cents)
            if a <= fullCreditCents { return 1 }
            if a >= noCreditCents { return 0 }
            return 1 - (a - fullCreditCents) / (noCreditCents - fullCreditCents)
        }

        // Where your phrase sits: the lag where you're singing when the
        // singer is, and on their notes.
        var lags: [TimeInterval] = []
        if userOffset == nil {
            let userTimes = user.filter(\.isVoiced).map(\.time)
            if let first = userTimes.first, let last = userTimes.last, let r0 = ref.first?.time {
                var l = first - r0 - 1
                while l <= last - r0 + 0.01 { lags.append(l); l += hop }
            }
        } else {
            var l = -maxLag
            while l <= maxLag + 1e-9 { lags.append(l); l += hop }
        }
        if lags.isEmpty { lags = [0] }
        // A move costs a little, so sliding a whole note along to make a
        // wrong note look right doesn't pay (with a known offset).
        let movePenalty: Float = userOffset == nil ? 0 : Float(refMidi.count)
        let scores: [Float] = lags.map { lag in
            var s: Float = 0
            for r in refMidi {
                guard let u = userMidi(at: r.t + lag) else { continue }
                s += 0.5 + credit(diff(u, r.m))
            }
            return s - movePenalty * Float(abs(lag))
        }
        // Near-ties (a long held note fits many lags): the smallest move wins.
        let top = scores.max() ?? 0
        let bestLag = zip(lags, scores).filter { $0.1 >= top - 1 }.min { abs($0.0) < abs($1.0) }?.0 ?? 0

        var credits: Float = 0
        var overlap = 0
        var diffs: [Float] = []
        for r in refMidi {
            guard let u = userMidi(at: r.t + bestLag) else { continue }
            overlap += 1
            let d = diff(u, r.m)
            diffs.append(d)
            credits += credit(d)
        }
        let n = Double(refMidi.count)
        let sortedAbs = diffs.map(abs).sorted()
        let sorted = diffs.sorted()
        return SingingEvaluation(
            pitchAccuracy: Double(credits) / n * 100,
            averageCentsOff: sortedAbs.isEmpty ? nil : Double(sortedAbs[sortedAbs.count / 2]),
            centsBias: sorted.isEmpty ? nil : Double(sorted[sorted.count / 2]),
            timingOffset: overlap == 0 ? nil : bestLag,
            coverage: Double(overlap) / n * 100,
            keyShift: keyShift
        )
    }

    /// "18¢ sharp", "on the note".
    public static func describe(cents: Double?) -> String? {
        guard let c = cents else { return nil }
        if abs(c) < 10 { return "on the note" }
        return "\(Int(abs(c).rounded()))¢ \(c > 0 ? "sharp" : "flat")"
    }

    /// "80 ms late", "on time".
    public static func describe(timing: TimeInterval?) -> String? {
        guard let t = timing else { return nil }
        if abs(t) < 0.04 { return "on time" }
        if abs(t) >= maxLag - 0.005 { return "over \(Int(maxLag * 1000 - 50)) ms \(t > 0 ? "late" : "early")" }
        return "\(Int((abs(t) * 1000).rounded())) ms \(t > 0 ? "late" : "early")"
    }
}
