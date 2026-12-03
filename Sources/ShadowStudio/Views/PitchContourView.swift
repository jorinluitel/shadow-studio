import StudioCore
import SwiftUI

/// The six ways to look at pitch. The choice is remembered.
enum PitchViewMode: String, CaseIterable, Identifiable {
    case melody, words, difference, shape, needle, overlay

    var id: String { rawValue }

    var label: String {
        switch self {
        case .melody: "Melody lane"
        case .words: "Word arrows"
        case .difference: "Difference line"
        case .shape: "Shape"
        case .needle: "Live needle"
        case .overlay: "Overlay"
        }
    }

    var symbol: String {
        switch self {
        case .melody: "music.note.list"
        case .words: "arrow.up.right"
        case .difference: "plusminus"
        case .shape: "point.topleft.down.to.point.bottomright.curvepath"
        case .needle: "gauge.with.needle"
        case .overlay: "waveform.path.ecg"
        }
    }

    var explanation: String {
        switch self {
        case .melody: "Bars are the reference's syllables, high or low in its voice. Your voice is the green dot; a bar turns green when you hit it, orange when you're off."
        case .words: "Whether each word goes up ↗, down ↘ or stays level →: the reference on top, you underneath (green when the same)."
        case .difference: "How far your pitch is from the reference at each moment. Inside the green band is a match; above it you're higher than the reference, below it lower."
        case .shape: "Both voices squeezed into their own range, so only the rise and fall is compared: a deep voice shadowing a high one isn't wrong."
        case .needle: "A tuner: while you speak, the needle shows whether you're above or below the reference right now."
        case .overlay: "Both pitch lines on one chart, each in semitones from its own middle."
        }
    }
}

/// Everything the pitch card draws.
struct PitchViewData {
    var reference: [PitchPoint]
    /// The reference's words with their times (for word arrows).
    var referenceWords: [TimedWord]
    var referenceDuration: TimeInterval
    /// "Reference" or "Mac voice".
    var referenceLabel: String
    var user: [PitchPoint]
    /// Where each script word was heard in the take, when known.
    var userWordTimings: [WordTiming?]?
    var userDuration: TimeInterval?
    var isLive: Bool
    var userLabel: String
    /// Playhead, seconds.
    var cursor: TimeInterval?
    /// The playhead is on the take's clock (playing your take, recording).
    var cursorIsUserTime: Bool
    /// Word arrows compare with the reference (off in script projects).
    var compareWords: Bool
    var emptyText: String
    /// Your pitch is already on the reference's clock (song projects), so
    /// nothing needs lining up.
    var sameClock = false
}

/// Keys for the pitch choices shared by the cards and Settings ▸ Practice.
enum PitchPrefs {
    static let speechView = "pitchViewMode"
    static let songView = "songPitchViewMode"
    static let needleWhileRecording = "pitchNeedleWhileRecording"
}

/// The pitch card with its view switcher.
struct PitchCard: View {
    let data: PitchViewData
    @AppStorage(PitchPrefs.speechView) private var modeRaw = PitchViewMode.melody.rawValue
    @AppStorage(PitchPrefs.needleWhileRecording) private var needleWhileRecording = false

