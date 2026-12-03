import StudioCore
import SwiftUI

/// Left pane: every phrase with its length, take count and status.
struct PhraseSidebar: View {
    let model: StudioViewModel
    @State private var onlyNeedsWork = false
    /// Chapters folded shut.
    @State private var collapsed: Set<Int> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func shown(_ clips: [PhraseClip]) -> [PhraseClip] {
        onlyNeedsWork ? clips.filter { $0.status.needsWork || $0.index == model.activeIndex } : clips
    }

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: Binding<Int?>(
                get: { model.activeIndex },
                set: { if let i = $0 { model.select(i) } }
            )) {
                if model.hasChapters {
                    let all = model.clips
                    ForEach(model.chapters) { chapter in
                        let chapterClips = chapter.clipIndices.compactMap { all.indices.contains($0) ? all[$0] : nil }
                        let visible = shown(chapterClips)
                        if !visible.isEmpty {
                            Section(isExpanded: expansion(for: chapter.index)) {
                                rows(visible)
                            } header: {
                                ChapterHeader(
                                    chapter: chapter,
                                    recorded: chapterClips.reduce(0) { $0 + ($1.userTakes.isEmpty ? 0 : 1) },
                                    toRedo: chapterClips.reduce(0) { $0 + ($1.status.needsWork ? 1 : 0) },
                                    duration: model.estimatedDuration(ofClips: chapter.clipIndices)
                                )
                            }
                        }
                    }
                } else {
                    Section { rows(shown(model.clips)) }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top) {
                Picker("Show", selection: $onlyNeedsWork) {
                    Text("All").tag(false)
                    Text("To Retry (\(model.needsWorkCount))").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .help("To Retry: phrases whose chosen take scored under 85%")
            }
            .onChange(of: model.activeIndex) { _, index in
                // Open the chapter the phrase is in, then bring it into view.
                if let ch = model.clips.indices.contains(index) ? model.clips[index].chapterIndex : nil, collapsed.contains(ch) {
                    collapsed.remove(ch)
                }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo(index, anchor: .center) }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(model.completedCount) of \(model.clips.count) recorded" + (model.needsWorkCount > 0 ? " · \(model.needsWorkCount) to retry" : ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if model.completedCount < model.clips.count {
                            Button("Next Unrecorded", action: model.jumpToNextUnrecorded)
                                .controlSize(.small)
                                .help("Go to the next phrase with no take yet (⌘J)")
                        }
                        if model.needsWorkCount > 0 {
                            Button("Next to Retry", action: model.jumpToNextNeedingWork)
                                .controlSize(.small)
                                .help("Go to the next phrase that scored under 85% (⌥⌘→)")
                        }
                    }
                    ProgressView(value: Double(model.completedCount), total: Double(max(model.clips.count, 1)))
                    if model.isGeneratingScripts {
                        Text(scriptStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .padding(.top, 4)
                        ProgressView(value: scriptFraction)
                            .tint(.cyan)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func rows(_ clips: [PhraseClip]) -> some View {
        ForEach(clips) { clip in
            PhraseRow(
                clip: clip,
                status: model.displayStatus(of: clip),
                isActive: clip.index == model.activeIndex,
                duration: model.isScriptProject ? model.estimatedDuration(of: clip) : clip.duration,
                isEstimate: model.isScriptProject
            )
            .tag(clip.index)
            .id(clip.index)
        }
    }

    private func expansion(for chapter: Int) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(chapter) },
            set: { if $0 { collapsed.remove(chapter) } else { collapsed.insert(chapter) } }
        )
    }

    private var scriptStatus: String {
        switch model.speechModel {
        case .downloading(let p): String(format: "Downloading speech model… %.0f%%", p * 100)
        case .loading: "Loading speech model…"
        default: "Script: \(model.transcribedCount) of \(model.clips.count)"
        }
    }

    private var scriptFraction: Double {
        if case .downloading(let p) = model.speechModel { return p }
        return Double(model.transcribedCount) / Double(max(model.clips.count, 1))
    }
}

