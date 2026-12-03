import StudioCore
import SwiftUI

/// The phrase script in large type. Words light up in sync with the
/// reference (R), sweep at the speaker's pace while you record, and show
/// green / amber / red after a take is checked.
struct TeleprompterCard: View {
    @Bindable var model: StudioViewModel
    let clip: PhraseClip
    @State private var draft = ""
    @FocusState private var editorFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let previous = neighbour(-1), !model.isEditingScript {
                ContextLine(clip: previous, size: 15, opacity: 0.45, showStyle: false)
                    .onTapGesture { model.select(previous.index) }
                    .help("Previous line · click to go back")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Goes to the previous line")
                    .accessibilityAction { model.select(previous.index) }
            }
            if model.isEditingScript {
                editor
            } else if clip.hasScript {
                words
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { beginEditing() }
                    .help("Double-click to correct the script")
            } else {
                emptyState
            }
            if let note = model.displayedCoachingNote, karaokeTime == nil, !model.isEditingScript {
                CoachingNoteView(note: note)
            }
            if let next = neighbour(1), !model.isEditingScript {
                ContextLine(clip: next, size: 16, opacity: 0.6, showStyle: true)
                    .onTapGesture { model.select(next.index) }
                    .help("Next line · click to jump")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Goes to the next line")
                    .accessibilityAction { model.select(next.index) }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .onChange(of: clip.id) { _, _ in model.isEditingScript = false }
    }

