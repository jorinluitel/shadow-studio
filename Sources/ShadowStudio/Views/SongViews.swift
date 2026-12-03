import StudioCore
import SwiftUI

// MARK: - Melody with note names

/// What the song melody card shows. Times are seconds into the phrase.
struct SongMelodyData {
    var reference: [PitchPoint]
    /// Your pitch, already moved onto the phrase's clock.
    var user: [PitchPoint]
    var keyShift: Int
    var duration: TimeInterval
    var cursor: TimeInterval?
    var isLive: Bool
    /// Your voice is shown up to the cursor (playing your take back).
    var cursorIsUser: Bool
    var evaluation: SingingEvaluation?
    var isChecking: Bool
    var userLabel: String
}

/// The ways to look at a song phrase's pitch. Word arrows and Shape are
/// left out: they follow speech, not notes.
enum SongPitchView: String, CaseIterable, Identifiable {
    case pianoRoll, difference, needle, overlay

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pianoRoll: "Piano roll"
        case .difference: "Difference line"
        case .needle: "Live needle"
        case .overlay: "Overlay"
        }
    }

    var symbol: String {
        switch self {
        case .pianoRoll: "pianokeys"
        case .difference: PitchViewMode.difference.symbol
        case .needle: PitchViewMode.needle.symbol
        case .overlay: PitchViewMode.overlay.symbol
        }
    }

    var explanation: String {
        switch self {
        case .pianoRoll: "The singer's notes as named bars, with your voice over them. A bar turns green when you're on the note, orange when close, red when off."
        case .difference: "How far you are from the singer at each moment, each voice measured from its own middle, so another octave or key isn't counted as wrong."
        case .needle: "A tuner: while you sing, the needle shows whether you're above or below the singer right now."
        case .overlay: "Your pitch line and the singer's on one chart, each in semitones from its own middle."
        }
    }

    /// The matching speech view, for the shared drawing code.
    var pitchMode: PitchViewMode? {
        switch self {
        case .pianoRoll: nil
        case .difference: .difference
        case .needle: .needle
        case .overlay: .overlay
        }
    }
}

/// The singer's notes as named bars on a piano-roll, your voice over them,
/// and a tuner while you sing. Other views are a menu away.
struct SongMelodyCard: View {
    let data: SongMelodyData
    @AppStorage(PitchPrefs.songView) private var viewRaw = SongPitchView.pianoRoll.rawValue
    @AppStorage(PitchPrefs.needleWhileRecording) private var needleWhileRecording = false

    /// The chosen view, or the needle while you sing if Settings asks for it.
    private var shown: SongPitchView {
        if data.isLive && needleWhileRecording { return .needle }
        return SongPitchView(rawValue: viewRaw) ?? .pianoRoll
    }

