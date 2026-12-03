import StudioCore
import SwiftUI

/// Export settings and buttons: file format, clean-up, gaps, and the
/// marker / subtitle files (only written when ticked).
struct ExportSheet: View {
    @Bindable var model: StudioViewModel
    @State private var chapterChoice = 0

    var body: some View {
        if model.isSongProject { SongExportSheet(model: model) } else { standard }
    }

    private var standard: some View {
        VStack(spacing: 0) {
            Text("Export")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 18)
            Form {
                #if os(macOS)
                Section("Voice") {
                    Picker("Use", selection: $model.exportInMyVoice) {
                        Text("My takes").tag(false)
                        Text("My Voice (cloned)").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(!model.myVoiceInstalled)
                    .onAppear { if !model.myVoiceInstalled { model.exportInMyVoice = false } }
                    Text(model.exportInMyVoice
                         ? "Each \(model.isScriptProject ? "line" : "phrase") in your voice, made by My Voice\(model.usesRecordedVoice ? " from your recording" : " from your best takes"). Any not made yet are made first, which can take a while; the progress shows in the Takes panel. Files end in _myvoice."
                         : (model.myVoiceInstalled ? "Your own recorded takes (the starred one of each phrase)." : "Your own recorded takes. To export in your cloned voice, set up My Voice in Settings."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                #endif
                Section("Audio file") {
                    Picker("Format", selection: $model.exportOptions.fileFormat) {
                        ForEach(AudioExportService.FileFormat.allCases) { Text($0.label).tag($0) }
                    }
                    Text("48 kHz mono. For a small file that plays everywhere, choose AAC (.m4a).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Clean-up") {
                    Toggle("Trim silence around each take", isOn: $model.exportOptions.trimSilence)
                        .help("Cuts the quiet before and after your voice in every take, so the gaps below are the real gaps.")
                    Toggle("Even out take loudness", isOn: $model.exportOptions.levelTakes)
                        .help("Lines of the same style come out equally loud. Whisper and dramatic lines are evened out among themselves, so they stay quieter / bigger.")
                    Picker("Final loudness", selection: $model.exportOptions.loudnessTarget) {
                        ForEach(AudioExportService.LoudnessTarget.allCases) { Text($0.label).tag($0) }
                    }
                    if model.exportOptions.levelTakes || model.exportOptions.loudnessTarget != .off {
                        Text("Peaks are kept under −1 dBFS.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Gaps") {
                    secondsStepper("Between phrases", value: $model.exportOptions.pauseDuration, range: 0 ... 3)
                    if model.hasChapters {
                        secondsStepper("Between chapters", value: $model.exportOptions.chapterPauseDuration, range: 0 ... 5)
                    }
                    secondsStepper("Start and end", value: $model.exportOptions.headTailSilence, range: 0 ... 3)
                    Picker("Unrecorded phrases", selection: $model.exportOptions.missingTakeBehavior) {
                        ForEach(AudioExportService.MissingTakeBehavior.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    ForEach(MarkerExportService.Format.allCases) { format in
                        Toggle(format.label, isOn: Binding(
                            get: { model.markerFormats.contains(format) },
                            set: { on in
                                if on { model.markerFormats.insert(format) } else { model.markerFormats.remove(format) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                    if model.markerFormats.contains(.resolve) {
                        Picker("Resolve timeline frame rate", selection: $model.resolveSettings.frameRate) {
                            ForEach(MarkerExportService.FrameRate.allCases) { Text("\($0.rawValue) fps").tag($0) }
                        }
                        Picker("Audio starts at", selection: $model.resolveSettings.startHour) {
                            Text("01:00:00:00 (Resolve default)").tag(1)
                            Text("00:00:00:00").tag(0)
                        }
                    }
                } header: {
                    Text("Markers & subtitles")
                } footer: {
                    Text(markerHelp)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            Divider()
            buttons
                .padding(16)
        }
        .frame(width: 720, height: 680)
    }

    private var markerHelp: String {
        var lines = ["Only the ticked files are written. You can also add them later for the last export from the Takes panel."]
        if model.markerFormats.contains(.afterEffects) {
            lines.append("After Effects: open the comp, select the audio layer, File ▸ Scripts ▸ Run Script File.")
        }
        if model.markerFormats.contains(.resolve) {
            lines.append("Resolve: put the audio at the start of the timeline, then Timeline ▸ Import ▸ Timeline Markers from EDL. Marker colours show the delivery style.")
        }
        if model.markerFormats.contains(.srt) {
            lines.append("Subtitles: one per sentence, split when longer than two lines of 42 characters.")
        }
        return lines.joined(separator: "\n")
    }

    private func secondsStepper(_ title: String, value: Binding<TimeInterval>, range: ClosedRange<Double>) -> some View {
        Stepper(value: value, in: range, step: 0.05) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f s", value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    private var chapterHasTakes: Bool {
        guard let ch = model.chapters.first(where: { $0.index == chapterChoice }) else { return false }
        let all = model.clips
        if model.exportInMyVoice { return !ch.clipIndices.isEmpty }
        return ch.clipIndices.contains { all.indices.contains($0) && all[$0].selectedTakeURL != nil }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Cancel", role: .cancel) { model.isShowingExport = false }
                .keyboardShortcut(.cancelAction)
            Spacer()
            if model.hasChapters {
                Picker("Chapter", selection: $chapterChoice) {
                    ForEach(model.chapters) { ch in Text(ch.title ?? "Chapter \(ch.index + 1)").tag(ch.index) }
                }
                .labelsHidden()
                .frame(maxWidth: 150)
                Button("Export Chapter") {
                    if let ch = model.chapters.first(where: { $0.index == chapterChoice }) {
                        model.exportChapter(ch)
                        model.isShowingExport = false
                    }
                }
                .disabled(!chapterHasTakes)
                Button("All Chapters + Master") {
                    model.exportAllChapters()
                    model.isShowingExport = false
                }
                .disabled(model.completedCount == 0 && !model.exportInMyVoice)
            }
            Button("Export Full Master") {
                model.exportMaster()
                model.isShowingExport = false
            }
            .keyboardShortcut(.defaultAction)
            .disabled(model.completedCount == 0 && !model.exportInMyVoice)
        }
        .fixedSize(horizontal: false, vertical: true)
        .lineLimit(1)
    }
}

/// Song projects: your vocal alone, and your vocal over the backing.
private struct SongExportSheet: View {
    @Bindable var model: StudioViewModel

    var body: some View {
        let info = model.song
        let ready = model.songExportableCount
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Song").font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: 8) {
                Label("Your vocal alone: every phrase's ★ take in its place on the song's timeline, silence between.", systemImage: "music.mic")
                if info?.backingURL != nil {
                    Label("Your vocal over the backing, at the backing level below\(info.map { $0.keyShift == 0 ? "" : ", in your key (\($0.keyShift > 0 ? "+" : "")\($0.keyShift) semitones)" } ?? "").", systemImage: "music.note.list")
                } else {
                    Label("No backing track in this project, so there's no mix.", systemImage: "music.note.list")
                        .foregroundStyle(.secondary)
                }
                Text("48 kHz, 24-bit WAV, the full length of the song. Phrases without a sung take are left silent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)

            if let info, info.backingURL != nil {
                HStack {
                    Text("Backing level")
                    Slider(value: Binding(get: { Double(info.backingLevel) }, set: { model.setSongLevel(backing: Float($0)) }),
                           in: 0 ... 1, onEditingChanged: { if !$0 { model.saveSongLevels() } })
                    Text("\(Int((info.backingLevel * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                }
            }

            Text("\(ready) of \(model.clips.count) phrases have a sung take.")
                .foregroundStyle(ready == 0 ? .orange : .secondary)

            if model.isExporting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Mixing…").foregroundStyle(.secondary)
                }
            } else if let r = model.lastSongExport {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Exported \(r.phraseCount) phrases, \(Self.timecode(r.duration))").font(.callout.weight(.medium))
                    ForEach([r.mixURL, r.vocalURL].compactMap { $0 }, id: \.self) { url in
                        Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                    }
                    #if os(macOS)
                    Button("Show in Finder") { model.revealSongExport() }
                    #endif
                }
            }

            HStack {
                Spacer()
                Button("Close", role: .cancel) { model.isShowingExport = false }
                    .keyboardShortcut(.cancelAction)
                Button("Export") { model.exportSong() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(ready == 0 || model.isExporting)
            }
        }
        .padding(24)
        .frame(width: 540)
    }

    private static func timecode(_ t: TimeInterval) -> String {
        String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }
}
