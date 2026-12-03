import StudioCore
import SwiftUI

/// Waveform editor for one take: select, trim, delete, silence, fade, change
/// volume, and stretch the voice to the reference's length (pitch unchanged).
struct TakeEditorView: View {
    let model: StudioViewModel
    @Bindable var editor: TakeEditorModel
    /// A click without a drag: where Play starts.
    @State private var cursor: TimeInterval?
    @State private var confirmDiscard = false
    @Environment(\.undoManager) private var undoManager

    private let laneTake: CGFloat = 150
    private let laneRef: CGFloat = 56

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            lanes
            transportRow
            editRow
            if let message = editor.message {
                Label(message, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 980)
        .onAppear { editor.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in editor.undoManager = manager }
        .onDisappear { editor.stop() }
        .confirmationDialog("Discard your edits to Take \(editor.takeNumber)?", isPresented: $confirmDiscard) {
            Button("Discard Edits", role: .destructive) { model.closeTakeEditor() }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Edit Take \(editor.takeNumber) · Phrase \(editor.phraseNumber)")
                .font(.title2.weight(.semibold))
            if editor.isEdited || editor.hasRecordingKept {
                Text("Edited")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.orange.opacity(0.18), in: Capsule())
            }
            Spacer()
            Text(lengths)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var lengths: String {
        var parts = [String(format: "Take %.2f s", editor.audio.duration)]
        if let v = editor.takeVoiceSeconds { parts.append(String(format: "your voice %.2f s", v)) }
        if let r = editor.referenceVoiceSeconds { parts.append(String(format: "reference voice %.2f s", r)) }
        return parts.joined(separator: " · ")
    }

    // MARK: Lanes

    private var lanes: some View {
        GeometryReader { geo in
            let visible = geo.size.width
            let span = max(editor.audio.duration, editor.reference?.duration ?? 0, 0.1)
            let width = visible * CGFloat(editor.zoom)
            let pps = width / CGFloat(span)
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 6) {
                    if let ref = editor.reference {
                        LaneLabel(text: "Reference")
                        Lane(audio: ref, width: CGFloat(ref.duration) * pps, tint: .secondary, voice: editor.referenceVoice)
                            .frame(width: CGFloat(ref.duration) * pps, height: laneRef)
                    }
                    LaneLabel(text: "Your take")
                    ZStack(alignment: .leading) {
                        Lane(audio: editor.audio, width: CGFloat(editor.audio.duration) * pps, tint: .orange, voice: nil)
                        SelectionOverlay(editor: editor, cursor: cursor, pps: pps)
                        Playhead(editor: editor, pps: pps)
                    }
                    .frame(width: CGFloat(editor.audio.duration) * pps, height: laneTake)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .gesture(selectGesture(pps: pps))
                    .focusable()
                    .focusEffectDisabled()
                    .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                        nudge(by: press.key == .leftArrow ? -0.05 : 0.05, extend: press.modifiers.contains(.shift))
                        return .handled
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Your take")
                    .accessibilityValue(selectionText)
                    .accessibilityHint("Arrow keys move where Play starts; Shift-arrow selects.")
                    .accessibilityAdjustableAction { direction in
                        nudge(by: direction == .increment ? 0.1 : -0.1, extend: false)
                    }
                    Ruler(seconds: span, pps: pps)
                        .frame(width: width, height: 16)
                }
                .frame(width: width, alignment: .leading)
                .padding(.bottom, 8)
            }
        }
        .frame(height: (editor.reference == nil ? 0 : laneRef + 22) + laneTake + 22 + 30)
    }

    private func selectGesture(pps: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                let d = editor.audio.duration
                let a = min(max(0, Double(g.startLocation.x / pps)), d)
                let b = min(max(0, Double(g.location.x / pps)), d)
                if abs(g.translation.width) < 3 {
                    editor.selection = nil
                    cursor = a
                } else {
                    editor.selection = min(a, b) ... max(a, b)
                    cursor = nil
                }
            }
    }

    // MARK: Rows

    private var transportRow: some View {
        HStack(spacing: 12) {
            Button {
                if editor.isPlaying { editor.stop() }
                else if editor.selection == nil, let cursor { editor.play(from: cursor) }
                else { editor.play() }
            } label: {
                Label(editor.isPlaying ? "Stop" : (editor.selection == nil ? "Play" : "Play Selection"),
                      systemImage: editor.isPlaying ? "stop.fill" : "play.fill")
                    .frame(minWidth: 120)
            }
            .keyboardShortcut(.space, modifiers: [])
            .help("Space")
            Toggle("Loop", isOn: $editor.loop)
                .toggleStyle(.checkbox)
                .disabled(editor.selection == nil)
                .help("Loop the selection while playing")
            Text(selectionText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button("Select All") { editor.selectAll(); cursor = nil }
                .keyboardShortcut("a")
            HStack(spacing: 6) {
                Button { editor.zoom = max(1, editor.zoom / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                    .keyboardShortcut("-")
                    .help("Zoom out (⌘−)")
                    .accessibilityLabel("Zoom Out")
                Slider(value: $editor.zoom, in: 1 ... 40)
                    .frame(width: 140)
                Button { editor.zoom = min(40, editor.zoom * 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                    .keyboardShortcut("=")
                    .help("Zoom in (⌘+)")
                    .accessibilityLabel("Zoom In")
            }
        }
    }

    /// Keyboard selection: arrows move the play point, Shift-arrows grow or
    /// shrink the selection from it.
    private func nudge(by step: TimeInterval, extend: Bool) {
        let d = editor.audio.duration
        if extend {
            let anchor = editor.selection?.lowerBound ?? cursor ?? 0
            let end = min(max(0, (editor.selection?.upperBound ?? anchor) + step), d)
            editor.selection = end > anchor ? anchor ... end : nil
            if editor.selection == nil { cursor = anchor }
        } else {
            let from = editor.selection?.lowerBound ?? cursor ?? 0
            editor.selection = nil
            cursor = min(max(0, from + step), d)
        }
    }

    private var selectionText: String {
        if let s = editor.selection {
            return String(format: "Selected %.2f–%.2f s (%.2f s)", s.lowerBound, s.upperBound, s.upperBound - s.lowerBound)
        }
        if let cursor { return String(format: "Play from %.2f s · drag to select", cursor) }
        return "Drag to select (or ⇧ + arrow keys) · click to set where Play starts"
    }

    private var editRow: some View {
        HStack(spacing: 14) {
            // Grouped by job, with a divider between groups: cutting, fades, level.
            HStack(spacing: 8) {
                Button("Trim to Selection") { editor.trimToSelection() }
                    .disabled(!editor.canTrim)
                    .help("Keep only the selection")
                Button("Delete") { editor.deleteSelection() }
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(!editor.canDelete)
                    .help("Cut the selection out (⌫)")
                Button("Silence") { editor.silenceSelection() }
                    .disabled(!editor.canTrim)
                    .help("Make the selection quiet, keeping its length")
            }
            Divider().frame(height: 18)
            HStack(spacing: 8) {
                Button("Fade In") { editor.fade(in: true) }
                    .help("Across the selection, or the first half second")
                Button("Fade Out") { editor.fade(in: false) }
                    .help("Across the selection, or the last half second")
            }
            Divider().frame(height: 18)
            Menu("Volume") {
                ForEach([6.0, 3.0, 1.0, -1.0, -3.0, -6.0], id: \.self) { dB in
                    Button(String(format: "%@%.0f dB", dB > 0 ? "+" : "−", abs(dB))) { editor.changeVolume(by: dB) }
                }
            }
            .fixedSize()
            .help("The selection, or the whole take")
            Spacer()
            if editor.isWorking { ProgressView().controlSize(.small) }
            Button {
                editor.matchReference()
            } label: {
                Label("Match Reference Length", systemImage: "arrow.left.and.right")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(!editor.canMatchReference)
            .help("Stretch or squeeze your voice (first sound to last) to the reference's length without changing its pitch")
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            // ⌘Z / ⇧⌘Z come from Edit ▸ Undo and Redo, which name the edit.
            Button { editor.undo() } label: { Label(editor.undoName.map { "Undo \($0)" } ?? "Undo", systemImage: "arrow.uturn.backward") }
                .disabled(editor.undoName == nil)
                .help("Edit ▸ Undo (⌘Z)")
            Button { editor.redo() } label: { Label(editor.redoName.map { "Redo \($0)" } ?? "Redo", systemImage: "arrow.uturn.forward") }
                .disabled(editor.redoName == nil)
                .help("Edit ▸ Redo (⇧⌘Z)")
            if editor.hasRecordingKept {
                Button("Revert to Recording") { editor.revertToRecording() }
                    .help("Bring back the take as you recorded it (you can still undo)")
            }
            Spacer()
            Text("Saving checks the take again. The recording is kept in takes/originals.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Cancel", role: .cancel) {
                if editor.isEdited { confirmDiscard = true } else { model.closeTakeEditor() }
            }
            .keyboardShortcut(.cancelAction)
            Button("Save") { model.saveTakeEditor() }
                .keyboardShortcut("s")
                .buttonStyle(.borderedProminent)
                .disabled(!editor.isEdited || editor.isWorking)
        }
    }
}

// MARK: - Pieces

private struct LaneLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }
}

/// Mirrored peaks of one file; redraws only when the audio or width changes.
private struct Lane: View, Equatable {
    let audio: EditableAudio
    let width: CGFloat
    let tint: Color
    /// Shaded behind the voice (reference lane).
    let voice: Range<Int>?

    nonisolated static func == (a: Lane, b: Lane) -> Bool { a.width == b.width && a.voice == b.voice && a.audio == b.audio }

    var body: some View {
        let peaks = audio.peaks(buckets: max(1, Int(width / 2)))
        Canvas { context, size in
            if let voice, audio.frameCount > 0 {
                let x0 = CGFloat(voice.lowerBound) / CGFloat(audio.frameCount) * size.width
                let x1 = CGFloat(voice.upperBound) / CGFloat(audio.frameCount) * size.width
                context.fill(Path(CGRect(x: x0, y: 0, width: x1 - x0, height: size.height)), with: .color(.orange.opacity(0.08)))
            }
            guard !peaks.isEmpty else { return }
            let mid = size.height / 2
            let step = size.width / CGFloat(peaks.count)
            var path = Path()
            for (i, p) in peaks.enumerated() {
                let h = max(1, CGFloat(min(1, p)) * (size.height - 4))
                path.addRect(CGRect(x: CGFloat(i) * step, y: mid - h / 2, width: max(1, step * 0.8), height: h))
            }
            context.fill(path, with: .color(tint.opacity(0.85)))
        }
        .accessibilityHidden(true)
    }
}

private struct SelectionOverlay: View {
    let editor: TakeEditorModel
    let cursor: TimeInterval?
    let pps: CGFloat

    var body: some View {
        ZStack(alignment: .leading) {
            if let s = editor.selection {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.22))
                    .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor).frame(width: 1) }
                    .overlay(alignment: .trailing) { Rectangle().fill(Color.accentColor).frame(width: 1) }
                    .frame(width: max(1, CGFloat(s.upperBound - s.lowerBound) * pps))
                    .offset(x: CGFloat(s.lowerBound) * pps)
            } else if let cursor {
                Rectangle().fill(Color.accentColor).frame(width: 1.5).offset(x: CGFloat(cursor) * pps)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .allowsHitTesting(false)
    }
}

private struct Playhead: View {
    let editor: TakeEditorModel
    let pps: CGFloat

    var body: some View {
        TimelineView(.animation(paused: !editor.isPlaying)) { _ in
            if let t = editor.playhead {
                Rectangle().fill(.primary).frame(width: 2).offset(x: CGFloat(t) * pps)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct Ruler: View {
    let seconds: Double
    let pps: CGFloat

    var body: some View {
        // Tick every 0.1, 0.5 or 1 s depending on zoom; label whole seconds,
        // and half seconds once they have room.
        let step: Double = pps > 600 ? 0.1 : pps > 150 ? 0.5 : 1
        Canvas { context, size in
            let count = Int((seconds / step).rounded(.down))
            for k in 0 ... max(0, count) {
                let t = Double(k) * step
                let x = CGFloat(t) * pps
                let tenths = Int((t * 10).rounded())
                let whole = tenths % 10 == 0, half = tenths % 5 == 0
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: whole ? 6 : half ? 4 : 2)), with: .color(.secondary))
                guard whole || (half && pps > 150) else { continue }
                let label = whole ? "\(tenths / 10) s" : String(format: "%.1f", t)
                context.draw(Text(label).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: x + 2, y: 11), anchor: .leading)
            }
        }
    }
}