    var body: some View {
        let segments = MusicNote.segments(data.reference, keyShift: data.keyShift)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Label("Melody", systemImage: "pianokeys")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.emerald)
                if data.keyShift != 0 {
                    Text(data.keyShift > 0 ? "+\(data.keyShift) key" : "\(data.keyShift) key")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.purple.opacity(0.15), in: Capsule())
                        .foregroundStyle(.purple)
                        .help("The key you're practising in, against the original")
                }
                Picker("View", selection: $viewRaw) {
                    ForEach(SongPitchView.allCases) { v in
                        Label(v.label, systemImage: v.symbol).tag(v.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .font(.caption)
                .help(shown.explanation)
                Spacer()
                summary
            }
            if segments.isEmpty {
                Text("Working out the melody…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else if let mode = shown.pitchMode {
                PitchModeView(data: pitchData, mode: mode)
                    .frame(minHeight: 150)
            } else {
                PianoRoll(data: data, segments: segments)
                    .frame(height: 190)
                    .overlay(alignment: .topTrailing) {
                        if data.isLive || data.cursorIsUser {
                            Tuner(data: data, segments: segments)
                                .padding(6)
                        }
                    }
            }
            legend
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var summary: some View {
        if data.isChecking {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking your take…").font(.callout).foregroundStyle(.secondary)
            }
        } else if let e = data.evaluation, !data.isLive {
            HStack(spacing: 10) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(detail(e)).font(.caption).foregroundStyle(.secondary)
                    if e.keyShift != data.keyShift {
                        Text("Scored in the \(e.keyShift == 0 ? "original key" : "key \(e.keyShift > 0 ? "+" : "")\(e.keyShift)")")
                            .font(.caption2).foregroundStyle(.orange)
                    }
                }
                let status = PhraseStatus(singing: e.overall)
                Text(String(format: "%.0f%%", e.overall))
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(status == .good ? .green : status == .check ? .orange : .red)
                    .help("Mostly pitch (within a quarter tone counts in full, any octave), partly timing")
            }
        }
    }

    private func detail(_ e: SingingEvaluation) -> String {
        var parts = ["pitch \(Int(e.pitchAccuracy.rounded()))%"]
        if let c = SingingScorer.describe(cents: e.centsBias) { parts.append(c) }
        if let t = SingingScorer.describe(timing: e.timingOffset) { parts.append(t) }
        if e.coverage < 85 { parts.append("sang \(Int(e.coverage.rounded()))% of it") }
        return parts.joined(separator: " · ")
    }

    /// The phrase in the shape the shared pitch views take. Your voice is
    /// already on the phrase's clock.
    private var pitchData: PitchViewData {
        PitchViewData(
            reference: data.reference, referenceWords: [], referenceDuration: data.duration,
            referenceLabel: "Singer", user: data.user, userWordTimings: nil,
            userDuration: data.user.last.map { $0.time + 0.1 },
            isLive: data.isLive, userLabel: data.userLabel,
            cursor: data.cursor, cursorIsUserTime: data.cursorIsUser,
            compareWords: false, emptyText: "Working out the melody…",
            sameClock: true
        )
    }

    @ViewBuilder
    private var legend: some View {
        switch shown {
        case .pianoRoll: pianoLegend
        case .difference:
            HStack(spacing: 12) {
                LegendSwatch(color: .green.opacity(0.25), label: "Match band (±\(Int(PitchAnalysis.matchBand)) semitones)")
                Spacer()
            }
            .font(.caption)
        case .needle:
            Text("Now against the singer at this moment").font(.caption).foregroundStyle(.secondary)
        case .overlay:
            HStack(spacing: 12) {
                LegendSwatch(color: .blue.opacity(0.55), label: "Singer")
                LegendSwatch(color: .emerald, label: data.userLabel, round: true)
                Spacer()
            }
            .font(.caption)
        }
    }

    private var pianoLegend: some View {
        HStack(spacing: 12) {
            LegendSwatch(color: .blue.opacity(0.35), label: "Singer's notes")
            LegendSwatch(color: .green.opacity(0.8), label: "On the note")
            LegendSwatch(color: .orange.opacity(0.8), label: "Close")
            LegendSwatch(color: .red.opacity(0.7), label: "Off")
            LegendSwatch(color: .emerald, label: data.userLabel, round: true)
            Spacer()
            Text("Any octave counts")
                .foregroundStyle(.tertiary)
        }
        .font(.caption)
    }
}

private struct LegendSwatch: View {
    let color: Color
    let label: String
    var round = false
    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: round ? 4 : 2).fill(color).frame(width: round ? 8 : 14, height: 8)
            Text(label).foregroundStyle(.secondary)
        }
    }
}

/// Your pitch folded by octaves to sit by the note you're aiming at.
private func foldedUser(_ data: SongMelodyData, segments: [MusicNote.Segment]) -> [(t: TimeInterval, m: Float)] {
    let fallback = Float(segments.map(\.midi).sorted()[segments.count / 2])
    return data.user.filter(\.isVoiced).map { p in
        var m = MusicNote.midi(p.frequencyHz)
        let target = target(at: p.time, segments) ?? fallback
        while m - target > 6 { m -= 12 }
        while target - m > 6 { m += 12 }
        return (p.time, m)
    }
}

