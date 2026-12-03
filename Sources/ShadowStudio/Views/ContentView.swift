import StudioCore
import SwiftUI
import UniformTypeIdentifiers

/// Three-pane studio: phrase list ▸ practice deck ▸ takes inspector.
struct ContentView: View {
    @Bindable var model: StudioViewModel
    @State private var showInspector = true
    @State private var isDropTargeted = false
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        Group {
            if model.hasSession {
                NavigationSplitView {
                    PhraseSidebar(model: model)
                        .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 360)
                } detail: {
                    PracticeDeckView(model: model)
                        .inspector(isPresented: $showInspector) {
                            TakesInspector(model: model)
                                .inspectorColumnWidth(min: 270, ideal: 310, max: 420)
                        }
                }
                .navigationTitle(model.session?.name ?? "Shadow Studio")
                .toolbar {
                    #if os(macOS)
                    ToolbarItem(placement: .primaryAction) {
                        Toggle(isOn: $model.useMyVoice) {
                            Label("My Voice", systemImage: model.useMyVoice ? "person.wave.2.fill" : "person.wave.2")
                        }
                        .toggleStyle(.button)
                        .labelStyle(.titleAndIcon)
                        .help("My Voice: hear the reference in your own voice (voice cloning, on this Mac). ⌥⌘M")
                    }
                    #endif
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showInspector.toggle()
                        } label: {
                            Label("Takes", systemImage: "sidebar.right")
                        }
                        .help("Show or hide the takes inspector (⌃⌘I)")
                    }
                }
            } else {
                WelcomeView(model: model)
            }
        }
        .overlay {
            if model.isSlicing { SlicingOverlay(model: model) }
        }
        // Drop an audio file to import it, or a project folder to open it.
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !model.isModalOpen else { return false }
            model.openDropped(url)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .focusedSceneValue(\.studioWindowReady, !model.isModalOpen)
        .onAppear { model.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in model.undoManager = manager }
        .sheet(isPresented: $model.isShowingEditScript) {
            NewScriptSheet(model: model, isEditing: true)
        }
        .sheet(isPresented: $model.isShowingExport) {
            ExportSheet(model: model)
        }
        .sheet(isPresented: $model.isShowingNewScript) {
            NewScriptSheet(model: model)
        }
        .sheet(item: $model.takeEditor) { editor in
            TakeEditorView(model: model, editor: editor)
        }
        .sheet(isPresented: $model.isShowingNewSong) {
            NewSongSheet(model: model)
        }
        .fileImporter(
            isPresented: Binding(
                get: { model.fileDialog != nil },
                set: { if !$0 { model.fileDialog = nil } }
            ),
            allowedContentTypes: model.lastFileDialog == .openProject ? [.folder] : AudioSlicerService.supportedTypes
        ) { result in
            let dialog = model.lastFileDialog
            model.fileDialog = nil
            guard case .success(let url) = result else { return }
            switch dialog {
            case .openProject: model.openProject(at: url)
            case .importReference: model.importReference(url)
            }
        }
        .alert(
            Self.alertParts(model.alertMessage).title,
            isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } }),
            presenting: model.alertMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(Self.alertParts(message).detail)
        }
    }

    /// Mac alerts state the point in the title and explain below it: the
    /// message's first clause becomes the title, the rest the text.
    static func alertParts(_ message: String?) -> (title: String, detail: String) {
        let m = (message ?? "").trimmingCharacters(in: .whitespaces)
        let cut = [": ", ". "].compactMap { m.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
        guard let cut, m.distance(from: m.startIndex, to: cut.lowerBound) <= 90 else {
            return (m.hasSuffix(".") ? String(m.dropLast()) : m, "")
        }
        let rest = m[cut.upperBound...].trimmingCharacters(in: .whitespaces)
        return (String(m[..<cut.lowerBound]), rest.prefix(1).uppercased() + rest.dropFirst())
    }
}

// MARK: - Welcome / import

