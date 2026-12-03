#if os(macOS)
import StudioCore
import SwiftUI

/// Original | My voice, on the reference card, with what "my voice" is doing.
struct MyVoiceSwitch: View {
    @Bindable var model: StudioViewModel
    let clip: PhraseClip

    var body: some View {
        HStack(spacing: 10) {
            if model.useMyVoice { MyVoiceStatus(model: model, clip: clip) }
            Picker("Reference voice", selection: $model.useMyVoice) {
                Text("Original").tag(false)
                Text("My voice").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("“My voice” plays the reference re-voiced in your voice: same words, timing and melody. Made from your best takes, on this Mac.")
            if model.useMyVoice, model.myVoiceInstalled {
                Menu {
                    if model.usesRecordedVoice {
                        Text("Using your recorded voice (\(Int((model.recordedVoiceSample?.seconds ?? 0).rounded())) s)")
                    } else {
                        if let s = model.myVoiceSample {
                            Text("Made from \(s.takes.count) of your takes (\(Int(s.seconds.rounded())) s)")
                        }
                        Button("Refresh My Voice From My Best Takes") {
                            Task { await model.buildMyVoiceSample(force: true) }
                        }
                    }
                    Button("Play My Voice Sample") { model.playVoiceSample() }
                        .disabled(model.myVoiceSample == nil)
                    if let url = model.myVoiceVoiceURL {
                        Button("Show My Voice Sample in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        .disabled(model.myVoiceSample == nil)
                    }
                    Divider()
                    Button("Make All in My Voice") { model.makeAllInMyVoice() }
                        .disabled(model.myVoiceBatch != nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("More My Voice options: play or refresh your voice sample, make every phrase in your voice")
                .accessibilityLabel("My Voice options")
            }
        }
    }

}

/// What "my voice" is doing for this phrase.
struct MyVoiceStatus: View {
    @Bindable var model: StudioViewModel
    let clip: PhraseClip
    @State private var recording = false

    var body: some View {
        if !model.myVoiceInstalled {
            SettingsLink { Text("Set up in Settings…") }
                .font(.caption)
        } else if model.myVoiceConverting.contains(clip.index) || model.isBuildingMyVoiceSample {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(model.isBuildingMyVoiceSample ? "Learning your voice…" : "Making it in your voice…")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if let short = model.myVoiceShortBy {
            HStack(spacing: 6) {
                Button("Record Your Voice…") { recording = true }
                    .controlSize(.small)
                Text("or about \(Int(short.rounded(.up))) s more takes")
                    .foregroundStyle(.orange)
            }
            .font(.caption)
            .sheet(isPresented: $recording) { VoiceSampleRecorder(model: model) }
        } else if let error = model.myVoiceError {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(error)
        } else if !model.isScriptProject, model.myVoiceURL(for: clip) != nil {
            Label("Ready", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text(model.isScriptProject ? "Press R to hear the line in your voice" : "Press R to make it")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Shown above the level meter while "My Voice" is on, in every kind of
/// project, so it's always clear the reference plays in your voice.
struct MyVoiceBar: View {
    @Bindable var model: StudioViewModel
    let clip: PhraseClip

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.wave.2.fill")
                .foregroundStyle(Color.accentColor)
            Text("My Voice is on")
                .font(.callout.weight(.semibold))
            Text(model.isScriptProject ? "R reads the line in your voice" : model.isSongProject ? "R plays the phrase sung in your voice" : "R plays the reference in your voice")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let b = model.myVoiceBatch {
                ProgressView(value: Double(b.done), total: Double(max(1, b.total)))
                    .frame(width: 90)
                Text("Making all: \(b.done) / \(b.total)" + (b.secondsLeft.flatMap { $0 >= 1 ? " · " + Self.left($0) : nil } ?? ""))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button("Stop") { model.stopMakingAllInMyVoice() }
                    .controlSize(.small)
            } else {
                MyVoiceStatus(model: model, clip: clip)
                    .lineLimit(1)
                if model.myVoiceInstalled {
                    Button("Make All") { model.makeAllInMyVoice() }
                        .controlSize(.small)
                        .help("Make every \(model.isScriptProject ? "line" : "phrase") in your voice now, in the background, so each plays at once and the project can be exported in your voice.")
                }
            }
            Button("Turn Off") { model.useMyVoice = false }
                .controlSize(.small)
                .help("Go back to the original voice (⌥⌘M)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    static func left(_ seconds: Double) -> String {
        seconds < 90 ? "about \(Int(seconds.rounded())) s left" : "about \(Int((seconds / 60).rounded())) min left"
    }
}

/// Records you reading a short passage: the voice every project can use.
struct VoiceSampleRecorder: View {
    @Bindable var model: StudioViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("voiceSamplePace") private var pace: Teleprompter.Pace = .normal
    @State private var startedAt: Date?

    static let passage = "Good morning. Today I'm reading a few lines so this app can learn my voice. I speak at my normal pace, not too fast and not too slow. Some days are bright and busy; others are quiet and grey. Either way, a cup of tea, a short walk and a good book usually make things better. Thank you for listening."

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Record Your Voice").font(.title2.weight(.semibold))
            Text("Read this out loud in your normal speaking voice, about 25 seconds. When you start recording, the text scrolls like a teleprompter: read the bright words as they come. A quiet room and your usual microphone work best.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Teleprompter(passage: Self.passage, startedAt: startedAt, wordsPerSecond: pace.wordsPerSecond)
            Picker("Scroll speed", selection: $pace) {
                ForEach(Teleprompter.Pace.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)
            HStack(spacing: 12) {
                Image(systemName: model.isRecordingVoiceSample ? "mic.fill" : "mic")
                    .foregroundStyle(model.isRecordingVoiceSample ? .red : .secondary)
                LevelMeterView(level: model.audio.inputLevel, peak: model.audio.inputPeak, active: model.isRecordingVoiceSample)
                    .frame(height: 12)
                Text(String(format: "%.0f s", model.isRecordingVoiceSample ? model.audio.recordedDuration : 0))
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
            if let m = model.voiceSampleMessage {
                Label(m.text, systemImage: m.ok ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .foregroundStyle(m.ok ? .green : .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(model.isRecordingVoiceSample ? "Cancel" : "Close", role: .cancel) {
                    model.cancelVoiceSampleRecording()
                    model.discardPendingVoiceRecording()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .help("Closes without changing the voice in use")
                Spacer()
                if model.isRecordingVoiceSample {
                    Button("Stop") { model.finishVoiceSampleRecording() }
                        .keyboardShortcut(.defaultAction)
                } else if model.pendingVoiceRecording != nil {
                    Button("Play It Back") { model.playVoiceSample() }
                    Button("Record Again") { model.startVoiceSampleRecording() }
                    Button("Use This Recording") { model.useVoiceSampleRecording() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    if model.recordedVoiceSample != nil {
                        Button("Play Current Voice") { model.playVoiceSample() }
                    }
                    Button(model.recordedVoiceSample == nil ? "Start Recording" : "Record Again") { model.startVoiceSampleRecording() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        // Opened from the one-line My Voice bar too: don't inherit its line limit.
        .lineLimit(nil)
        .onChange(of: model.isRecordingVoiceSample) { _, recording in startedAt = recording ? Date() : nil }
        .onAppear { model.voiceSampleMessage = nil; model.isShowingVoiceSample = true }
        .onDisappear {
            model.isShowingVoiceSample = false
            model.cancelVoiceSampleRecording()
            model.discardPendingVoiceRecording()
        }
    }
}

/// Settings ▸ My Voice.
struct MyVoiceSettingsSection: View {
    @Bindable var model: StudioViewModel
    @State private var confirmRemove = false
    @State private var recording = false

    var body: some View {
        Section("My Voice") {
            Text("Hear each reference phrase, or each script line, in your own voice, with the same timing and melody, so you can copy the delivery without the difference in voice. Everything runs on this Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Your voice") {
                HStack {
                    if let s = model.recordedVoiceSample {
                        Text("Recorded · \(Int(s.seconds.rounded())) s").foregroundStyle(.secondary)
                        Button("Play") { model.playVoiceSample() }
                            .disabled(!model.usesRecordedVoice)
                        Button("Record Again…") { recording = true }
                    } else {
                        Button("Record Your Voice…") { recording = true }
                    }
                }
            }
            Picker("Learn my voice from", selection: $model.myVoiceSource) {
                Text("My recording (every project)").tag(MyVoice.Source.recorded)
                Text("My best takes in each project").tag(MyVoice.Source.projectTakes)
            }
            Text(model.myVoiceSource == .recorded
                 ? (model.recordedVoiceSample == nil
                    ? "Record about 25 seconds of you reading, once, and every project can use it. Until then, your best takes in each project are used."
                    : "Every project uses your recording.")
                 : "Each project learns your voice from your best takes there (about 8 seconds needed). Good for singing, where your sung voice differs from your speaking voice.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let step = model.myVoiceSetupStep {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(max(0, step.step - 1)), total: Double(step.total))
                    Text(step.step == 0 ? "Starting…" : "Step \(step.step) of \(step.total): \(step.text)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if model.myVoiceInstalled {
                LabeledContent("Voice converter") {
                    HStack {
                        Text("Ready" + (model.myVoiceDiskSize.map { " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""))
                            .foregroundStyle(.secondary)
                        Button("Remove…") { confirmRemove = true }
                    }
                }
                if let t = model.myVoiceLastTiming {
                    Text(String(format: "Last phrase: %.1f s of audio converted in %.1f s.", t.length, t.seconds))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                LabeledContent("Voice converter") {
                    Button("Set Up (about 4 GB download)…") { model.setUpMyVoice() }
                }
                Text("Downloads Seed-VC (open source, GPL-3.0), a Python environment and its models into Application Support. Takes several minutes; only once.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = model.myVoiceSetupError {
                Label("Setup stopped: \(error)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
        }
        .onAppear { if model.myVoiceInstalled { model.refreshMyVoiceDiskSize() } }
        .sheet(isPresented: $recording) { VoiceSampleRecorder(model: model) }
        .confirmationDialog("Remove the voice converter?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { model.removeMyVoice() }
        } message: {
            Text("Frees the disk space it uses. Phrases already made in your voice stay in your projects; you can set it up again later.")
        }
    }
}
#endif

/// The passage to read, scrolling like a teleprompter while recording. A
/// pure function of the time since recording started: words already due are
/// dimmed, the rest stay bright, and the text moves up so the next words sit
/// near the top third of the box.
struct Teleprompter: View {
    let passage: String
    /// When recording started; nil shows the passage still, from the top.
    let startedAt: Date?
    var wordsPerSecond: Double = 2.5

    enum Pace: String, CaseIterable {
        case slower, normal, faster
        var title: String { rawValue.capitalized }
        var wordsPerSecond: Double {
            switch self { case .slower: 2.0; case .normal: 2.5; case .faster: 3.0 }
        }
    }

    /// Seconds before the first word is due, to take a breath.
    static let lead: Double = 1.0
    static let height: CGFloat = 156

    @State private var contentHeight: CGFloat = 0
    private var words: [Substring] { passage.split(separator: " ") }

    var body: some View {
        TimelineView(.animation(paused: startedAt == nil)) { context in
            let elapsed = startedAt.map { context.date.timeIntervalSince($0) }
            let due = elapsed.map { max(0, ($0 - Self.lead) * wordsPerSecond) }
            let progress = min(1, (due ?? 0) / Double(max(1, words.count)))
            let target = -(progress * contentHeight - Self.height * 0.3)
            let offset = min(0, max(-(contentHeight - Self.height + 24), target))
            text(due: due)
                .font(.system(size: 24, weight: .medium))
                .lineSpacing(6)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .offset(y: contentHeight > Self.height ? offset : 0)
                // The text runs past the box; clipping hides it but doesn't
                // stop it catching clicks meant for the buttons below.
                .allowsHitTesting(false)
                .frame(height: Self.height, alignment: .top)
                .clipped()
                .contentShape(Rectangle())
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                             .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func text(due: Double?) -> Text {
        guard let due else { return Text(passage) }
        var out = AttributedString()
        for (i, word) in words.enumerated() {
            var w = AttributedString(i == 0 ? String(word) : " " + word)
            w.foregroundColor = Double(i) < due.rounded(.down) ? Color.secondary.opacity(0.6) : Color.primary
            out += w
        }
        return Text(out)
    }
}