/// The note the singer holds at `t` (or the nearest one within 0.3 s).
private func target(at t: TimeInterval, _ segments: [MusicNote.Segment]) -> Float? {
    if let s = segments.first(where: { t >= $0.start && t <= $0.end }) { return Float(s.midi) }
    let near = segments.min { min(abs($0.start - t), abs($0.end - t)) < min(abs($1.start - t), abs($1.end - t)) }
    guard let n = near, min(abs(n.start - t), abs(n.end - t)) < 0.3 else { return nil }
    return Float(n.midi)
}

private struct PianoRoll: View {
    let data: SongMelodyData
    let segments: [MusicNote.Segment]

    var body: some View {
        let user = foldedUser(data, segments: segments)
        let lo = (segments.map(\.midi).min() ?? 60) - 2
        let hi = max((segments.map(\.midi).max() ?? 60) + 2, lo + 9)
        let upTo: TimeInterval = data.isLive ? (data.user.last?.time ?? 0) : (data.cursorIsUser ? (data.cursor ?? .infinity) : .infinity)
        let span = max(data.duration, (user.last?.t ?? 0) + 0.1, 0.5)
        Canvas { context, size in
            let labelWidth: CGFloat = 34
            let rows = CGFloat(hi - lo + 1)
            let rowH = size.height / rows
            func y(_ m: Float) -> CGFloat { size.height - (CGFloat(m - Float(lo)) + 0.5) * rowH }
            func x(_ t: TimeInterval) -> CGFloat { labelWidth + CGFloat(max(0, t) / span) * (size.width - labelWidth) }
            let showAll = hi - lo <= 14

            // Rows: sharps and flats shaded like black keys, names down the side.
            for m in lo ... hi {
                let black = [1, 3, 6, 8, 10].contains(((m % 12) + 12) % 12)
                let rect = CGRect(x: labelWidth, y: y(Float(m)) - rowH / 2, width: size.width - labelWidth, height: rowH)
                if black { context.fill(Path(rect), with: .color(.primary.opacity(0.04))) }
                if m % 12 == 0 {
                    var line = Path()
                    line.move(to: CGPoint(x: labelWidth, y: rect.maxY))
                    line.addLine(to: CGPoint(x: size.width, y: rect.maxY))
                    context.stroke(line, with: .color(.primary.opacity(0.12)), lineWidth: 1)
                }
                if showAll || !black {
                    let text = Text(MusicNote.name(m))
                        .font(.system(size: min(10, rowH * 0.8), weight: m % 12 == 0 ? .semibold : .regular))
                        .foregroundStyle(black ? .tertiary : .secondary)
                    context.draw(text, at: CGPoint(x: labelWidth - 4, y: y(Float(m))), anchor: .trailing)
                }
            }

            // The singer's notes, coloured by how close you were.
            for s in segments {
                let hits = user.filter { $0.t >= s.start && $0.t <= s.end && $0.t <= upTo }
                let color: Color
                if hits.count < 3 {
                    color = .blue.opacity(0.35)
                } else {
                    let off = hits.map { abs($0.m - Float(s.midi)) * 100 }.sorted()[hits.count / 2]
                    color = off <= SingingScorer.fullCreditCents ? .green.opacity(0.8)
                        : off <= SingingScorer.noCreditCents ? .orange.opacity(0.8) : .red.opacity(0.7)
                }
                let rect = CGRect(x: x(s.start), y: y(Float(s.midi)) - rowH * 0.42, width: max(4, x(s.end) - x(s.start)), height: rowH * 0.84)
                context.fill(Path(roundedRect: rect, cornerRadius: min(4, rowH * 0.4)), with: .color(color))
                let name = MusicNote.pitchClass(s.midi)
                if rect.width > CGFloat(name.count) * 7 + 6, rowH >= 9 {
                    context.draw(
                        Text(name).font(.system(size: min(10, rowH * 0.75), weight: .semibold)).foregroundStyle(.white),
                        at: CGPoint(x: rect.minX + 4, y: rect.midY), anchor: .leading
                    )
                }
            }

            // Your voice.
            for p in user where p.t <= upTo {
                let r = CGRect(x: x(p.t) - 1.5, y: y(p.m) - 1.5, width: 3, height: 3)
                context.fill(Path(ellipseIn: r), with: .color(.emerald.opacity(0.85)))
            }
            if data.isLive, let last = user.last {
                let r = CGRect(x: x(last.t) - 6, y: y(last.m) - 6, width: 12, height: 12)
                context.fill(Path(ellipseIn: r), with: .color(.emerald))
                context.stroke(Path(ellipseIn: r), with: .color(.white), lineWidth: 2)
            }
            if let c = data.cursor, c >= 0 {
                context.fill(Path(CGRect(x: x(c) - 1, y: 0, width: 2, height: size.height)), with: .color(.primary.opacity(0.45)))
            }
        }
        .accessibilityLabel("Melody with note names")
    }
}

