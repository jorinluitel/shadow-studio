import StudioCore
import SwiftUI
import UniformTypeIdentifiers

/// Pick the stems and paste the lyrics for a new song project.
struct NewSongSheet: View {
    @Bindable var model: StudioViewModel
    @State private var name = ""
    @State private var vocal: URL?
    @State private var backing: URL?
    @State private var fullSong: URL?
    @AppStorage("newSongSource") private var source: Source = .fullSong
    @State private var lyrics = ""
    @State private var picking: Stem?
    /// Separate from `picking`: the panel's dismissal clears this before the
    /// result arrives, so the slot being chosen for has to outlive it.
    @State private var showingPicker = false

    private enum Stem { case vocal, backing, fullSong }
    enum Source: String { case fullSong, stems }

    private var canCreate: Bool {
        switch source {
        case .fullSong: fullSong != nil && model.songSplitterInstalled
        case .stems: vocal != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Song Project")
                .font(.title2.weight(.semibold))
            Picker("Start from", selection: $source) {
                Text("Full song (singer + music)").tag(Source.fullSong)
                Text("Separate stems").tag(Source.stems)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(source == .fullSong
                 ? "Choose the song as you'd listen to it. The Mac separates the singer from the music, about a minute or two for a 3-minute song, then cuts phrases from the singer."
                 : "Use a vocal stem (the singer alone) and, if you have it, the backing track without the singer.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("Title", text: $name, prompt: Text("e.g. the song's name"))
                .textFieldStyle(.roundedBorder)

            if source == .fullSong {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Song").fontWeight(.medium)
                        fileLabel(fullSong, placeholder: "MP3, M4A, WAV…")
                        Button("Choose…") { picking = .fullSong; showingPicker = true }
                    }
                }
                SongSplitterSetup(model: model)
            } else {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Vocal stem").fontWeight(.medium)
                    fileLabel(vocal, placeholder: "Required: phrases are cut from it, you're scored against it")
                    Button("Choose…") { picking = .vocal; showingPicker = true }
                }
                GridRow {
                    Text("Backing track").fontWeight(.medium)
                    fileLabel(backing, placeholder: "Optional: what you hear while you sing, and the mix")
                    HStack {
                        Button("Choose…") { picking = .backing; showingPicker = true }
                        if backing != nil {
                            Button {
                                backing = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("No backing track")
                        }
                    }
                }
            }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Lyrics (optional)").fontWeight(.medium)
                Text("Paste them as they're sung. Labels like [Chorus] are skipped. They're matched to the phrases from what the Mac hears; double-click a phrase's lyrics to fix them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $lyrics)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                    .frame(minHeight: 200)
                let count = LyricsAligner.words(in: lyrics).count
                if count > 0 {
                    Text("\(count) words").font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.isShowingNewSong = false }
                    .keyboardShortcut(.cancelAction)
                Button("Create Song Project") {
                    switch source {
                    case .fullSong:
                        guard let fullSong else { return }
                        model.createSongProject(name: name, fullSong: fullSong, lyrics: lyrics)
                    case .stems:
                        guard let vocal else { return }
                        model.createSongProject(name: name, vocal: vocal, backing: backing, lyrics: lyrics)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
            }
        }
        .padding(24)
        .frame(width: 620)
        .fileImporter(
            isPresented: $showingPicker,
            allowedContentTypes: AudioSlicerService.supportedTypes
        ) { result in
            let which = picking
            picking = nil
            guard case .success(let url) = result else { return }
            switch which {
            case .vocal:
                vocal = url
                if name.isEmpty { name = Self.songName(from: url) }
            case .backing: backing = url
            case .fullSong:
                fullSong = url
                if name.isEmpty { name = Self.songName(from: url) }
            case nil: break
            }
        }
    }

    private func fileLabel(_ url: URL?, placeholder: String) -> some View {
        Text(url?.lastPathComponent ?? placeholder)
            .foregroundStyle(url == nil ? .secondary : .primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "My Song (Vocals)" → "My Song".
    static func songName(from url: URL) -> String {
        var n = url.deletingPathExtension().lastPathComponent
        for tag in ["(Vocals)", "(vocals)", "_vocals", "-vocals", " vocals", "Vocals", "vocals"] where n.hasSuffix(tag) {
            n = String(n.dropLast(tag.count))
            break
        }
        // Download names: "Artist - Song (Lyrics)", "Song [Official Audio]".
        let noise = ["lyrics", "lyric video", "official audio", "official video", "official music video", "audio", "hq", "hd"]
        while let open = n.lastIndex(where: { $0 == "(" || $0 == "[" }), n.hasSuffix(")") || n.hasSuffix("]") {
            let inner = n[n.index(after: open) ..< n.index(before: n.endIndex)].lowercased()
            guard noise.contains(inner.trimmingCharacters(in: .whitespaces)) else { break }
            n = String(n[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return n.trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
    }
}

/// Set up / progress / ready line for the song splitter, shared by the New
/// Song window and Settings.
struct SongSplitterSetup: View {
    let model: StudioViewModel
    var showReady = false

    var body: some View {
        if let step = model.songSplitterSetupStep {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(max(0, step.step - 1)), total: Double(step.total))
                Text(step.step == 0 ? "Starting…" : "Step \(step.step) of \(step.total): \(step.text)…")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if !model.songSplitterInstalled {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Separating needs a one-time setup.").font(.callout)
                    Spacer()
                    Button("Set Up (about 530 MB)…") { model.setUpSongSplitter() }
                }
                if let why = model.songSplitterSetupError {
                    Text("Setup didn't finish: \(why)").font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if showReady {
            Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }
}

/// Settings ▸ Song splitter.
struct SongSplitterSettingsSection: View {
    let model: StudioViewModel
    @State private var confirmRemove = false

    var body: some View {
        Section("Song splitter") {
            Text("Separates the singer from the music when you make a song project from a full song. Uses Demucs (open source, MIT) on the Mac; nothing is uploaded.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.songSplitterInstalled, model.songSplitterSetupStep == nil {
                LabeledContent("Splitter") {
                    HStack {
                        Text("Ready" + (model.songSplitterDiskSize.map { " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""))
                            .foregroundStyle(.secondary)
                        Button("Remove…") { confirmRemove = true }
                    }
                }
            } else {
                SongSplitterSetup(model: model)
            }
        }
        .onAppear { if model.songSplitterInstalled { model.refreshSongSplitterDiskSize() } }
        .confirmationDialog("Remove the song splitter?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { model.removeSongSplitter() }
        } message: {
            Text("Song projects you've made stay as they are. Set it up again to separate another song.")
        }
    }
}
