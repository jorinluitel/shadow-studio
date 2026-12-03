import StudioCore
import SwiftUI

/// Right pane: every take for the active phrase, plus the master export.
struct TakesInspector: View {
    @Bindable var model: StudioViewModel

    var body: some View {
        VStack(spacing: 0) {
            takesList
            Divider()
            exportPanel
        }
        .confirmationDialog(
            "Delete this take?",
            isPresented: Binding(get: { model.takeToDelete != nil }, set: { if !$0 { model.takeToDelete = nil } }),
            presenting: model.takeToDelete
        ) { i in
            Button("Move Take \(i + 1) to Trash", role: .destructive) { model.deleteTake(i) }
        } message: { _ in
            Text("You can undo this with Edit ▸ Undo, or put it back from the Trash.")
        }
    }

    // MARK: Takes

    @ViewBuilder
    private var takesList: some View {
        let clip = model.activeClip
        let takes = clip?.userTakes ?? []
        List {
            Section {
                if takes.isEmpty {
                    Text("No takes yet. Press Space to record one.")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(Array(takes.enumerated()).reversed(), id: \.element) { i, url in
                        TakeRow(
                            number: i + 1,
                            duration: model.duration(of: url),
                            isSelected: clip?.selectedTakeIndex == i,
                            isPlaying: model.transport == .playingTake(i),
                            accuracy: clip?.singingEvaluations[url.lastPathComponent]?.overall
                                ?? clip?.takeEvaluations[url.lastPathComponent]
                                .flatMap { $0.scores.count == clip?.words.count ? $0.accuracy : nil },
                            singing: model.isSongProject,
                            isChecking: model.isEvaluating(url),
                            isEdited: model.isEdited(url),
                            onPlay: { model.playTake(i) },
                            onEdit: { model.editTake(i) },
                            onSelect: { model.selectTake(i) },
                            onDelete: { model.takeToDelete = i }
                        )
                    }
                }
            } header: {
                Text(clip.map { "Takes · Phrase \($0.index + 1)" } ?? "Takes")
            } footer: {
                if !takes.isEmpty {
                    Text("★ marks the take used in the master export.")
                }
            }
        }
    }

    // MARK: Export

