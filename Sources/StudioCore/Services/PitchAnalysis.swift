import Foundation

/// Ways of comparing two pitch contours for the pitch views and the fix loop.
///
/// Everything is measured within each speaker's own voice: semitones from
/// that speaker's median (or 0…1 of their own range for the shape view), so a
/// deep voice shadowing a high one isn't marked wrong.
public enum PitchAnalysis {
    /// One voiced moment: `value` is semitones from the median (or 0…1 for shapes).
    public struct Sample: Hashable, Sendable {
        public var time: TimeInterval
        public var value: Float
        public init(time: TimeInterval, value: Float) {
            self.time = time
            self.value = value
        }
    }

    /// Within this many semitones of the reference counts as a match.
    public static let matchBand: Float = 2
    /// A word whose pitch moves more than this (semitones) rises or falls.
    public static let directionThreshold: Float = 1.5

    // MARK: Semitones

    /// Voiced points as semitones from `median` (the contour's own median by default).
    public static func semitoneSeries(_ points: [PitchPoint], median: Float? = nil) -> [Sample] {
        guard let m = median ?? PitchTrackerService.medianHz(points) else { return [] }
        let raw = points.compactMap { p -> Sample? in
            guard p.isVoiced, let st = PitchTrackerService.semitones(p.frequencyHz, relativeTo: m) else { return nil }
            return Sample(time: p.time, value: st)
        }
        return removingOctaveSlips(raw)
    }

    /// The tracker sometimes locks onto a harmonic for a few frames and
    /// reads a whole octave out. A point more than 7 semitones from the
    /// median of its neighbours (±150 ms) is moved back by an octave.
    public static func removingOctaveSlips(_ s: [Sample]) -> [Sample] {
        guard s.count >= 5 else { return s }
        return s.indices.map { i in
            var near: [Float] = []
            var j = i
            while j > 0, s[i].time - s[j - 1].time <= 0.15 { j -= 1 }
            while j < s.count, s[j].time - s[i].time <= 0.15 { near.append(s[j].value); j += 1 }
            guard near.count >= 3 else { return s[i] }
            near.sort()
            let local = near[near.count / 2]
            var v = s[i].value
            while v - local > 7 { v -= 12 }
            while local - v > 7 { v += 12 }
            return Sample(time: s[i].time, value: v)
        }
    }

