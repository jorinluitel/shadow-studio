import Foundation
import Observation
import StudioCore

/// One take open in the waveform editor: its versions (undo/redo), the
/// selection, zoom and playback. Nothing touches the file until Save.
@MainActor
@Observable
final class TakeEditorModel: Identifiable {
    let takeURL: URL
    let takeNumber: Int
    let phraseNumber: Int
    let clipID: UUID
    /// The reference phrase, drawn above the take on the same time scale.
    let reference: EditableAudio?
    let referenceVoice: Range<Int>?
    /// Song projects: where the reference phrase and this take start on the song's timeline.
    let phraseSongStart: TimeInterval?
    let takeSongStart: TimeInterval?
    let hasRecordingKept: Bool

    private(set) var history: EditHistory
    /// Seconds in the current version.
    var selection: ClosedRange<TimeInterval>?
    /// 1 = the whole take fits the width.
    var zoom: Double = 1
    var loop = false
    private(set) var isWorking = false
    var message: String?
    /// Where playback started (seconds), while playing.
    private(set) var playingFrom: TimeInterval?

    @ObservationIgnored private let engine: AudioEngineManager
    /// The editor sheet's undo manager, so Edit ▸ Undo names each edit.
    @ObservationIgnored weak var undoManager: UndoManager?

    init(takeURL: URL, takeNumber: Int, clip: PhraseClip, songStart: TimeInterval?, engine: AudioEngineManager) throws {
        self.takeURL = takeURL
        self.takeNumber = takeNumber
        phraseNumber = clip.index + 1
        clipID = clip.id
        history = EditHistory(try EditableAudio.load(takeURL))
        reference = clip.referenceClipURL.flatMap { try? EditableAudio.load($0) }
        referenceVoice = reference?.voicedRange()
        phraseSongStart = songStart == nil ? nil : clip.startTime
        takeSongStart = songStart
        hasRecordingKept = TakeOriginals.hasOriginal(takeURL)
        self.engine = engine
    }

    var audio: EditableAudio { history.current }
    var isEdited: Bool { history.isEdited }
    var isPlaying: Bool { playingFrom != nil }
    var playhead: TimeInterval? { playingFrom.map { $0 + engine.playbackTime } }

    var referenceVoiceSeconds: TimeInterval? {
        guard let r = reference, let v = referenceVoice else { return nil }
        return Double(v.count) / r.sampleRate
    }

    var takeVoiceSeconds: TimeInterval? { audio.voicedRange().map { Double($0.count) / audio.sampleRate } }

    /// The selection, or the whole take when nothing is selected.
    private var target: Range<Int> {
        guard let s = selection else { return 0 ..< audio.frameCount }
        return audio.frames(s)
    }

    private var hasSelection: Bool { selection.map { $0.upperBound - $0.lowerBound >= 0.005 } ?? false }

    // MARK: Edits

    private func apply(_ name: String, _ next: EditableAudio, keepSelection: Bool = true) {
        stop()
        history.apply(name, next)
        registerStep(undo: true, name: name)
        message = nil
        if !keepSelection { selection = nil }
        clampSelection()
    }

    private func clampSelection() {
        guard let s = selection else { return }
        let d = audio.duration
        let lo = min(max(0, s.lowerBound), d), hi = min(max(0, s.upperBound), d)
        selection = hi - lo < 0.005 ? nil : lo ... hi
    }

    var canTrim: Bool { hasSelection }
    func trimToSelection() {
        guard hasSelection else { return }
        apply("Trim", audio.trimmed(to: target), keepSelection: false)
    }

    var canDelete: Bool { hasSelection && audio.frames(selection!).count < audio.frameCount }
    func deleteSelection() {
        guard canDelete else { return }
        apply("Delete", audio.deleting(target), keepSelection: false)
    }

    func silenceSelection() {
        guard hasSelection else { return }
        apply("Silence", audio.silencing(target))
    }

    func fade(in fadeIn: Bool) {
        // Without a selection: the first or last half second.
        let range: Range<Int>
        if hasSelection { range = target } else {
            let n = min(audio.frameCount, Int(0.5 * audio.sampleRate))
            range = fadeIn ? 0 ..< n : audio.frameCount - n ..< audio.frameCount
        }
        apply(fadeIn ? "Fade In" : "Fade Out", audio.fading(range, in: fadeIn))
    }