private struct PhraseRow: View {
    let clip: PhraseClip
    /// nil while the take is being checked.
    let status: PhraseStatus?
    let isActive: Bool
    let duration: TimeInterval
    /// Script projects: the time is an estimate at your pace.
    let isEstimate: Bool

    private var score: Double? {
        clip.selectedTakeURL.flatMap { clip.singingEvaluations[$0.lastPathComponent]?.overall ?? clip.evaluation(forTake: $0)?.accuracy }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("\(clip.index + 1)")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 30, minHeight: 24)
                .padding(.horizontal, 2)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(badgeColor)
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text((isEstimate ? "≈ " : "") + String(format: "%.1f s", duration) + (clip.userTakes.isEmpty ? "" : " · \(clip.userTakes.count) take\(clip.userTakes.count == 1 ? "" : "s")"))
                        .monospacedDigit()
                    if clip.deliveryStyle != .normal {
                        StylePill(style: clip.deliveryStyle, compact: true)
                    }
                }
                Text(clip.transcriptText.isEmpty ? (clip.userTakes.isEmpty ? "No takes" : " ") : clip.transcriptText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                statusIcon
                if let score {
                    Text(String(format: "%.0f%%", score))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                }
            }
            .frame(minWidth: 30)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Phrase \(clip.index + 1), \(String(format: "%.1f", duration)) seconds, \(clip.deliveryStyle.label), \(clip.userTakes.count) takes, \(statusName)")
    }

    @ViewBuilder
    private var statusIcon: some View {
        if status == nil {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .imageScale(.large)
                .help(PhraseStatus.help(status))
        }
    }

    private var symbol: String {
        switch status {
        case .good: "checkmark.circle.fill"
        case .check: "exclamationmark.circle.fill"
        case .retake: "arrow.counterclockwise.circle.fill"
        case .recorded: "checkmark.circle"
        case .notRecorded, nil: "circle"
        }
    }

    private var tint: Color {
        switch status {
        case .good: .green
        case .check: .orange
        case .retake: .red
        case .recorded: .secondary
        case .notRecorded, nil: .secondary.opacity(0.5)
        }
    }

    private var badgeColor: Color {
        switch status {
        case .good: .green.opacity(0.18)
        case .check: .orange.opacity(0.18)
        case .retake: .red.opacity(0.18)
        default: .secondary.opacity(0.12)
        }
    }

    private var statusName: String {
        switch status {
        case .good: "good"
        case .check: "worth a listen"
        case .retake: "retry"
        case .recorded: "recorded, not scored"
        case .notRecorded: "not recorded"
        case nil: "checking"
        }
    }
}

extension PhraseStatus {
    /// Hover text for the status icons.
    static func help(_ status: PhraseStatus?) -> String {
        switch status {
        case .good: "Good: your take matched well"
        case .check: "Worth a listen: parts of your take were off"
        case .retake: "Retry: much of your take was missed or off, so record it again"
        case .recorded: "Recorded, not scored yet"
        case .notRecorded: "Not recorded yet"
        case nil: "Checking your take…"
        }
    }
}

/// "The Midnight Train   12 / 40 · ~6 min"
private struct ChapterHeader: View {
    let chapter: Chapter
    let recorded: Int
    let toRedo: Int
    let duration: TimeInterval

    var body: some View {
        HStack(spacing: 6) {
            Text(chapter.title ?? "Chapter \(chapter.index + 1)")
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Text("\(recorded) / \(chapter.clipIndices.count) · \(Self.minutes(duration))")
                .monospacedDigit()
                .foregroundStyle(recorded == chapter.clipIndices.count ? .green : .secondary)
            if toRedo > 0 {
                Text("\(toRedo)")
                    .monospacedDigit()
                    .foregroundStyle(.orange)
                    .help("\(toRedo) to retry")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(chapter.title ?? "Chapter \(chapter.index + 1)"), \(recorded) of \(chapter.clipIndices.count) recorded")
    }

    static func minutes(_ t: TimeInterval) -> String {
        t < 60 ? "~\(Int(t.rounded())) s" : "~\(Int((t / 60).rounded())) min"
    }
}