    /// The series value nearest `time` (within `tolerance` seconds), averaged
    /// over its neighbours to steady the jitter. `series` must be time-sorted.
    public static func value(at time: TimeInterval, in series: [Sample], tolerance: TimeInterval = 0.03) -> Float? {
        guard !series.isEmpty else { return nil }
        var lo = 0, hi = series.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if series[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        var sum: Float = 0, n = 0
        for i in max(0, lo - 2) ..< min(series.count, lo + 2) where abs(series[i].time - time) <= tolerance {
            sum += series[i].value
            n += 1
        }
        return n > 0 ? sum / Float(n) : nil
    }

    // MARK: Time alignment

    /// Maps the reference's clock to the user's: straight lines between
    /// anchor points (where each voice starts and stops, or where each word
    /// starts when the take's word timings are known).
    public struct TimeMap: Hashable, Sendable {
        /// (reference time, user time), both increasing.
        public private(set) var anchors: [[TimeInterval]]

        public init(referenceStart: TimeInterval, referenceEnd: TimeInterval, userStart: TimeInterval, userEnd: TimeInterval) {
            anchors = [[referenceStart, userStart], [max(referenceEnd, referenceStart + 0.05), max(userEnd, userStart + 0.05)]]
        }

        /// Anchors in time order; pairs that would run backwards are dropped.
        public init?(pairs: [(reference: TimeInterval, user: TimeInterval)]) {
            var kept: [[TimeInterval]] = []
            for p in pairs.sorted(by: { $0.reference < $1.reference }) {
                if let last = kept.last, p.reference - last[0] < 0.02 || p.user - last[1] < 0.02 { continue }
                kept.append([p.reference, p.user])
            }
            guard kept.count >= 2 else { return nil }
            anchors = kept
        }

        public static let identity = TimeMap(referenceStart: 0, referenceEnd: 1, userStart: 0, userEnd: 1)

        private static func interpolate(_ t: TimeInterval, _ a: [[TimeInterval]], from: Int, to: Int) -> TimeInterval {
            // The segment holding t (the end segments carry on past the ends).
            var i = 0
            while i + 2 < a.count, t > a[i + 1][from] { i += 1 }
            let x0 = a[i][from], x1 = a[i + 1][from], y0 = a[i][to], y1 = a[i + 1][to]
            return x1 > x0 ? y0 + (t - x0) * (y1 - y0) / (x1 - x0) : y0 + (t - x0)
        }

        /// User time for a reference time.
        public func user(_ t: TimeInterval) -> TimeInterval { Self.interpolate(t, anchors, from: 0, to: 1) }
        /// Reference time for a user time.
        public func reference(_ t: TimeInterval) -> TimeInterval { Self.interpolate(t, anchors, from: 1, to: 0) }
    }

    /// Lines up word starts (and the last word's end) when the take's word
    /// timings are known; nil when fewer than two words were heard.
    public static func wordTimeMap(referenceWords: [TimedWord], userTimings: [WordTiming?]) -> TimeMap? {
        guard referenceWords.count == userTimings.count else { return nil }
        var pairs: [(reference: TimeInterval, user: TimeInterval)] = []
        for (w, u) in zip(referenceWords, userTimings) {
            if let u { pairs.append((w.startTime, u.start)) }
        }
        if let w = referenceWords.last, let u = userTimings.last ?? nil { pairs.append((w.endTime, u.end)) }
        return TimeMap(pairs: pairs)
    }

    /// First and last voiced moments.
    public static func voicedSpan(_ points: [PitchPoint]) -> ClosedRange<TimeInterval>? {
        guard let first = points.first(where: \.isVoiced), let last = points.last(where: \.isVoiced) else { return nil }
        return first.time ... max(first.time, last.time)
    }

    /// Stretches the user's voiced span over the reference's (a finished take).
    public static func timeMap(reference: [PitchPoint], user: [PitchPoint]) -> TimeMap {
        guard let r = voicedSpan(reference), let u = voicedSpan(user) else { return .identity }
        return TimeMap(referenceStart: r.lowerBound, referenceEnd: r.upperBound, userStart: u.lowerBound, userEnd: u.upperBound)
    }

    /// Lines up only the starts, same speed (while still recording).
    public static func liveTimeMap(reference: [PitchPoint], user: [PitchPoint]) -> TimeMap {
        guard let r = voicedSpan(reference), let u = voicedSpan(user) else { return .identity }
        return TimeMap(referenceStart: r.lowerBound, referenceEnd: r.lowerBound + 1, userStart: u.lowerBound, userEnd: u.lowerBound + 1)
    }

    // MARK: Melody lane

    /// A syllable-sized stretch of steady voice, drawn as one bar.
    public struct Note: Hashable, Sendable {
        public var start: TimeInterval
        public var end: TimeInterval
        /// Semitones from the speaker's median.
        public var semitones: Float
    }

    /// Splits the voiced runs into bars: a new bar at every gap, at a jump of
    /// more than 2 semitones, and every 0.4 s of a long glide.
    public static func notes(_ points: [PitchPoint], median: Float? = nil, minDuration: TimeInterval = 0.05) -> [Note] {
        let series = semitoneSeries(points, median: median)
        var notes: [Note] = []
        var run: [Sample] = []
        func flush() {
            defer { run = [] }
            guard let f = run.first, let l = run.last, l.time - f.time + 0.01 >= minDuration else { return }
            let sorted = run.map(\.value).sorted()
            notes.append(Note(start: f.time, end: l.time + 0.01, semitones: sorted[sorted.count / 2]))
        }
        for s in series {
            if let last = run.last {
                let recent = run.suffix(5).map(\.value)
                let mean = recent.reduce(0, +) / Float(recent.count)
                let gap = s.time - last.time > 0.04
                let jump = run.count >= 5 && abs(s.value - mean) > 2
                let long = s.time - run[0].time > 0.4
                if gap || jump || long { flush() }
            }
            run.append(s)
        }
        flush()
        return notes
    }

    // MARK: Word arrows

    public enum Direction: String, Sendable, Hashable {
        case rising, falling, flat
        public var arrow: String {
            switch self {
            case .rising: "↗"
            case .falling: "↘"
            case .flat: "→"
            }
        }
    }

    /// Rising, falling or flat across `range` (least-squares slope × length);
    /// nil when there's too little voice to tell.
    public static func direction(_ series: [Sample], in range: ClosedRange<TimeInterval>) -> Direction? {
        let pts = series.filter { range.contains($0.time) }
        guard pts.count >= 4, let first = pts.first, let last = pts.last, last.time - first.time >= 0.04 else { return nil }
        let n = Double(pts.count)
        let mt = pts.reduce(0) { $0 + $1.time } / n
        let mv = pts.reduce(0) { $0 + Double($1.value) } / n
        var num = 0.0, den = 0.0
        for p in pts {
            num += (p.time - mt) * (Double(p.value) - mv)
            den += (p.time - mt) * (p.time - mt)
        }
        guard den > 0 else { return nil }
        let change = Float(num / den * (last.time - first.time))
        if change > directionThreshold { return .rising }
        if change < -directionThreshold { return .falling }
        return .flat
    }

    /// The direction of each word, from its time range.
    public static func wordDirections(_ points: [PitchPoint], ranges: [ClosedRange<TimeInterval>?]) -> [Direction?] {
        let series = semitoneSeries(points)
        return ranges.map { $0.flatMap { direction(series, in: $0) } }
    }

    // MARK: Shape

    /// Each point placed in the speaker's own range: 0 = low (10th
    /// percentile), 1 = high (90th). Compares rise and fall, not key.
    public static func normalized(_ points: [PitchPoint]) -> [Sample] {
        let series = semitoneSeries(points)
        guard series.count >= 5 else { return [] }
        let sorted = series.map(\.value).sorted()
        let lo = sorted[sorted.count / 10], hi = sorted[sorted.count * 9 / 10]
        let span = max(hi - lo, 2)  // a nearly flat voice isn't stretched into wild swings
        let mid = (hi + lo) / 2
        return series.map { Sample(time: $0.time, value: 0.5 + ($0.value - mid) / span) }
    }

    // MARK: Difference

    /// The user's pitch minus the reference's at the same moment (each from
    /// its own median), on the reference's clock.
    public static func difference(reference: [PitchPoint], user: [PitchPoint], map: TimeMap) -> [Sample] {
        let ref = semitoneSeries(reference)
        let raw = semitoneSeries(user).compactMap { u -> Sample? in
            let t = map.reference(u.time)
            guard let r = value(at: t, in: ref, tolerance: 0.04) else { return nil }
            return Sample(time: t, value: foldOctave(u.value - r))
        }
        return medianSmoothed(raw)
    }

    /// Speech almost never moves a whole octave; a jump of one is the
    /// tracker locking onto a harmonic, so it's folded back.
    public static func foldOctave(_ d: Float) -> Float {
        if d > 7 { return d - 12 }
        if d < -7 { return d + 12 }
        return d
    }

    /// 5-point running median (within unbroken stretches) to steady the jitter.
    static func medianSmoothed(_ s: [Sample]) -> [Sample] {
        guard s.count >= 5 else { return s }
        return s.indices.map { i in
            let window = s[max(0, i - 2) ... min(s.count - 1, i + 2)].filter { abs($0.time - s[i].time) <= 0.05 }
            let v = window.map(\.value).sorted()
            return Sample(time: s[i].time, value: v[v.count / 2])
        }
    }

    /// Share of the compared moments inside the match band, and the average
    /// signed difference (semitones). Nil when nothing overlaps.
    public static func summary(of difference: [Sample]) -> (inBand: Double, meanOffset: Float)? {
        guard !difference.isEmpty else { return nil }
        let inBand = difference.filter { abs($0.value) <= matchBand }.count
        let mean = difference.reduce(0) { $0 + $1.value } / Float(difference.count)
        return (Double(inBand) / Double(difference.count), mean)
    }

    // MARK: Fix loop

    /// 0…1: how alike two short contours rise and fall. Both are stretched
    /// over their own voiced span and compared in semitones from their own
    /// median; 1 = identical, 0 = 4+ semitones apart on average. Nil when
    /// either has too little voice to judge.
    public static func shapeSimilarity(reference: [PitchPoint], user: [PitchPoint], positions: Int = 24) -> Double? {
        func resampled(_ points: [PitchPoint]) -> [Float?]? {
            let s = semitoneSeries(points)
            guard s.count >= 6, let first = s.first, let last = s.last, last.time - first.time >= 0.08 else { return nil }
            let span = last.time - first.time
            return (0 ..< positions).map { i in
                value(at: first.time + span * Double(i) / Double(positions - 1), in: s, tolerance: max(0.03, span * 0.05))
            }
        }
        guard let r = resampled(reference), let u = resampled(user) else { return nil }
        var total: Float = 0, n = 0
        for (a, b) in zip(r, u) {
            if let a, let b {
                total += abs(foldOctave(a - b))
                n += 1
            }
        }
        guard n >= positions / 3 else { return nil }
        return Double(max(0, 1 - (total / Float(n)) / 4))
    }
}