private struct WelcomeView: View {
    @Bindable var model: StudioViewModel

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 10) {
                Image(systemName: "waveform.badge.mic")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(.tint)
                Text("Shadow Studio")
                    .font(.largeTitle.weight(.semibold))
                Text("Import a long reference recording to shadow it phrase by phrase, paste a script to narrate it line by line, or sing along to a song's vocal stem.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }

            if !model.recentProjects.isEmpty { recents }

            DisclosureGroup("Slicing options for imported audio") {
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("Set silence threshold automatically", isOn: $model.slicerSettings.automaticThreshold)
                        .help("Measures each recording's background level (music, room noise) and picks the threshold that cuts at real pauses.")
                    if !model.slicerSettings.automaticThreshold {
                        LabeledSlider(
                            title: "Silence threshold",
                            value: Binding(
                                get: { Double(model.slicerSettings.silenceThresholdDB) },
                                set: { model.slicerSettings.silenceThresholdDB = Float($0) }
                            ),
                            range: -70 ... -12, step: 1,
                            format: { "\(Int($0)) dB" },
                            help: "Lower it if quiet words get cut off; raise it if phrases run together (music or noise in the background)."
                        )
                    }
                    LabeledSlider(
                        title: "Minimum pause",
                        value: $model.slicerSettings.minimumPauseDuration,
                        range: 0.2 ... 1.5, step: 0.05,
                        format: { String(format: "%.2f s", $0) },
                        help: "A silence at least this long ends a phrase."
                    )
                    HStack {
                        Text("Phrase length")
                            .frame(width: 140, alignment: .leading)
                        Stepper(value: $model.slicerSettings.targetMinPhraseDuration, in: 0.5 ... 5, step: 0.5) {
                            Text(String(format: "%.1f s", model.slicerSettings.targetMinPhraseDuration)).monospacedDigit()
                        }
                        Text("to")
                        Stepper(value: $model.slicerSettings.targetMaxPhraseDuration, in: 4 ... 20, step: 1) {
                            Text(String(format: "%.0f s", model.slicerSettings.targetMaxPhraseDuration)).monospacedDigit()
                        }
                    }
                }
                .padding(.top, 8)
                .padding(.leading, 4)
            }
            .frame(maxWidth: 520)

            HStack(spacing: 12) {
                Button {
                    model.fileDialog = .importReference
                } label: {
                    Label("Import Reference Audio…", systemImage: "square.and.arrow.down")
                        .padding(.horizontal, 6)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)

                Button {
                    model.isShowingNewScript = true
                } label: {
                    Label("New Script Project…", systemImage: "text.badge.plus")
                }
                .controlSize(.large)

                Button {
                    model.isShowingNewSong = true
                } label: {
                    Label("New Song Project…", systemImage: "music.mic")
                }
                .controlSize(.large)

                Button {
                    model.fileDialog = .openProject
                } label: {
                    Label("Open Project…", systemImage: "folder")
                }
                .controlSize(.large)
            }
            Text("Audio: WAV, MP3, M4A or AAC (or drop a file here) · Script: paste text, # headings make chapters · Song: a full song or its vocal stem · projects are saved in Documents ▸ Shadow Studio")
                .font(.footnote)
                .foregroundStyle(.secondary)
            #if os(macOS)
            HStack(spacing: 8) {
                Image(systemName: "person.wave.2.fill").foregroundStyle(Color.accentColor)
                Text("**My Voice** (voice cloning): hear any reference in your own voice. Turn it on with the My Voice button in the toolbar once a project is open (⌥⌘M).")
                    .font(.callout)
                Link("Guide", destination: URL(string: "https://github.com/jorinluitel/shadow-studio/blob/main/docs/GUIDE.md")!)
                    .font(.callout)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            #endif
            HStack(spacing: 6) {
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("Version \(version)").foregroundStyle(.secondary)
                    Text("·").foregroundStyle(.secondary)
                }
                Link("What's new: latest release", destination: URL(string: "https://github.com/jorinluitel/shadow-studio/releases/latest")!)
            }
            .font(.footnote)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Recently opened projects, like Xcode's and Logic's start windows.
    private var recents: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent Projects")
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(Array(model.recentProjects.prefix(5).enumerated()), id: \.element) { i, url in
                    if i > 0 { Divider() }
                    Button {
                        model.openProject(at: url)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill").foregroundStyle(.tint)
                            Text(url.lastPathComponent).lineLimit(1)
                            Spacer()
                            Text(url.deletingLastPathComponent().lastPathComponent)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(url.path)
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
        .frame(maxWidth: 520)
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let help: String

    var body: some View {
        HStack {
            Text(title).frame(width: 140, alignment: .leading)
            Slider(value: $value, in: range, step: step)
            Text(format(value))
                .monospacedDigit()
                .frame(width: 64, alignment: .trailing)
        }
        .help(help)
    }
}

private struct SlicingOverlay: View {
    let model: StudioViewModel

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.25)).ignoresSafeArea()
            VStack(spacing: 14) {
                let progress = model.splitProgress ?? model.sliceProgress
                Text(model.splitProgress != nil ? "Separating the singer from the music…"
                     : model.sliceProgress < 0.4 ? "Finding pauses…" : "Cutting phrases…")
                    .font(.headline)
                ProgressView(value: progress)
                    .frame(width: 280)
                Text("\(Int(progress * 100))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Cancel", role: .cancel) { model.cancelSlicing() }
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}