    /// The chosen view, or the needle while you record if Settings asks for it.
    private var mode: PitchViewMode {
        if data.isLive && needleWhileRecording { return .needle }
        return PitchViewMode(rawValue: modeRaw) ?? .melody
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Label("Pitch", systemImage: "waveform.path.ecg")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.emerald)
                Picker("View", selection: $modeRaw) {
                    ForEach(PitchViewMode.allCases) { m in
                        Label(m.label, systemImage: m.symbol).tag(m.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .help(mode.explanation)
                Spacer()
                legend
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if data.reference.isEmpty && data.user.isEmpty {
                Text(data.emptyText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                content
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var legend: some View {
        let you = data.isLive ? "You (live)" : data.userLabel
        switch mode {
        case .melody:
            if !data.reference.isEmpty { LegendBar(color: .blue.opacity(0.35), label: data.referenceLabel) }
            LegendDotView(color: .emerald, label: you)
        case .words:
            Text(data.compareWords ? "top: \(data.referenceLabel.lowercased()) · bottom: \(you.lowercased())" : "your intonation per word")
        case .difference:
            LegendBar(color: .green.opacity(0.25), label: "match band (±\(Int(PitchAnalysis.matchBand)) semitones)")
        case .shape, .overlay:
            if !data.reference.isEmpty { LegendLine(color: .blue.opacity(0.55), width: 5, label: data.referenceLabel) }
            LegendLine(color: .emerald, width: 2.5, label: you)
        case .needle:
            Text("now vs \(data.referenceLabel.lowercased()) at this moment")
        }
    }

    @ViewBuilder
    private var content: some View {
        PitchModeView(data: data, mode: mode)
    }
}

/// One pitch view of `data`; shared by the speech and song cards.
struct PitchModeView: View {
    let data: PitchViewData
    let mode: PitchViewMode

    var body: some View { content }

    private var map: PitchAnalysis.TimeMap {
        guard !data.sameClock, !data.reference.isEmpty, !data.user.isEmpty else { return .identity }
        if data.isLive { return PitchAnalysis.liveTimeMap(reference: data.reference, user: data.user) }
        // Word by word when the take's word timings are known.
        if let t = data.userWordTimings, let m = PitchAnalysis.wordTimeMap(referenceWords: data.referenceWords, userTimings: t) { return m }
        return PitchAnalysis.timeMap(reference: data.reference, user: data.user)
    }

    /// The playhead on the reference's clock.
    private var referenceCursor: TimeInterval? {
        data.cursor.map { data.cursorIsUserTime ? map.reference($0) : $0 }
    }

    /// Seconds across the width: the reference's length (your take is
    /// lined up with it), or your take's when there's no reference yet.
    private var span: TimeInterval {
        let base = data.reference.isEmpty ? (data.userDuration ?? data.referenceDuration) : data.referenceDuration
        return max(base, data.isLive ? 0 : min(referenceCursor ?? 0, base * 1.5), 0.5)
    }

    @ViewBuilder
    private var content: some View {
        let needsReference = mode != .overlay && mode != .words && mode != .melody && mode != .shape
        if needsReference && data.reference.isEmpty {
            Text(data.referenceLabel == "Mac voice" ? "Working out the Mac voice's pitch…" : "Working out the pitch…")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            switch mode {
            case .melody:
                MelodyLane(data: data, map: map, span: span, cursor: referenceCursor).frame(height: 120)
            case .words:
                WordArrows(data: data, map: map)
            case .difference:
                DifferenceView(data: data, map: map, span: span, cursor: referenceCursor)
            case .shape:
                ShapeCanvas(data: data, map: map, span: span, cursor: referenceCursor).frame(height: 120)
            case .needle:
                NeedleView(data: data, map: map, referenceCursor: referenceCursor)
            case .overlay:
                PitchCanvas(
                    reference: data.reference, user: data.user,
                    span: max(data.referenceDuration, data.userDuration ?? 0, data.cursor ?? 0, 0.5),
                    cursor: data.cursor
                )
                .frame(height: 120)
            }
        }
    }
}

// MARK: - Melody lane

/// Reference syllables as bars; your voice as a dot that turns them green.
private struct MelodyLane: View {
    let data: PitchViewData
    let map: PitchAnalysis.TimeMap
    let span: TimeInterval
    let cursor: TimeInterval?

    var body: some View {
        let notes = PitchAnalysis.notes(data.reference)
        let user = PitchAnalysis.semitoneSeries(data.user).map { PitchAnalysis.Sample(time: map.reference($0.time), value: $0.value) }
        let range = min(12, max(6, (notes.map { abs($0.semitones) }.max() ?? 0) + 2))
        // How far along your voice is: the newest sound while recording,
        // the playhead while your take plays, all of it otherwise.
        let upTo: TimeInterval = data.isLive ? (user.last?.time ?? 0) : (data.cursorIsUserTime ? (cursor ?? .infinity) : .infinity)
        let dot: Float? = {
            if data.isLive { return user.suffix(3).map(\.value).average }
            if data.cursorIsUserTime, let c = cursor { return PitchAnalysis.value(at: c, in: user, tolerance: 0.05) }
            return nil
        }()

        Canvas { context, size in
            func y(_ st: Float) -> CGFloat {
                size.height / 2 - CGFloat(min(range, max(-range, st)) / range) * (size.height / 2 - 6)
            }
            func x(_ t: TimeInterval) -> CGFloat { CGFloat(t / span) * size.width }

            var mid = Path()
            mid.move(to: CGPoint(x: 0, y: y(0)))
            mid.addLine(to: CGPoint(x: size.width, y: y(0)))
            context.stroke(mid, with: .color(.secondary.opacity(0.2)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))

            for note in notes {
                let hits = user.filter { $0.time >= note.start - 0.03 && $0.time <= note.end + 0.03 && $0.time <= upTo }
                let color: Color
                if hits.isEmpty {
                    color = .blue.opacity(0.3)
                } else {
                    let off = hits.map { abs(PitchAnalysis.foldOctave($0.value - note.semitones)) }.sorted()[hits.count / 2]
                    color = off <= PitchAnalysis.matchBand ? .green.opacity(0.8) : .orange.opacity(0.75)
                }
                let rect = CGRect(x: x(note.start), y: y(note.semitones) - 4, width: max(4, x(note.end) - x(note.start)), height: 8)
                context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(color))
            }
            // Your voice so far: a faint trail…
            for s in user where s.time <= upTo {
                context.fill(Path(ellipseIn: CGRect(x: x(s.time) - 1.5, y: y(s.value) - 1.5, width: 3, height: 3)), with: .color(.emerald.opacity(0.35)))
            }
            // …and the dot where it is now.
            if let dot {
                let t = data.isLive ? (user.last?.time ?? 0) : (cursor ?? 0)
                let rect = CGRect(x: x(t) - 6, y: y(dot) - 6, width: 12, height: 12)
                context.fill(Path(ellipseIn: rect), with: .color(.emerald))
                context.stroke(Path(ellipseIn: rect), with: .color(.white), lineWidth: 2)
            }
            if let cursor, !data.isLive {
                context.fill(Path(CGRect(x: x(cursor) - 1, y: 0, width: 2, height: size.height)), with: .color(.primary.opacity(0.5)))
            }
        }
        .overlay(alignment: .topLeading) { Text("high").font(.caption2).foregroundStyle(.tertiary).padding(2) }
        .overlay(alignment: .bottomLeading) { Text("low").font(.caption2).foregroundStyle(.tertiary).padding(2) }
        .accessibilityLabel("Melody lane")
    }
}

// MARK: - Word arrows

/// ↗ ↘ → per word: the reference on top, you underneath.
private struct WordArrows: View {
    let data: PitchViewData
    let map: PitchAnalysis.TimeMap

    var body: some View {
        let words = data.referenceWords
        let refRanges = words.map { Optional($0.startTime ... max($0.startTime, $0.endTime)) }
        let ref = data.compareWords ? PitchAnalysis.wordDirections(data.reference, ranges: refRanges) : []
        let userRanges: [ClosedRange<TimeInterval>?] = {
            if let t = data.userWordTimings, t.count == words.count, !data.isLive {
                return t.map { $0.map { $0.start ... max($0.start, $0.end) } }
            }
            let heardUntil = data.user.last(where: \.isVoiced)?.time ?? 0
            return refRanges.map { r in
                guard let r else { return nil }
                let lo = map.user(r.lowerBound), hi = map.user(r.upperBound)
                return data.isLive && hi > heardUntil ? nil : lo ... max(lo, hi)
            }
        }()
        let you = PitchAnalysis.wordDirections(data.user, ranges: userRanges)
        let compared = zip(ref, you).filter { $0 != nil && $1 != nil }
        let same = compared.filter { $0 == $1 }.count

        VStack(alignment: .leading, spacing: 8) {
            if words.isEmpty {
                Text("No word timings yet.").font(.callout).foregroundStyle(.secondary)
            }
            FlowLayout(spacing: 10, lineSpacing: 10) {
                ForEach(Array(words.enumerated()), id: \.offset) { i, word in
                    let r = ref.indices.contains(i) ? ref[i] : nil
                    let u = you.indices.contains(i) ? you[i] : nil
                    VStack(spacing: 2) {
                        Text(word.word)
                            .font(.system(size: 15, weight: .medium, design: .rounded))
                        if data.compareWords {
                            Text(r?.arrow ?? "·")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.blue.opacity(r == nil ? 0.3 : 0.8))
                        }
                        if !data.user.isEmpty || data.isLive {
                            Text(u?.arrow ?? "·")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(color(ref: r, you: u))
                        }
                    }
                    .help(tooltip(word.word, ref: r, you: u))
                }
            }
            if data.compareWords, !compared.isEmpty {
                Text("\(same) of \(compared.count) words move the same way as the \(data.referenceLabel.lowercased()).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
    }

    private func color(ref: PitchAnalysis.Direction?, you: PitchAnalysis.Direction?) -> Color {
        guard let you else { return .secondary.opacity(0.4) }
        guard data.compareWords, let ref else { return .emerald }
        return ref == you ? .green : .orange
    }

    private func tooltip(_ word: String, ref: PitchAnalysis.Direction?, you: PitchAnalysis.Direction?) -> String {
        let r = ref.map { "\(data.referenceLabel): \($0.rawValue)" } ?? "\(data.referenceLabel): no clear pitch"
        let u = you.map { "You: \($0.rawValue)" } ?? "You: no clear pitch"
        return data.compareWords ? "“\(word)” · \(r) · \(u)" : "“\(word)” · \(u)"
    }
}

// MARK: - Difference line

private struct DifferenceView: View {
    let data: PitchViewData
    let map: PitchAnalysis.TimeMap
    let span: TimeInterval
    let cursor: TimeInterval?

    var body: some View {
        let diff = PitchAnalysis.difference(reference: data.reference, user: data.user, map: map)
        VStack(alignment: .leading, spacing: 6) {
            DifferenceCanvas(diff: diff, span: span, cursor: cursor, showCursor: !data.isLive).frame(height: 120)
            if let s = PitchAnalysis.summary(of: diff) {
                Text(summaryText(s))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !data.user.isEmpty {
                Text("Your take and the \(data.referenceLabel.lowercased()) don't overlap enough to compare yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func summaryText(_ s: (inBand: Double, meanOffset: Float)) -> String {
        let band = "In the match band \(Int((s.inBand * 100).rounded()))% of the time"
        let off = abs(s.meanOffset)
        guard off >= 0.5 else { return band + " · on average right on" }
        return band + String(format: " · on average %.1f semitones %@", off, s.meanOffset > 0 ? "higher" : "lower")
    }
}

private struct DifferenceCanvas: View {
    let diff: [PitchAnalysis.Sample]
    let span: TimeInterval
    let cursor: TimeInterval?
    let showCursor: Bool
    private let range: Float = 8

    var body: some View {
        Canvas { context, size in
            func y(_ st: Float) -> CGFloat {
                size.height / 2 - CGFloat(min(range, max(-range, st)) / range) * (size.height / 2 - 4)
            }
            func x(_ t: TimeInterval) -> CGFloat { CGFloat(t / span) * size.width }
            let band = PitchAnalysis.matchBand
            context.fill(Path(CGRect(x: 0, y: y(band), width: size.width, height: y(-band) - y(band))), with: .color(.green.opacity(0.12)))
            var mid = Path()
            mid.move(to: CGPoint(x: 0, y: y(0)))
            mid.addLine(to: CGPoint(x: size.width, y: y(0)))
            context.stroke(mid, with: .color(.green.opacity(0.35)), lineWidth: 1)

            for (a, b) in zip(diff, diff.dropFirst()) where b.time - a.time <= 0.05 {
                var p = Path()
                p.move(to: CGPoint(x: x(a.time), y: y(a.value)))
                p.addLine(to: CGPoint(x: x(b.time), y: y(b.value)))
                let inside = abs(a.value) <= band && abs(b.value) <= band
                context.stroke(p, with: .color(inside ? .green : .orange), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
            if showCursor, let cursor {
                context.fill(Path(CGRect(x: x(cursor) - 1, y: 0, width: 2, height: size.height)), with: .color(.primary.opacity(0.5)))
            }
        }
        .overlay(alignment: .topLeading) { Text("too high").font(.caption2).foregroundStyle(.tertiary).padding(2) }
        .overlay(alignment: .leading) { Text("match").font(.caption2).foregroundStyle(.green.opacity(0.8)).padding(2) }
        .overlay(alignment: .bottomLeading) { Text("too low").font(.caption2).foregroundStyle(.tertiary).padding(2) }
        .accessibilityLabel("Pitch difference from the reference")
    }
}

// MARK: - Shape

/// Rise and fall within each voice's own range.
private struct ShapeCanvas: View {
    let data: PitchViewData
    let map: PitchAnalysis.TimeMap
    let span: TimeInterval
    let cursor: TimeInterval?

    var body: some View {
        let ref = PitchAnalysis.normalized(data.reference)
        let user = PitchAnalysis.normalized(data.user).map { PitchAnalysis.Sample(time: map.reference($0.time), value: $0.value) }
        Canvas { context, size in
            func y(_ v: Float) -> CGFloat {
                let c = min(1.25, max(-0.25, v))
                return size.height - 4 - CGFloat((c + 0.25) / 1.5) * (size.height - 8)
            }
            func x(_ t: TimeInterval) -> CGFloat { CGFloat(t / span) * size.width }
            for v: Float in [0, 1] {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y(v)))
                p.addLine(to: CGPoint(x: size.width, y: y(v)))
                context.stroke(p, with: .color(.secondary.opacity(0.15)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }
            context.stroke(line(ref, x: x, y: y), with: .color(.blue.opacity(0.45)), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            context.stroke(line(user, x: x, y: y), with: .color(.emerald), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            if let cursor, !data.isLive {
                context.fill(Path(CGRect(x: x(cursor) - 1, y: 0, width: 2, height: size.height)), with: .color(.primary.opacity(0.5)))
            }
        }
        .overlay(alignment: .topLeading) { Text("top of each voice").font(.caption2).foregroundStyle(.tertiary).padding(2) }
        .overlay(alignment: .bottomLeading) { Text("bottom of each voice").font(.caption2).foregroundStyle(.tertiary).padding(2) }
        .accessibilityLabel("Pitch shape")
    }

    private func line(_ s: [PitchAnalysis.Sample], x: (TimeInterval) -> CGFloat, y: (Float) -> CGFloat) -> Path {
        var path = Path()
        var last: PitchAnalysis.Sample?
        for p in s {
            let pt = CGPoint(x: x(p.time), y: y(p.value))
            if let l = last, p.time - l.time <= 0.05 { path.addLine(to: pt) } else {
                path.move(to: pt)
                path.addLine(to: CGPoint(x: pt.x + 0.5, y: pt.y))
            }
            last = p
        }
        return path
    }
}

// MARK: - Live needle

/// A tuner: your pitch now against the reference at the same moment.
private struct NeedleView: View {
    let data: PitchViewData
    let map: PitchAnalysis.TimeMap
    let referenceCursor: TimeInterval?
    private let range: Float = 8

    var body: some View {
        let reading = self.reading
        HStack(spacing: 24) {
            Canvas { context, size in
                let centre = CGPoint(x: size.width / 2, y: size.height - 8)
                let radius = min(size.width / 2, size.height) - 12
                // 0 = straight up; the full scale sweeps 70° either side.
                func angle(_ st: Float) -> Angle { .degrees(-90 + Double(min(range, max(-range, st)) / range) * 70) }
                func point(_ st: Float, _ r: CGFloat) -> CGPoint {
                    let a = angle(st).radians
                    return CGPoint(x: centre.x + r * CGFloat(cos(a)), y: centre.y + r * CGFloat(sin(a)))
                }
                func arc(_ from: Float, _ to: Float) -> Path {
                    var p = Path()
                    p.addArc(center: centre, radius: radius, startAngle: angle(from), endAngle: angle(to), clockwise: false)
                    return p
                }
                context.stroke(arc(-range, range), with: .color(.secondary.opacity(0.25)), lineWidth: 10)
                context.stroke(arc(-PitchAnalysis.matchBand, PitchAnalysis.matchBand), with: .color(.green.opacity(0.6)), lineWidth: 10)
                for st in stride(from: -range, through: range, by: 2) {
                    var tick = Path()
                    tick.move(to: point(st, radius + 8))
                    tick.addLine(to: point(st, radius + 13))
                    context.stroke(tick, with: .color(.secondary.opacity(0.5)), lineWidth: 1)
                }
                if let value = reading?.value {
                    var needle = Path()
                    needle.move(to: centre)
                    needle.addLine(to: point(value, radius - 2))
                    context.stroke(needle, with: .color(reading?.good == true ? .green : .orange), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
                context.fill(Path(ellipseIn: CGRect(x: centre.x - 5, y: centre.y - 5, width: 10, height: 10)), with: .color(.primary.opacity(0.7)))
            }
            .frame(width: 220, height: 120)
            .overlay(alignment: .bottomLeading) { Text("lower").font(.caption2).foregroundStyle(.tertiary) }
            .overlay(alignment: .bottomTrailing) { Text("higher").font(.caption2).foregroundStyle(.tertiary) }

            VStack(alignment: .leading, spacing: 6) {
                if let reading, let value = reading.value {
                    Text(reading.inBand.map { $0 >= 0.6 ? "Mostly on pitch" : "Often off pitch" } ?? verdict(value))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(reading.good ? .green : .orange)
                    Text(String(format: "%+.1f semitones · %@", value, reading.caption))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(data.user.isEmpty ? "Record to see the needle move." : "Speak, or play your take, to move the needle.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 120)
        .accessibilityLabel("Pitch needle")
    }

    private struct Reading {
        var value: Float?
        var caption: String
        /// Share of the take in the band (the after-take summary only).
        var inBand: Double? = nil
        var good: Bool {
            if let inBand { return inBand >= 0.6 }
            return abs(value ?? 99) <= PitchAnalysis.matchBand
        }
    }

    private var reading: Reading? {
        let user = PitchAnalysis.semitoneSeries(data.user)
        let ref = PitchAnalysis.semitoneSeries(data.reference)
        guard !ref.isEmpty, !user.isEmpty else { return nil }
        if data.isLive {
            guard let last = user.last, data.user.last.map({ $0.time - last.time <= 0.25 }) ?? false else {
                return Reading(value: nil, caption: "")
            }
            let now = user.suffix(3).map(\.value).average ?? last.value
            guard let r = PitchAnalysis.value(at: map.reference(last.time), in: ref, tolerance: 0.06) else { return Reading(value: nil, caption: "") }
            return Reading(value: now - r, caption: "right now")
        }
        if data.cursorIsUserTime, let c = data.cursor {
            guard let u = PitchAnalysis.value(at: c, in: user, tolerance: 0.05),
                  let r = PitchAnalysis.value(at: map.reference(c), in: ref, tolerance: 0.06) else { return Reading(value: nil, caption: "") }
            return Reading(value: u - r, caption: "at the playhead")
        }
        let diff = PitchAnalysis.difference(reference: data.reference, user: data.user, map: map)
        guard let s = PitchAnalysis.summary(of: diff) else { return nil }
        return Reading(value: s.meanOffset, caption: "average over the take, \(Int((s.inBand * 100).rounded()))% of it in the band", inBand: s.inBand)
    }

    private func verdict(_ v: Float) -> String {
        if abs(v) <= PitchAnalysis.matchBand { return "On pitch" }
        if abs(v) <= 4 { return v > 0 ? "A bit high" : "A bit low" }
        return v > 0 ? "Too high" : "Too low"
    }
}

// MARK: - Overlay (the original chart)

struct PitchCanvas: View {
    let reference: [PitchPoint]
    let user: [PitchPoint]
    /// Seconds shown across the width.
    let span: TimeInterval
    let cursor: TimeInterval?

    /// ±12 semitones (one octave each way).
    private let range: Float = 12

    var body: some View {
        let refMedian = PitchTrackerService.medianHz(reference)
        let userMedian = PitchTrackerService.medianHz(user)
        Canvas { context, size in
            func y(_ st: Float) -> CGFloat {
                let clamped = min(range, max(-range, st))
                return size.height / 2 - CGFloat(clamped / range) * (size.height / 2 - 4)
            }
            func x(_ t: TimeInterval) -> CGFloat { CGFloat(t / span) * size.width }

            // Grid: median line and ±1 octave.
            for (st, alpha) in [(Float(0), 0.25), (12, 0.1), (-12, 0.1), (7, 0.06), (-7, 0.06)] {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y(st)))
                p.addLine(to: CGPoint(x: size.width, y: y(st)))
                context.stroke(p, with: .color(.secondary.opacity(alpha)), style: StrokeStyle(lineWidth: 1, dash: st == 0 ? [] : [3, 4]))
            }

            if let refMedian {
                context.stroke(
                    contour(reference, median: refMedian, x: x, y: y),
                    with: .color(.blue.opacity(0.45)),
                    style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
                )
            }
            if let userMedian {
                context.stroke(
                    contour(user, median: userMedian, x: x, y: y),
                    with: .color(.emerald),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                )
            }
            if let cursor {
                context.fill(
                    Path(CGRect(x: x(cursor) - 1, y: 0, width: 2, height: size.height)),
                    with: .color(.primary.opacity(0.6))
                )
            }
        }
        .overlay(alignment: .topLeading) {
            Text("+1 oct").font(.caption2).foregroundStyle(.tertiary).padding(2)
        }
        .overlay(alignment: .bottomLeading) {
            Text("−1 oct").font(.caption2).foregroundStyle(.tertiary).padding(2)
        }
        .accessibilityLabel("Pitch contour")
    }

    /// Voiced runs joined; gaps longer than 40 ms break the line.
    private func contour(_ points: [PitchPoint], median: Float, x: (TimeInterval) -> CGFloat, y: (Float) -> CGFloat) -> Path {
        var path = Path()
        var last: PitchPoint?
        for p in points {
            guard let st = PitchTrackerService.semitones(p.frequencyHz, relativeTo: median) else { continue }
            let pt = CGPoint(x: x(p.time), y: y(st))
            if let l = last, p.time - l.time <= 0.04 {
                path.addLine(to: pt)
            } else {
                path.move(to: pt)
                path.addLine(to: CGPoint(x: pt.x + 0.5, y: pt.y))  // a lone point still shows
            }
            last = p
        }
        return path
    }
}

// MARK: - Legend pieces

private struct LegendLine: View {
    let color: Color
    let width: CGFloat
    let label: String
    var body: some View {
        HStack(spacing: 5) {
            Capsule().fill(color).frame(width: 16, height: width)
            Text(label)
        }
    }
}

private struct LegendBar: View {
    let color: Color
    let label: String
    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 16, height: 7)
            Text(label)
        }
    }
}

private struct LegendDotView: View {
    let color: Color
    let label: String
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
        }
    }
}

private extension Array where Element == Float {
    var average: Float? { isEmpty ? nil : reduce(0, +) / Float(count) }
}

extension Color {
    static let emerald = Color(red: 0.06, green: 0.73, blue: 0.51)
}
