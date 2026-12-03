#if os(macOS)
import StudioCore
import SwiftUI

/// Original | My voice, on the reference card, with what "my voice" is doing.
struct MyVoiceSwitch: View {
    @Bindable var model: StudioViewModel
    let clip: PhraseClip

    var body: some View {
        HStack(spacing: 10) {
            if model.useMyVoice { status }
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
                    if let s = model.myVoiceSample {
                        Text("Made from \(s.takes.count) of your takes (\(Int(s.seconds.rounded())) s)")
                    }
                    Button("Refresh My Voice From My Best Takes") {
                        Task { await model.buildMyVoiceSample(force: true) }
                    }
                    if let s = model.session {
                        Button("Show My Voice Sample in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([MyVoice.Store(project: s).sampleURL])
                        }
                        .disabled(model.myVoiceSample == nil)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    @ViewBuilder private var status: some View {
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
            Text("Record about \(Int(short.rounded(.up))) s more of takes first")
                .font(.caption)
                .foregroundStyle(.orange)
        } else if let error = model.myVoiceError {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(error)
        } else if model.myVoiceURL(for: clip) != nil {
            Label("Ready", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("Press R to make it")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Settings ▸ My Voice.
struct MyVoiceSettingsSection: View {
    @Bindable var model: StudioViewModel
    @State private var confirmRemove = false

    var body: some View {
        Section("My Voice") {
            Text("Hear each reference phrase in your own voice, with the speaker's timing and melody, so you can copy the delivery without the difference in voice. Your voice is learned from your best takes in each project. Everything runs on this Mac.")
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
        .confirmationDialog("Remove the voice converter?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { model.removeMyVoice() }
        } message: {
            Text("Frees the disk space it uses. Phrases already made in your voice stay in your projects; you can set it up again later.")
        }
    }
}
#endif
