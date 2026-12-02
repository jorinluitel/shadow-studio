import StudioCore
import SwiftUI
import UniformTypeIdentifiers

/// Pick the stems and paste the lyrics for a new song project.
struct NewSongSheet: View {
    @Bindable var model: StudioViewModel
    @State private var name = ""
    @State private var vocal: URL?
    @State private var backing: URL?
    @State private var lyrics = ""
    @State private var picking: Stem?
    /// Separate from `picking`: the panel's dismissal clears this before the
    /// result arrives, so the slot being chosen for has to outlive it.
    @State private var showingPicker = false

    private enum Stem { case vocal, backing }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Song Project")
                .font(.title2.weight(.semibold))
            Text("Use a vocal stem (the singer alone) and, if you have it, the backing track without the singer. A stem splitter such as Logic's Stem Splitter or Demucs makes both from a song.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("Title", text: $name, prompt: Text("e.g. the song's name"))
                .textFieldStyle(.roundedBorder)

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
                    guard let vocal else { return }
                    model.createSongProject(name: name, vocal: vocal, backing: backing, lyrics: lyrics)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(vocal == nil)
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
        return n.trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
    }
}