    private var exportPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Export")
                .font(.headline)
            Text(settingsSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            Text(model.isSongProject ? "\(model.songExportableCount) of \(model.clips.count) phrases sung" : "\(model.completedCount) of \(model.clips.count) phrases recorded")
                .font(.caption)
                .foregroundStyle(.secondary)

            if model.isExporting, let b = model.myVoiceBatch {
                ProgressView(value: Double(b.done), total: Double(max(1, b.total))) {
                    Text("Making \(b.done) / \(b.total) in your voice…")
                } currentValueLabel: {
                    if let left = b.secondsLeft, left >= 1 { Text(MyVoiceBar.left(left)) }
                }
                Button("Stop") { model.stopMakingAllInMyVoice() }
                    .controlSize(.small)
            } else if model.isExporting {
                ProgressView(value: model.exportProgress) {
                    Text("Exporting…")
                }
                if !model.isSongProject {
                    Button("Stop") { model.stopExport() }
                        .controlSize(.small)
                        .help("Stop the export; nothing half-written is kept")
                }
            } else {
                Button {
                    model.isShowingExport = true
                } label: {
                    Label("Export…", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canExport)
                .help("Export the starred takes as one file (⌘E)")
            }

            if model.isSongProject, let r = model.lastSongExport {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach([r.mixURL, r.vocalURL].compactMap { $0 }, id: \.self) { url in
                        Label(url.lastPathComponent, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    #if os(macOS)
                    Button("Show in Finder") { model.revealSongExport() }
                        .buttonStyle(.link)
                    #endif
                }
            } else if let export = model.lastExport, !model.isSongProject {
                VStack(alignment: .leading, spacing: 4) {
                    Label(export.summary.url.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(String(format: "%@ · %@ · %d phrases%@%@",
                                export.label,
                                Duration.seconds(export.summary.duration).formatted(.time(pattern: .minuteSecond)),
                                export.summary.phrasesIncluded,
                                export.summary.phrasesMissing > 0 ? " · \(export.summary.phrasesMissing) not recorded" : "",
                                export.summary.loudnessLUFS.map { String(format: " · %.0f LUFS", $0) } ?? ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !export.markerFiles.isEmpty {
                        Text("+ " + export.markerFiles.map(\.lastPathComponent).joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .truncationMode(.middle)
                    }
                    HStack(spacing: 12) {
                        #if os(macOS)
                        Button("Show in Finder") { model.revealLastExport() }
                            .buttonStyle(.link)
                        #endif
                        Menu("Add Markers") {
                            ForEach(MarkerExportService.Format.allCases) { format in
                                Button(format.label) { model.writeMarkersForLastExport([format]) }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Write marker or subtitle files for this export now")
                    }
                }
            }

            #if os(macOS)
            Button("Show Project in Finder") { model.revealProjectFolder() }
                .buttonStyle(.link)
                .font(.caption)
            #endif
        }
        .padding(16)
    }

    private var settingsSummary: String {
        if model.isSongProject {
            return model.song?.backingURL == nil
                ? "WAV 24-bit · your vocal on the song's timeline"
                : "WAV 24-bit · your vocal alone + your vocal over the backing"
        }
        let o = model.exportOptions
        var parts = [o.fileFormat.label]
        if o.trimSilence { parts.append("silence trimmed") }
        if o.levelTakes { parts.append("takes evened out") }
        if let lufs = o.loudnessTarget.lufs { parts.append(String(format: "%.0f LUFS", lufs)) }
        parts.append(String(format: "%.2f s gaps", o.pauseDuration))
        let marks = MarkerExportService.Format.allCases.filter { model.markerFormats.contains($0) }
        parts.append(marks.isEmpty ? "no marker files" : "+ " + marks.map { f in
            switch f {
            case .afterEffects: "AE"
            case .resolve: "Resolve"
            case .srt: "SRT"
            case .csv: "CSV"
            }
        }.joined(separator: ", "))
        return parts.joined(separator: " · ")
    }
}

private struct TakeRow: View {
    let number: Int
    let duration: TimeInterval?
    let isSelected: Bool
    let isPlaying: Bool
    let accuracy: Double?
    var singing = false
    let isChecking: Bool
    var isEdited = false
    let onPlay: () -> Void
    let onEdit: () -> Void
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onPlay) {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
            }
            .buttonStyle(.plain)
            .help(isPlaying ? "Stop" : "Play take \(number)")
            .accessibilityLabel(isPlaying ? "Stop Take \(number)" : "Play Take \(number)")

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("Take \(number)")
                        .fontWeight(isSelected ? .semibold : .regular)
                    if isEdited {
                        Image(systemName: "scissors")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help("Edited (the recording is kept)")
                    }
                }
                if let duration {
                    Text(String(format: "%.1f s", duration))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if isChecking {
                ProgressView().controlSize(.small)
                    .help(singing ? "Checking your pitch…" : "Checking pronunciation…")
            } else if let accuracy {
                let status = singing ? PhraseStatus(singing: accuracy) : PhraseStatus(accuracy: accuracy)
                Text(String(format: "%.0f%%", accuracy))
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(status == .good ? .green : status == .check ? .orange : .red)
                    .help(singing ? "Mostly pitch (within a quarter tone, any octave), partly timing" : "Words said clearly (close words count half)")
            }

            Button(action: onEdit) {
                Image(systemName: "waveform.badge.magnifyingglass")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Edit take \(number): trim, cut, fade, volume, match the reference's length")
            .accessibilityLabel("Edit Take \(number)")

            Button(action: onSelect) {
                Image(systemName: isSelected ? "star.fill" : "star")
                    .foregroundStyle(isSelected ? .yellow : .secondary)
            }
            .buttonStyle(.plain)
            .help(isSelected ? "Used in the master export" : "Use this take in the master export")
            .accessibilityLabel("Use Take \(number) for Export")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Delete take \(number)")
            .accessibilityLabel("Delete Take \(number)")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button(isPlaying ? "Stop" : "Play", action: onPlay)
            Button("Use for Export", action: onSelect)
            Button("Edit Take…", action: onEdit)
            Divider()
            Button("Delete…", role: .destructive, action: onDelete)
        }
    }
}