    func changeVolume(by dB: Double) {
        var dB = dB
        let peak = audio.peak(in: target)
        if dB > 0, peak > 0 {
            let room = 20 * log10(0.98 / Double(peak))
            if room <= 0.05 {
                message = "Already as loud as it can go without distorting."
                return
            }
            if room < dB {
                dB = room
                message = String(format: "Raised by %.1f dB, as far as it goes without distorting.", room)
            }
        }
        let note = message
        apply(dB > 0 ? "Louder" : "Softer", audio.changingVolume(target, by: dB))
        message = note
    }

    var canMatchReference: Bool { referenceVoiceSeconds != nil && !isWorking }

    /// Stretches the voice to the reference's length, pitch unchanged. Song
    /// takes are also moved so the voice starts where the singer's does.
    func matchReference() {
        guard let refSeconds = referenceVoiceSeconds, let reference, let refVoice = referenceVoice else { return }
        let before = audio
        isWorking = true
        message = nil
        Task {
            defer { isWorking = false }
            do {
                guard var next = try await Task.detached(priority: .userInitiated, operation: { try before.matchingVoiceLength(refSeconds) }).value,
                      let voice = next.voicedRange() else {
                    message = "No voice found in this take."
                    return
                }
                if let phraseSongStart, let takeSongStart {
                    // voice start on the song = takeSongStart + timelineStart + voice start.
                    let refStart = phraseSongStart + Double(refVoice.lowerBound) / reference.sampleRate
                    next.timelineStart = refStart - takeSongStart - Double(voice.lowerBound) / next.sampleRate
                }
                let was = Double(before.voicedRange()?.count ?? 0) / before.sampleRate
                apply("Match Reference Length", next, keepSelection: false)
                message = String(format: "Voice %.2f s → %.2f s, pitch unchanged%@.", was, refSeconds,
                                 phraseSongStart != nil ? ", lined up with the singer" : "")
            } catch {
                message = "Couldn't change the length: \(error.localizedDescription)"
            }
        }
    }

    /// Brings back the take as recorded (as an edit, so it can be undone).
    func revertToRecording() {
        guard hasRecordingKept, var original = try? EditableAudio.load(TakeOriginals.url(for: takeURL)) else { return }
        if let takeSongStart, let first = TakeOriginals.originalSongStart(of: takeURL) {
            original.timelineStart = first - takeSongStart
        }
        apply("Revert to Recording", original, keepSelection: false)
    }

    var undoName: String? { history.undoName }
    var redoName: String? { history.redoName }
    /// Edit ▸ Undo / Redo (and the footer buttons) go through the undo
    /// manager, which calls back into the version history.
    func undo() {
        if let undoManager, undoManager.canUndo { undoManager.undo() } else { undoStep() }
    }

    func redo() {
        if let undoManager, undoManager.canRedo { undoManager.redo() } else { redoStep() }
    }

    private func undoStep() {
        guard let name = history.undoName else { return }
        stop(); history.undo(); clampSelection()
        registerStep(undo: false, name: name)
    }

    private func redoStep() {
        guard let name = history.redoName else { return }
        stop(); history.redo(); clampSelection()
        registerStep(undo: true, name: name)
    }

    /// Registers the opposite step (an undo after an edit or redo, a redo
    /// while undoing: the manager files it by when it's registered).
    private func registerStep(undo: Bool, name: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated { if undo { editor.undoStep() } else { editor.redoStep() } }
        }
        undoManager.setActionName(name)
    }

    /// The sheet is closing: its steps go with it.
    func forgetUndoSteps() { undoManager?.removeAllActions(withTarget: self) }

    func selectAll() { selection = 0 ... audio.duration }

    // MARK: Playback

    /// Plays the selection (or from `from`, or the whole take).
    func play(from start: TimeInterval? = nil) {
        if isPlaying { stop(); return }
        let range: Range<Int>
        if let start { range = audio.frame(at: start) ..< audio.frameCount }
        else if hasSelection { range = target }
        else { range = 0 ..< audio.frameCount }
        guard range.count > 0, let buffer = audio.trimmed(to: range).buffer() else { return }
        do {
            try engine.play(buffer: buffer)
            playingFrom = Double(range.lowerBound) / audio.sampleRate
        } catch {
            message = "Couldn't play: \(error.localizedDescription)"
        }
    }

    func stop() {
        guard isPlaying else { return }
        playingFrom = nil
        engine.stopPlayback()
    }

    /// Called when the engine finishes on its own.
    func playbackFinished() {
        guard isPlaying else { return }
        playingFrom = nil
        if loop, hasSelection { play() }
    }
}