    private func neighbour(_ offset: Int) -> PhraseClip? {
        let all = model.clips
        let i = clip.index + offset
        return all.indices.contains(i) ? all[i] : nil
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Label(model.isSongProject ? "Lyrics" : "Script", systemImage: model.isSongProject ? "music.note.list" : "text.quote")
                .font(.callout.weight(.medium))
                .foregroundStyle(.cyan)
            if !model.isSongProject { StylePill(style: clip.deliveryStyle) }
            Spacer()
            if let take = model.activeClip?.selectedTakeURL, model.isEvaluating(take) {
                ProgressView().controlSize(.small)
                Text("Checking your take…").font(.callout).foregroundStyle(.secondary)
            } else if let eval = currentEvaluation, karaokeTime == nil {
                legend
                Text(String(format: "%.0f%%", eval.accuracy))
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(accuracyColor(eval.accuracy))
                    .help("Take \((clip.selectedTakeIndex ?? 0) + 1): matched words count 1, close words ½.")
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 10) {
            LegendDot(color: .green, label: "Clear")
            LegendDot(color: .orange, label: "Close")
            LegendDot(color: .red, label: "Missed")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: Words

    private var karaokeTime: TimeInterval? { model.karaokeTime }

    /// Scores only count if they were made against the script as it is now.
    private var currentEvaluation: TakeEvaluation? {
        guard let e = model.displayedEvaluation, e.scores.count == clip.words.count else { return nil }
        return e
    }

    private var words: some View {
        let t = karaokeTime
        let eval = t == nil ? currentEvaluation : nil
        return FlowLayout(spacing: 3, lineSpacing: 4) {
            ForEach(Array(clip.words.enumerated()), id: \.element.id) { i, word in
                WordChip(
                    text: word.word,
                    style: fixStyle(i, word: word, at: t) ?? style(for: word, at: t, score: eval?.scores[i]),
                    progress: t.map { fill(of: word, at: $0) } ?? 0,
                    marked: isMarked(i)
                )
                .help(model.isFixing ? "" : tooltip(for: word, score: eval?.scores[i]) + " · ⌘-click to choose it for Fix")
                .simultaneousGesture(TapGesture().modifiers(.command).onEnded { model.toggleFixWord(i) })
                // Not only colour: VoiceOver hears the result, and the
                // context menu chooses words for Fix without ⌘-click.
                .accessibilityLabel(word.word)
                .accessibilityValue(Self.spokenStatus(eval?.scores[i]) + (isMarked(i) ? ", chosen for Fix" : ""))
                .contextMenu {
                    if !model.isFixing {
                        Button(isMarked(i) ? "Don't Fix This Word" : "Choose for Fix") { model.toggleFixWord(i) }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: t.map { Int($0 * 20) })
    }

    private static func spokenStatus(_ score: WordScore?) -> String {
        switch score?.status {
        case .matched: "said clearly"
        case .close: "close"
        case .missed: "missed"
        case nil: ""
        }
    }

    private func style(for word: TimedWord, at t: TimeInterval?, score: WordScore?) -> WordChip.Style {
        if let t {
            if t >= word.endTime { return .spoken }
            if t >= word.startTime { return .current }
            return .upcoming
        }
        if let score {
            switch score.status {
            case .matched: return .matched
            case .close: return .close
            case .missed: return .missed
            }
        }
        return .plain
    }

    /// ⌘-clicked words, or the words being fixed.
    private func isMarked(_ i: Int) -> Bool {
        if model.isFixing, let section = model.fixSection { return section.targets.contains(i) }
        return model.fixSelection.contains(i)
    }

    /// While fixing: words outside the stretch fade; the stretch shows the latest attempt.
    private func fixStyle(_ i: Int, word: TimedWord, at t: TimeInterval?) -> WordChip.Style? {
        guard model.isFixing, let section = model.fixSection else { return nil }
        guard section.range.contains(i) else { return .dimmed }
        if t != nil { return nil }
        if let v = model.fixVerdict, model.fix != .cue, model.fix != .listening, v.scores.indices.contains(i - section.range.lowerBound) {
            switch v.scores[i - section.range.lowerBound].status {
            case .matched: return .matched
            case .close: return .close
            case .missed: return .missed
            }
        }
        return .plain
    }

    private func fill(of word: TimedWord, at t: TimeInterval) -> Double {
        guard word.endTime > word.startTime else { return t >= word.startTime ? 1 : 0 }
        return min(1, max(0, (t - word.startTime) / (word.endTime - word.startTime)))
    }

    private func tooltip(for word: TimedWord, score: WordScore?) -> String {
        guard let score else { return "Double-click to correct the script" }
        switch score.status {
        case .matched: return "Heard “\(score.heard ?? word.word)”"
        case .close: return "Close: heard “\(score.heard ?? "")”"
        case .missed: return score.heard.map { "Missed: heard “\($0)”" } ?? "Missed: nothing heard here"
        }
    }

    private func accuracyColor(_ a: Double) -> Color {
        a >= 85 ? .green : a >= 60 ? .orange : .red
    }

    // MARK: Empty / editing

    @ViewBuilder
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            if clip.isTranscribed {
                Text(model.isSongProject
                     ? "No lyrics for this phrase yet. Double-click to type them."
                     : "No words recognised in this phrase (music or noise?). Double-click to type the script.")
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { beginEditing() }
            } else if model.isGeneratingScripts {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(statusText).foregroundStyle(.secondary)
                }
                if case .downloading(let p) = model.speechModel {
                    ProgressView(value: p).frame(maxWidth: 320)
                }
            } else {
                Text("No script yet. It's made on this Mac (offline) with word timings for the karaoke highlight.")
                    .foregroundStyle(.secondary)
                Button {
                    model.generateScripts()
                } label: {
                    Label(
                        model.speechModelOnDisk ? "Generate Karaoke Script" : "Download Speech Model & Generate Script",
                        systemImage: "text.word.spacing"
                    )
                }
                if !model.speechModelOnDisk {
                    Text("One-time download, about 145 MB. After that everything works offline.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = model.scriptError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
        .font(.callout)
    }

    private var statusText: String {
        switch model.speechModel {
        case .downloading(let p): String(format: "Downloading the speech model (one time)… %.0f%%", p * 100)
        case .loading: "Loading the speech model…"
        default: "Writing the script… \(model.transcribedCount) of \(model.clips.count) phrases"
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Script", text: $draft, axis: .vertical)
                .font(.system(size: 22, weight: .medium, design: .rounded))
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($editorFocused)
                .onSubmit(save)
                .onKeyPress(.escape) { cancel(); return .handled }
            HStack {
                Text(model.isScriptProject
                     ? "Return to save · Esc to cancel. The karaoke timing is worked out again."
                     : "Return to save · Esc to cancel. Word timings are kept and spread to fit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: cancel)
                Button("Save", action: save).buttonStyle(.borderedProminent)
            }
        }
    }

    private func beginEditing() {
        guard !model.isRecording else { return }
        model.stopPlayback()
        draft = clip.hasScript ? clip.words.map(\.word).joined(separator: " ") : clip.transcriptText
        model.isEditingScript = true
        editorFocused = true
    }

    private func save() {
        model.editTranscript(at: model.activeIndex, to: draft)
        model.isEditingScript = false
    }

    private func cancel() {
        model.isEditingScript = false
    }
}

/// One word of the script.
private struct WordChip: View {
    enum Style { case plain, upcoming, current, spoken, matched, close, missed, dimmed }
    let text: String
    let style: Style
    /// 0…1 fill of the current word.
    let progress: Double
    /// Chosen for (or being worked on by) the fix loop.
    var marked = false

    var body: some View {
        Text(text)
            .font(.system(size: 28, weight: .semibold, design: .rounded))
            .foregroundStyle(foreground)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(alignment: .leading) {
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 6)
                        .fill(background)
                        .frame(width: style == .current ? geo.size.width * max(0.15, progress) : geo.size.width)
                }
            }
            .underline(style == .missed, color: .red)
            .overlay {
                if marked {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(Color.purple.opacity(0.8), lineWidth: 2)
                }
            }
    }

    private var foreground: Color {
        switch style {
        case .plain: .primary
        case .upcoming: .primary.opacity(0.45)
        case .current: .primary
        case .spoken: .cyan
        case .matched: .green
        case .close: .orange
        case .missed: .red
        case .dimmed: .primary.opacity(0.25)
        }
    }

    private var background: Color {
        switch style {
        case .current: .cyan.opacity(0.35)
        case .close: .orange.opacity(0.12)
        case .missed: .red.opacity(0.12)
        default: .clear
        }
    }
}

/// The line before or after the active one, smaller and faded.
private struct ContextLine: View {
    let clip: PhraseClip
    let size: CGFloat
    let opacity: Double
    let showStyle: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if showStyle, clip.deliveryStyle != .normal {
                StylePill(style: clip.deliveryStyle, compact: true)
            }
            Text(clip.transcriptText.isEmpty ? "…" : clip.transcriptText)
                .font(.system(size: size, weight: .medium, design: .rounded))
                .foregroundStyle(.primary.opacity(opacity))
                .lineLimit(2)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// "[whisper]" style tag as a coloured capsule.
struct StylePill: View {
    let style: DeliveryStyle
    var compact = false

    var body: some View {
        Text(compact ? style.rawValue : style.tag)
            .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
            .padding(.horizontal, compact ? 5 : 7)
            .padding(.vertical, compact ? 1 : 2)
            .foregroundStyle(style.color)
            .background(style.color.opacity(0.15), in: Capsule())
            .accessibilityLabel("Style: \(style.label)")
    }
}

extension DeliveryStyle {
    var color: Color {
        switch self {
        case .normal: .secondary
        case .fast: .pink
        case .slow: .indigo
        case .whisper: .teal
        case .dramatic: .purple
        }
    }

    var symbol: String {
        switch self {
        case .normal: "text.alignleft"
        case .fast: "hare"
        case .slow: "tortoise"
        case .whisper: "speaker.wave.1"
        case .dramatic: "theatermasks"
        }
    }
}

/// Pace / loudness note after a take.
private struct CoachingNoteView: View {
    let note: DeliveryCoach.Note

    var body: some View {
        Label(note.text, systemImage: icon)
            .font(.callout)
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private var icon: String {
        switch note.kind {
        case .onTarget: "checkmark.seal"
        case .adjust: "metronome"
        case .info: "gauge.with.dots.needle.33percent"
        }
    }

    private var color: Color {
        switch note.kind {
        case .onTarget: .green
        case .adjust: .orange
        case .info: .secondary
        }
    }
}

private struct LegendDot: View {
    let color: Color
    let label: String
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }
}

/// Wraps children onto new lines like text.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, width: width)
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, rows.count - 1))
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