/// The note you're singing now against the note to hit.
private struct Tuner: View {
    let data: SongMelodyData
    let segments: [MusicNote.Segment]

    var body: some View {
        let now: (t: TimeInterval, hz: Float)? = {
            if data.isLive {
                guard let p = data.user.suffix(4).last(where: \.isVoiced), (data.user.last?.time ?? 0) - p.time < 0.15 else { return nil }
                return (p.time, p.frequencyHz)
            }
            guard let c = data.cursor, let p = data.user.min(by: { abs($0.time - c) < abs($1.time - c) }),
                  p.isVoiced, abs(p.time - c) < 0.05 else { return nil }
            return (p.time, p.frequencyHz)
        }()
        let goal = now.flatMap { target(at: $0.t, segments) }
        let cents: Float? = {
            guard let now, let goal else { return nil }
            return MusicNote.foldCents((MusicNote.midi(now.hz) - goal) * 100)
        }()
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text("You").font(.caption2).foregroundStyle(.secondary)
                Text(now.flatMap { MusicNote.nearest($0.hz) }.map { MusicNote.name($0.midi) } ?? "–")
                    .font(.title3.weight(.semibold).monospacedDigit())
            }
            .frame(width: 44, alignment: .leading)
            CentsBar(cents: cents)
                .frame(width: 120, height: 26)
            VStack(alignment: .trailing, spacing: 0) {
                Text("Aim").font(.caption2).foregroundStyle(.secondary)
                Text(goal.map { MusicNote.pitchClass(Int($0)) } ?? "–")
                    .font(.title3.weight(.semibold))
            }
            .frame(width: 34, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tuner")
    }
}

/// −100…+100 cents with the in-tune band in the middle.
private struct CentsBar: View {
    let cents: Float?

    var body: some View {
        Canvas { context, size in
            let mid = size.width / 2
            func x(_ c: Float) -> CGFloat { mid + CGFloat(max(-100, min(100, c)) / 100) * (size.width / 2 - 4) }
            let band = CGRect(x: x(-SingingScorer.fullCreditCents), y: size.height * 0.3, width: x(SingingScorer.fullCreditCents) - x(-SingingScorer.fullCreditCents), height: size.height * 0.4)
            context.fill(Path(CGRect(x: 0, y: size.height * 0.45, width: size.width, height: size.height * 0.1)), with: .color(.secondary.opacity(0.25)))
            context.fill(Path(roundedRect: band, cornerRadius: 3), with: .color(.green.opacity(0.3)))
            if let c = cents {
                let a = abs(c)
                let color: Color = a <= SingingScorer.fullCreditCents ? .green : a <= SingingScorer.noCreditCents ? .orange : .red
                context.fill(Path(roundedRect: CGRect(x: x(c) - 2, y: 0, width: 4, height: size.height), cornerRadius: 2), with: .color(color))
            }
        }
        .overlay(alignment: .bottom) {
            HStack {
                Text("flat"); Spacer(); Text(cents.map { c in let n = Int(c.rounded()); return (n > 0 ? "+" : "") + "\(n)¢" } ?? ""); Spacer(); Text("sharp")
            }
            .font(.system(size: 8))
            .foregroundStyle(.secondary)
            .offset(y: 9)
        }
    }
}

// MARK: - Key, levels and headphones

/// The song controls under the melody: key, levels, headphones.
struct SongControls: View {
    @Bindable var model: StudioViewModel
    let clip: PhraseClip

