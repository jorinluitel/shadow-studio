#if os(macOS)
import StudioCore
import SwiftUI

/// Shadow Studio ▸ Settings (⌘,): which microphone and speakers to use,
/// and the hands-free defaults.
struct SettingsView: View {
    @Bindable var model: StudioViewModel
    @AppStorage(PitchPrefs.speechView) private var speechView = PitchViewMode.melody.rawValue
    @AppStorage(PitchPrefs.songView) private var songView = SongPitchView.pianoRoll.rawValue
    @AppStorage(PitchPrefs.needleWhileRecording) private var needleWhileRecording = false

    var body: some View {
        // Toolbar tabs, like the Mac's own apps: each page stays short.
        TabView {
            Tab("Audio", systemImage: "speaker.wave.2") { audio }
            Tab("Practice", systemImage: "figure.wave") { practice }
            Tab("My Voice", systemImage: "person.wave.2") { page { MyVoiceSettingsSection(model: model) } }
            Tab("Song Splitter", systemImage: "music.mic") { page { SongSplitterSettingsSection(model: model) } }
        }
        .onAppear { model.refreshDevices() }
    }

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        Form { content() }
            .formStyle(.grouped)
            .frame(width: 520)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var audio: some View {
        page {
            Section {
                DevicePicker(title: "Microphone", devices: model.inputDevices, selection: $model.inputDeviceUID)
                DevicePicker(title: "Speakers / headphones", devices: model.outputDevices, selection: $model.outputDeviceUID)
            } footer: {
                Text("Used for recording takes, the reference and Read Aloud. “System default” follows System Settings ▸ Sound. If a chosen device is unplugged, the default is used until it's back.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Songs: mute the guide singer while recording on the Mac's speakers", isOn: $model.muteGuideOnSpeakers)
                if model.outputIsBuiltInSpeaker {
                    Label("Playing through the Mac's speakers. That's fine: recording never starts until the cue has finished, but headphones still give the cleanest takes.", systemImage: "speaker.wave.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("The microphone hears the Mac's speakers, so a guide singer playing during a take is recorded into it. With headphones the guide always plays.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var practice: some View {
        page {
            Section("Hands-free") {
                LabeledContent("Stop a take after") {
                    HStack {
                        Slider(value: $model.handsFreeSilence, in: 0.6 ... 3, step: 0.1).frame(width: 160)
                        Text(String(format: "%.1f s quiet", model.handsFreeSilence)).monospacedDigit()
                    }
                }
                Toggle("Skip phrases that already have a take", isOn: $model.handsFreeSkipRecorded)
                Toggle("Script projects: read each line aloud first", isOn: $model.handsFreeReadAloud)
                Text("Too short and natural pauses end a take early; too long wastes time between phrases. 1.2 s suits most narration.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Speech and script projects", selection: $speechView) {
                    ForEach(PitchViewMode.allCases) { m in
                        Label(m.label, systemImage: m.symbol).tag(m.rawValue)
                    }
                }
                Picker("Song projects", selection: $songView) {
                    ForEach(SongPitchView.allCases) { v in
                        Label(v.label, systemImage: v.symbol).tag(v.rawValue)
                    }
                }
                Toggle("Switch to the live needle while recording", isOn: $needleWhileRecording)
                Text("The same choice as the menu on the pitch card; changing either changes both. With the needle switched on, the card shows the live needle while you record, then goes back to your view.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Pitch view")
            }
            Section("Fix loop") {
                Picker("When the words pass", selection: $model.fixAfterPass) {
                    ForEach(FixLoop.AfterPass.allCases) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                Text(afterPassHelp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Read Aloud voice") {
                LabeledContent("Voice", value: model.speaker.voiceDescription)
                if model.speaker.onlyBasicVoices {
                    Text("For a more natural voice, add a Premium or Enhanced English voice in System Settings ▸ Accessibility ▸ Spoken Content ▸ System Voice ▸ Manage Voices, then restart Shadow Studio.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

extension SettingsView {
    fileprivate var afterPassHelp: String {
        switch model.fixAfterPass {
        case .practiceOnly: "Fix (F) loops the missed and close words (or the ones you ⌘-click) until you get them right, then stops. Nothing is saved."
        case .recordWholePhrase: "After the words pass, the phrase plays once more and you record all of it as a new take."
        case .patchTake: "After the words pass, your good attempt is joined into your take at the pauses, with matched loudness, as a new take. The old take stays; star the new one if it sounds right."
        case .ask: "After the words pass, you choose: practice only, record the whole phrase, or patch into your take."
        }
    }
}

struct DevicePicker: View {
    let title: String
    let devices: [AudioDeviceService.Device]
    @Binding var selection: String?

    var body: some View {
        Picker(title, selection: $selection) {
            Text("System default").tag(String?.none)
            Divider()
            ForEach(devices) { d in
                Text(d.name).tag(Optional(d.uid))
            }
            if let uid = selection, !devices.contains(where: { $0.uid == uid }) {
                Text("Not connected (using default)").tag(Optional(uid))
            }
        }
    }
}
#endif
