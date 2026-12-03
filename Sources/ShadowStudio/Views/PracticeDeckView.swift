import StudioCore
import SwiftUI

/// Center pane: the active phrase, waveforms, level meter and transport.
struct PracticeDeckView: View {
    @Bindable var model: StudioViewModel

    var body: some View {
        if let clip = model.activeClip {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(clip)
                    if !model.isSongProject { styleSelector(clip) }
                    TeleprompterCard(model: model, clip: clip)
                    pitch(clip)
                    waveforms(clip)
                    if model.isSongProject { SongControls(model: model, clip: clip) } else { options }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            }
            // Meter and transport stay on screen whatever the window height.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 12) {
                    if model.isHandsFree { HandsFreeBar(model: model) }
                    if model.isFixing { FixBar(model: model) }
                    #if os(macOS)
                    if model.useMyVoice { MyVoiceBar(model: model, clip: clip) }
                    #endif
                    meter
                    transport
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
            }
        } else {
            ContentUnavailableView("No phrases", systemImage: "waveform", description: Text("This project has no phrases."))
        }
    }

    // MARK: Header

    private func header(_ clip: PhraseClip) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Phrase \(clip.index + 1) / \(model.clips.count)")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(subtitle(clip))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer()
            if let last = model.lastTakeResult, last.clipIndex != clip.index {
                Text(String(format: "Phrase %d take: %.0f%%", last.clipIndex + 1, last.accuracy))
                    .font(.callout.weight(.medium).monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.quaternary, in: Capsule())
                    .help("Score of the take you just recorded. Go back (←) to see each word.")
            }
            VStack(alignment: .trailing, spacing: 4) {
                Text((model.isScriptProject ? "≈ " : "") + String(format: "%.1f s", model.isScriptProject ? model.estimatedDuration(of: clip) : clip.duration))
                    .font(.title2.weight(.medium))
                    .monospacedDigit()
                switch clip.status {
                case .good:
                    Label("Good", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                case .check:
                    Label("Worth a Listen", systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange).font(.callout)
                case .retake:
                    Label("Retry", systemImage: "arrow.counterclockwise.circle.fill").foregroundStyle(.red).font(.callout)
                case .recorded:
                    Label("Recorded", systemImage: "checkmark.circle").foregroundStyle(.secondary).font(.callout)
                case .notRecorded:
                    EmptyView()
                }
            }
            .help(PhraseStatus.help(clip.status))
        }
    }

    private func subtitle(_ clip: PhraseClip) -> String {
        var parts: [String] = []
        if model.isScriptProject {
            parts.append(String(format: "≈ %.1f s at %d WPM", model.estimatedDuration(of: clip), Int(model.scriptPace(for: clip).rounded())))
        } else {
            parts.append("\(timecode(clip.startTime)) – \(timecode(clip.endTime)) in the \(model.isSongProject ? "song" : "reference")")
        }
        if let chapter = clip.chapterTitle, model.hasChapters { parts.append(chapter) }
        return parts.joined(separator: " · ")
    }

    // MARK: Style

    /// How this line should be read. Keys 1–5.
    private func styleSelector(_ clip: PhraseClip) -> some View {
        // Full labels when there's room; icons and key numbers when narrow.
        ViewThatFits(in: .horizontal) {
            styleRow(clip, showLabels: true)
            styleRow(clip, showLabels: false)
        }
    }

    private func styleRow(_ clip: PhraseClip, showLabels: Bool) -> some View {
        HStack(spacing: 8) {
            Text("Delivery")
                .foregroundStyle(.secondary)
                .fixedSize()
            ForEach(DeliveryStyle.allCases) { style in
                let selected = clip.deliveryStyle == style
                Button {
                    model.setStyle(style)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: style.symbol)
                        if showLabels { Text(style.label) }
                        Text("\(style.shortcutNumber)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .font(.callout.weight(selected ? .semibold : .regular))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundStyle(selected ? style.color : .primary)
                    .background(
                        Capsule().fill(selected ? style.color.opacity(0.18) : Color.secondary.opacity(0.08))
                    )
                    .overlay(Capsule().strokeBorder(selected ? style.color.opacity(0.6) : .clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Delivery style: \(style.label). The karaoke moves at \(Int((style.sweepMultiplier * 100).rounded()))% pace. Key \(style.shortcutNumber)")
                .accessibilityLabel(style.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Pitch

    @ViewBuilder
    private func pitch(_ clip: PhraseClip) -> some View {
        if model.isSongProject {
            SongMelodyCard(data: songData(clip))
        } else {
            PitchCard(data: pitchData(clip))
        }
    }

    /// Everything on the phrase's clock: your take is moved by where it
    /// started in the song.
    private func songData(_ clip: PhraseClip) -> SongMelodyData {
        let live = model.isRecording
        let take = clip.selectedTakeURL
        let offset: TimeInterval = live ? (model.liveSongOffset ?? 0) : (take.flatMap { model.songOffset(of: $0, in: clip) } ?? 0)
        let raw = live ? (model.liveSongOffset == nil ? [] : model.audio.livePitch) : (take.flatMap { clip.takePitchMap[$0.lastPathComponent] } ?? [])
        let user = raw.map { PitchPoint(time: $0.time + offset, frequencyHz: $0.frequencyHz, confidence: $0.confidence) }
        let cursor: TimeInterval? = switch model.transport {
        case .recording: model.karaokeTime
        case .playingReference: model.audio.playbackTime
        case .playingTake:
            // Over the backing: the clock runs from where playback started in the song.
            if let from = model.takePlayFrom, let start = take.flatMap({ clip.takeSongStarts[$0.lastPathComponent] }) {
                model.audio.playbackTime + (from - start) + offset
            } else {
                model.audio.playbackTime + offset
            }
        case .idle: nil
        }
        return SongMelodyData(
            reference: clip.referencePitch,
            user: user,
            keyShift: model.song?.keyShift ?? 0,
            duration: clip.duration,
            cursor: cursor,
            isLive: live,
            cursorIsUser: model.transport.isPlayingTake,
            evaluation: model.displayedSingingEvaluation,
            isChecking: take.map(model.isEvaluating) ?? false,
            userLabel: live ? "You (live)" : clip.selectedTakeIndex.map { "You (take \($0 + 1))" } ?? "You"
        )
    }

    private func pitchData(_ clip: PhraseClip) -> PitchViewData {
        let live = model.isRecording
        let takeName = clip.selectedTakeURL?.lastPathComponent
        let cursorIsUser = live || model.transport.isPlayingTake
        let cursor: TimeInterval? = switch model.transport {
        case .recording: model.audio.recordedDuration
        case .playingReference, .playingTake: model.audio.playbackTime
        case .idle: nil
        }
        let voice = model.voiceReferences[clip.id]
        let referenceLabel = model.isScriptProject ? "Mac voice" : "Reference"

        // The fix loop shows just the stretch being practised.
        if model.isFixing, model.fixSection != nil {
            let user = live ? model.audio.livePitch : model.fixAttemptPitch
            return PitchViewData(
                reference: model.fixReferencePitch,
                referenceWords: model.fixReferenceWords,
                referenceDuration: model.fixReferenceWords.last?.endTime ?? PitchAnalysis.voicedSpan(model.fixReferencePitch)?.upperBound ?? 1,
                referenceLabel: referenceLabel,
                user: user, userWordTimings: nil,
                userDuration: PitchAnalysis.voicedSpan(user).map { $0.upperBound + 0.1 },
                isLive: live, userLabel: "Your attempt",
                cursor: model.fix == .cue ? cursor : (live ? cursor : nil), cursorIsUserTime: live,
                compareWords: true,
                emptyText: "Working out the pitch…"
            )
        }

        let user = live ? model.audio.livePitch : takeName.flatMap { clip.takePitchMap[$0] } ?? []
        let timings = clip.selectedTakeURL.flatMap { clip.evaluation(forTake: $0) }?.wordTimings
        return PitchViewData(
            reference: model.isScriptProject ? (voice?.pitch ?? []) : clip.referencePitch,
            referenceWords: model.isScriptProject ? (voice?.words ?? clip.words) : clip.words,
            referenceDuration: model.isScriptProject ? (voice?.duration ?? model.estimatedDuration(of: clip)) : clip.duration,
            referenceLabel: referenceLabel,
            user: user,
            userWordTimings: timings,
            userDuration: live ? model.audio.recordedDuration : clip.selectedTakeURL.flatMap { model.duration(of: $0) },
            isLive: live,
            userLabel: clip.selectedTakeIndex.map { "You (take \($0 + 1))" } ?? "You",
            cursor: model.isScriptProject && model.transport == .playingReference && model.speakingClipIndex != clip.index ? nil : cursor,
            cursorIsUserTime: cursorIsUser,
            // Script projects: word arrows show your own intonation only.
            compareWords: !model.isScriptProject,
            emptyText: model.isScriptProject ? "Record a take to see your pitch." : "Working out the pitch…"
        )
    }

    // MARK: Waveforms

    private func waveforms(_ clip: PhraseClip) -> some View {
        VStack(spacing: 12) {
            if !model.isScriptProject {
            let mine = model.useMyVoice ? model.myVoiceURL(for: clip) : nil
            WaveformCard(
                title: (model.isSongProject ? "Singer" : "Reference") + (model.useMyVoice ? " · in my voice" : ""),
                systemImage: model.useMyVoice ? "person.wave.2" : "speaker.wave.2.fill",
                peaks: model.waveform(for: mine ?? clip.referenceClipURL),
                tint: .accentColor,
                progress: model.transport == .playingReference ? model.audio.playbackProgress : nil,
                emptyText: "Loading…",
                accessory: AnyView(MyVoiceSwitch(model: model, clip: clip))
            )
            }
            let takeIndex = clip.selectedTakeIndex
            WaveformCard(
                title: takeIndex.map { "My take \($0 + 1)" } ?? "My take",
                systemImage: "person.wave.2.fill",
                peaks: model.waveform(for: clip.selectedTakeURL),
                tint: .orange,
                progress: takeIndex.flatMap { model.transport == .playingTake($0) ? model.audio.playbackProgress : nil },
                emptyText: model.isRecording ? "Recording…" : "No take yet — press Space to record"
            )
        }
    }

    // MARK: Meter

    private var meter: some View {
        HStack(spacing: 14) {
            Image(systemName: model.isRecording ? "mic.fill" : "mic")
                .foregroundStyle(model.isRecording ? .red : .secondary)
                .imageScale(.large)
                .frame(width: 22)
                .help(model.isRecording ? "Recording" : "Microphone level: the bar moves when the mic hears you")
            LevelMeterView(level: model.audio.inputLevel, peak: model.audio.inputPeak, active: model.isRecording)
                .frame(height: 14)
            if model.isRecording {
                Text(timecode(model.audio.recordedDuration))
                    .font(.callout.monospacedDigit())
                    .frame(width: 64, alignment: .trailing)
            } else {
                #if os(macOS)
                Menu {
                    DevicePicker(title: "Microphone", devices: model.inputDevices, selection: $model.inputDeviceUID)
                    DevicePicker(title: "Speakers / headphones", devices: model.outputDevices, selection: $model.outputDeviceUID)
                    Divider()
                    SettingsLink { Text("Audio Settings…") }
                } label: {
                    Text(model.inputDeviceName)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .frame(maxWidth: 220, alignment: .trailing)
                .foregroundStyle(.secondary)
                .help("Choose the microphone and speakers")
                #else
                Text("Input").font(.callout).foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                #endif
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Transport

    /// Full size when there's room; narrower buttons in a small window, so
    /// the window can stay small without the panes being cut off. The keys
    /// themselves live on the Transport menu items.
    private var transport: some View {
        ViewThatFits(in: .horizontal) {
            transportRow(compact: false)
            transportRow(compact: true)
        }
        .frame(maxWidth: .infinity)
    }

    private func transportRow(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 14) {
            TransportButton(
                title: "Previous", key: "←", systemImage: "backward.end.fill",
                compact: compact, action: model.previousPhrase
            )
            .disabled(!model.canGoPrevious)

            TransportButton(
                title: referenceIsPlaying ? "Stop" : (model.useMyVoice ? "My Voice" : model.isScriptProject ? "Read Aloud" : model.isSongProject ? "Phrase" : "Reference"), key: "R",
                systemImage: referenceIsPlaying ? "stop.fill" : (model.useMyVoice ? "person.wave.2.fill" : model.isScriptProject ? "speaker.wave.2.fill" : "play.fill"),
                tint: .accentColor, compact: compact, action: model.toggleReference
            )

            TransportButton(
                title: model.isRecording ? "Stop" : "Record", key: "Space",
                systemImage: model.isRecording ? "stop.circle.fill" : "record.circle",
                tint: .red, prominent: true, compact: compact, action: model.toggleRecording
            )

            TransportButton(
                title: model.transport.isPlayingTake ? "Stop" : "My Take", key: "P",
                systemImage: model.transport.isPlayingTake ? "stop.fill" : "play.circle",
                tint: .orange, compact: compact, action: model.toggleSelectedTake
            )
            .disabled(model.activeClip?.userTakes.isEmpty ?? true)

            if !model.isSongProject {
                TransportButton(
                    title: model.isFixing ? "Stop Fix" : fixTitle, key: "F",
                    systemImage: model.isFixing ? "xmark.circle" : "arrow.triangle.2.circlepath",
                    tint: .purple, compact: compact, action: model.startFix
                )
                .disabled(!(model.activeClip?.hasScript ?? false))
            }

            TransportButton(
                title: "Next", key: "→", systemImage: "forward.end.fill",
                compact: compact, action: model.nextPhrase
            )
            .disabled(!model.canGoNext)
        }
    }

    /// "Fix 3 words" / "Fix" (⌘-clicked words count first).
    private var fixTitle: String {
        let n = model.fixTargets.count
        return n == 0 ? "Fix" : "Fix \(n) word\(n == 1 ? "" : "s")"
    }

    private var referenceIsPlaying: Bool {
        model.transport == .playingReference || model.isPreparingSpeech
    }

    // MARK: Options

    private var options: some View {
        // Side by side when there's room, stacked when the window is narrow.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) {
                paceControl
                autoAdvanceToggle
                Spacer(minLength: 0)
                handsFreeButton
            }
            VStack(alignment: .leading, spacing: 12) {
                paceControl
                HStack(spacing: 24) {
                    autoAdvanceToggle
                    handsFreeButton
                }
            }
        }
        .focusable(false)
    }

    @ViewBuilder
    private var paceControl: some View {
        if model.isScriptProject { wpmSlider } else { speedPicker }
    }

    private var wpmSlider: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Karaoke pace")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Slider(
                    value: Binding(get: { model.scriptWPM }, set: { model.setScriptWPMManually($0) }),
                    in: 100 ... 200, step: 5
                )
                .frame(width: 160)
                Text("\(Int(model.scriptWPM)) WPM")
                    .monospacedDigit()
                    .frame(width: 70, alignment: .leading)
            }
            HStack(spacing: 6) {
                Toggle("Match my pace", isOn: $model.matchMyPace)
                    .toggleStyle(.checkbox)
                    .fixedSize()
                Text(paceStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .help("Your normal reading speed. [fast] lines sweep 25% quicker, [slow] 20% slower, [whisper] 15% slower, [dramatic] 5% slower. “Match my pace” sets it from your own clear takes.")
    }

    private var paceStatus: String {
        let b = model.paceBaseline
        guard model.matchMyPace else { return "set by hand" }
        guard b.isReady, let pace = b.paceWPM else {
            return "learning (\(b.takeCount) of \(DeliveryCoach.Baseline.minimumTakes) clear takes)"
        }
        return "from \(b.takeCount) takes: you read at \(Int(pace.rounded())) WPM"
    }

    private var handsFreeButton: some View {
        Button {
            model.startHandsFree()
        } label: {
            Label("Hands-Free", systemImage: "figure.wave")
        }
        .disabled(model.isHandsFree)
        .help("Records phrase after phrase without the keyboard: cue, you speak, it stops when you go quiet, next phrase. (⇧⌘H)")
    }

    private var speedPicker: some View {
        HStack(spacing: 10) {
            Text("Reference speed")
                .foregroundStyle(.secondary)
                .fixedSize()
            Picker("Reference speed", selection: $model.speed) {
                ForEach(StudioViewModel.PlaybackSpeed.allCases) { s in
                    Text(s.label).tag(s)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)
        }
    }

    private var autoAdvanceToggle: some View {
        Toggle("Auto-advance after each take", isOn: $model.autoAdvance)
            .fixedSize()
            .help(model.isScriptProject
                  ? "When you stop recording, move to the next line."
                  : "When you stop recording, move to the next phrase and play its reference.")
    }

    private func timecode(_ t: TimeInterval) -> String {
        let total = max(0, t)
        let m = Int(total) / 60
        let s = total - Double(m * 60)
        return String(format: "%02d:%04.1f", m, s)
    }
}

/// A big transport button with its shortcut printed underneath.
private struct TransportButton: View {
    let title: String
    let key: String
    let systemImage: String
    var tint: Color = .primary
    var prominent = false
    var compact = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: prominent ? 30 : 22, weight: .medium))
                    .foregroundStyle(isEnabled ? tint : .secondary)
                    .frame(height: 34)
                Text(title)
                    .font(.callout.weight(.medium))
                    .minimumScaleFactor(0.8)
                Text(key)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            }
            .lineLimit(1)
            .frame(width: compact ? (prominent ? 84 : 72) : (prominent ? 108 : 92), height: 88)
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(prominent ? AnyShapeStyle(tint.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.5)))
        )
        // Space must not also "click" a focused button.
        .focusable(false)
        .help("\(title) (\(key))")
        .accessibilityLabel(title)
        .accessibilityHint("Shortcut: \(key)")
    }
}

/// Shown above the transport while hands-free mode runs.
private struct HandsFreeBar: View {
    @Bindable var model: StudioViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(tint)
                    .symbolEffect(.pulse, isActive: model.handsFree == .listening)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button {
                    model.toggleHandsFreePause()
                } label: {
                    Label(model.handsFree == .paused ? "Continue" : "Pause",
                          systemImage: model.handsFree == .paused ? "play.fill" : "pause.fill")
                        .frame(minWidth: 86)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .help("Pause or continue (Space)")
                Button(role: .cancel) {
                    model.stopHandsFree()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
                .help("Leave hands-free mode (Esc)")
            }
            HStack(spacing: 8) {
                Text("Stop a take after")
                    .foregroundStyle(.secondary)
                Slider(value: $model.handsFreeSilence, in: 0.6 ... 3, step: 0.1)
                    .frame(width: 140)
                Text(String(format: "%.1f s quiet", model.handsFreeSilence))
                    .monospacedDigit()
                Spacer(minLength: 0)
                Toggle("Skip recorded phrases", isOn: $model.handsFreeSkipRecorded)
                    .toggleStyle(.checkbox)
                if model.isScriptProject {
                    Toggle("Read each line first", isOn: $model.handsFreeReadAloud)
                        .toggleStyle(.checkbox)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        }
        .focusable(false)
        .padding(12)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.35)))
    }

    private var icon: String {
        switch model.handsFree {
        case .cue: model.isScriptProject ? "text.bubble" : "speaker.wave.2.fill"
        case .listening: model.handsFreeHeardSpeech ? "waveform" : "mic.fill"
        case .paused: "pause.circle.fill"
        case .off: "figure.wave"
        }
    }

    private var tint: Color {
        switch model.handsFree {
        case .listening: .red
        case .paused: .orange
        default: .accentColor
        }
    }

    private var title: String {
        let phrase = "Phrase \((model.activeClip?.index ?? 0) + 1)"
        switch model.handsFree {
        case .cue:
            if model.isScriptProject { return model.handsFreeReadAloud ? "Hands-free · reading \(phrase.lowercased()) aloud" : "Hands-free · get ready for \(phrase.lowercased())" }
            return "Hands-free · playing the reference for \(phrase.lowercased())"
        case .listening: return model.handsFreeHeardSpeech ? "Hands-free · recording \(phrase.lowercased())" : "Hands-free · your turn: \(phrase.lowercased())"
        case .paused: return "Hands-free · paused"
        case .off: return "Hands-free"
        }
    }

    private var detail: String {
        if let message = model.handsFreeMessage { return message }
        let count = "\(model.handsFreeTakeCount) take\(model.handsFreeTakeCount == 1 ? "" : "s") this run"
        switch model.handsFree {
        case .listening:
            return model.handsFreeHeardSpeech
                ? "Stops when you've been quiet for \(String(format: "%.1f", model.handsFreeSilence)) s · \(count)"
                : "Start speaking. If nothing is heard for 8 s, it pauses. · \(count)"
        case .paused: return "Press Space or Continue to carry on from this phrase · \(count)"
        default: return "Recording starts when the cue ends · \(count)"
        }
    }
}