    var body: some View {
        if let info = model.song {
            VStack(alignment: .leading, spacing: 12) {
                if model.outputIsBuiltInSpeaker {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Mute the guide singer while recording on the Mac's speakers", isOn: $model.muteGuideOnSpeakers)
                            .help("The microphone hears the speakers, so a guide playing during a take is recorded into it. Headphones keep the guide without that.")
                        Label(speakerNote(info), systemImage: "headphones")
                            .font(.callout)
                            .foregroundStyle(model.muteGuideOnSpeakers && info.backingURL == nil ? Color.secondary : Color.orange)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 28) {
                        key(info)
                        levels(info)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        key(info)
                        levels(info)
                    }
                }
                Toggle("Auto-advance after each take", isOn: $model.autoAdvance)
                    .fixedSize()
                    .help("When a take ends, move to the next phrase and play it.")
            }
            .focusable(false)
        }
    }

    private func key(_ info: SongInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Key").foregroundStyle(.secondary)
                Button {
                    model.setKeyShift(info.keyShift - 1)
                } label: {
                    Image(systemName: "minus")
                }
                .disabled(info.keyShift <= SongInfo.keyShiftRange.lowerBound)
                .help("Lower the key a semitone (⌥⌘↓)")
                .accessibilityLabel("Lower key")
                Text(info.keyShift == 0 ? "Original" : (info.keyShift > 0 ? "+\(info.keyShift)" : "\(info.keyShift)") + " st")
                    .monospacedDigit()
                    .frame(width: 64)
                Button {
                    model.setKeyShift(info.keyShift + 1)
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(info.keyShift >= SongInfo.keyShiftRange.upperBound)
                .help("Raise the key a semitone (⌥⌘↑)")
                .accessibilityLabel("Raise key")
                if info.keyShift != 0 {
                    Button("Reset") { model.setKeyShift(0) }
                        .buttonStyle(.link)
                        .help("Back to the song's original key")
                }
            }
            if let range = range(clip, shift: info.keyShift) {
                Text(range)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .help("Moves the song up or down to fit your voice. The backing, the guide and what you're scored against all move together. (⌥⌘↑ / ⌥⌘↓)")
    }

    private func speakerNote(_ info: SongInfo) -> String {
        let backing = info.backingURL != nil
        if model.muteGuideOnSpeakers {
            return backing
                ? "The guide singer is muted while you record, so it isn't in your take. The backing still plays and can be heard in takes; headphones keep both out."
                : "The guide singer is muted while you record, so it isn't in your take. Use headphones to hear it while you sing."
        }
        return "Use headphones: through the speakers the \(backing ? "backing and guide" : "guide singer") would be recorded into your take."
    }

    /// "This phrase: A3 – E4" (and where it was, after a key change).
    private func range(_ clip: PhraseClip, shift: Int) -> String? {
        let notes = MusicNote.segments(clip.referencePitch).map(\.midi)
        guard let lo = notes.min(), let hi = notes.max() else { return nil }
        let now = "\(MusicNote.name(lo + shift)) – \(MusicNote.name(hi + shift))"
        return shift == 0 ? "This phrase: \(now)" : "This phrase: \(now) (was \(MusicNote.name(lo)) – \(MusicNote.name(hi)))"
    }

    private func levels(_ info: SongInfo) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            levelRow("Guide singer", help: "The original singer, quietly, while you record. 0 to sing alone.",
                     value: info.guideLevel) { model.setSongLevel(guide: $0) }
            levelRow("Backing", help: "The music while you record, when you play a phrase, and in the mix.",
                     value: info.backingLevel) { model.setSongLevel(backing: $0) }
                .disabled(info.backingURL == nil)
            levelRow("Singer on R", help: "The original singer when you play the phrase (R).",
                     value: info.referenceLevel) { model.setSongLevel(reference: $0) }
        }
    }

    private func levelRow(_ title: String, help: String, value: Float, set: @escaping (Float) -> Void) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Slider(
                value: Binding(get: { Double(value) }, set: { set(Float($0)) }),
                in: 0 ... 1,
                onEditingChanged: { editing in if !editing { model.saveSongLevels() } }
            )
            .frame(width: 150)
            Text("\(Int((value * 100).rounded()))%")
                .monospacedDigit()
                .frame(width: 40, alignment: .trailing)
        }
        .help(help)
    }
}