/// Shown above the transport while the fix loop runs.
private struct FixBar: View {
    @Bindable var model: StudioViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(tint)
                    .symbolEffect(.pulse, isActive: model.fix == .listening || model.fix == .checking)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Spacer(minLength: 8)
                buttons
            }
            if model.fix != .choosing, model.fix != .done, model.fix != .patching {
                Picker("When the words pass:", selection: $model.fixAfterPass) {
                    ForEach(FixLoop.AfterPass.allCases) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .font(.callout)
                .help("Patch into my take re-records only these words and joins them into your take as a new take (the old one is kept). Also in Settings ▸ Fix loop.")
            }
            if model.fix == .choosing {
                HStack(spacing: 8) {
                    Button("Practice only") { model.chooseAfterPass(.practiceOnly) }
                    Button("Record the whole phrase") { model.chooseAfterPass(.recordWholePhrase) }
                    Button("Patch into my take") { model.chooseAfterPass(.patchTake) }
                        .disabled(model.activeClip?.selectedTakeURL == nil)
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            }
        }
        .focusable(false)
        .padding(12)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.35)))
    }

    @ViewBuilder
    private var buttons: some View {
        switch model.fix {
        case .done:
            Button("Close") { model.stopFix() }
                .keyboardShortcut(.cancelAction)
        case .patching:
            ProgressView().controlSize(.small)
        default:
            if model.fix != .choosing {
                Button {
                    model.toggleFixPause()
                } label: {
                    Label(model.fix == .paused ? "Continue" : "Pause",
                          systemImage: model.fix == .paused ? "play.fill" : "pause.fill")
                        .frame(minWidth: 86)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .help("Pause or continue (Space)")
            }
            Button(role: .cancel) {
                model.stopFix()
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .controlSize(.large)
            .keyboardShortcut(.cancelAction)
            .help("Leave the fix loop; nothing is saved (Esc)")
        }
    }

    private var sectionText: String {
        guard let clip = model.activeClip, let section = model.fixSection,
              clip.words.indices.contains(section.range.upperBound) else { return "" }
        return clip.words[section.range].map(\.word).joined(separator: " ")
    }

    private var progress: String {
        let n = model.fixSections.count
        return n > 1 ? " (\(model.fixSectionIndex + 1) of \(n))" : ""
    }

    private var icon: String {
        switch model.fix {
        case .cue: model.isScriptProject ? "text.bubble" : "speaker.wave.2.fill"
        case .listening: model.fixHeardSpeech ? "waveform" : "mic.fill"
        case .checking, .patching: "ellipsis.circle"
        case .result: "arrow.counterclockwise.circle.fill"
        case .passed, .done: "checkmark.circle.fill"
        case .paused: "pause.circle.fill"
        case .choosing: "questionmark.circle.fill"
        case .off: "arrow.triangle.2.circlepath"
        }
    }

    private var tint: Color {
        switch model.fix {
        case .listening: .red
        case .result: .orange
        case .passed, .done: .green
        case .paused: .orange
        default: .purple
        }
    }

    private var title: String {
        let words = "“\(sectionText)”"
        switch model.fix {
        case .cue: return "Fix\(progress) · listen: \(words)"
        case .listening: return model.fixHeardSpeech ? "Fix\(progress) · recording" : "Fix\(progress) · your turn: \(words)"
        case .checking: return "Fix\(progress) · checking…"
        case .result: return "Fix\(progress) · round \(model.fixRound)"
        case .passed: return "Fix\(progress) · passed ✓"
        case .paused: return "Fix · paused"
        case .choosing: return "Fix · all clear ✓"
        case .patching: return "Fix · making the patched take…"
        case .done: return "Fix · done"
        case .off: return "Fix"
        }
    }

    private var detail: String {
        if let message = model.fixMessage { return message }
        switch model.fix {
        case .cue: return "Then repeat it. Only these words are checked, for the words and how the pitch moves."
        case .listening: return model.fixHeardSpeech ? "Stops when you've been quiet for \(String(format: "%.1f", model.handsFreeSilence)) s." : "Say it now."
        case .checking: return "Listening back to your attempt."
        case .passed:
            if let s = model.fixVerdict?.pitchSimilarity { return "Words clear, pitch \(Int((s * 100).rounded()))% alike." }
            return "Words clear."
        case .paused: return "Press Space or Continue to go again."
        default: return ""
        }
    }
}
