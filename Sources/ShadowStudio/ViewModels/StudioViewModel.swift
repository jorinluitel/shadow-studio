import AVFoundation
import Foundation
import Observation
import StudioCore
#if os(macOS)
import AppKit
#endif

@MainActor
@Observable
final class StudioViewModel {
    enum TransportState: Equatable {
        case idle
        case playingReference
        case recording
        case playingTake(Int)

        var isPlayingTake: Bool { if case .playingTake = self { true } else { false } }
    }

    enum FileDialog: Identifiable {
        case importReference
        case openProject
        var id: Self { self }
    }

    /// What the last export wrote (master or one chapter) plus marker files.
    struct ExportResult {
        var summary: AudioExportService.Summary
        var markerFiles: [URL]
        var label: String
    }

    typealias PlaybackSpeed = AudioEngineManager.PlaybackSpeed

    // MARK: State

    private(set) var session: ProjectSession? {
        didSet {
            if oldValue?.outputDirectoryURL != session?.outputDirectoryURL { myVoiceProjectChanged() }
        }
    }
    private(set) var activeIndex = 0 {
        didSet { if activeIndex != oldValue { activeClipChanged() } }
    }
    private(set) var transport: TransportState = .idle

    var speed: PlaybackSpeed = .normal {
        didSet { audio.setSpeed(speed) }
    }
    var autoAdvance = true {
        didSet { UserDefaults.standard.set(autoAdvance, forKey: Keys.autoAdvance) }
    }
    var slicerSettings = SlicerSettings()
    var exportOptions = StudioViewModel.defaultExportOptions {
        didSet { Self.save(exportOptions, key: Keys.exportOptions) }
    }
    /// Marker and subtitle files written next to each export. None by default.
    var markerFormats: Set<MarkerExportService.Format> = [] {
        didSet { Self.save(markerFormats, key: Keys.markerFormats) }
    }
    var resolveSettings = MarkerExportService.ResolveSettings() {
        didSet { Self.save(resolveSettings, key: Keys.resolveSettings) }
    }

    private(set) var isSlicing = false
    private(set) var sliceProgress: Double = 0
    /// While a full song is being separated into singer and music (0…1).
    private(set) var splitProgress: Double?
    private(set) var songSplitterInstalled = SongSplitter.isInstalled
    private(set) var songSplitterSetupStep: (step: Int, total: Int, text: String)?
    private(set) var songSplitterSetupError: String?
    private(set) var songSplitterDiskSize: Int64?
    private(set) var isExporting = false
    private(set) var exportProgress: Double = 0
    private(set) var lastExport: ExportResult?

    var fileDialog: FileDialog? {
        didSet { if let fileDialog { lastFileDialog = fileDialog } }
    }
    /// The panel last asked for. SwiftUI clears `fileDialog` (through the
    /// presentation binding) before the panel's completion runs, so the
    /// completion reads this instead.
    private(set) var lastFileDialog: FileDialog = .importReference
    var alertMessage: String?

    let audio = AudioEngineManager()

    /// Waveform peaks and durations, cached per file path.
    private(set) var waveforms: [String: [Float]] = [:]
    private var waveformLoads: Set<String> = []
    private var durations: [String: TimeInterval] = [:]
    private var sliceTask: Task<Void, Never>?

    // MARK: Script, pitch and pronunciation (Milestone 2)

    let speech = TranscriptionService.shared
    /// Speech model setup (one-time download, then load from disk).
    private(set) var speechModel: TranscriptionService.ModelState
    private(set) var isGeneratingScripts = false
    private var scriptTask: Task<Void, Never>?
    /// Last script-generation problem, shown on the teleprompter card.
    private(set) var scriptError: String?
    /// Take file names being checked right now.
    private(set) var evaluatingTakes: Set<String> = []
    /// The most recent take's result, shown briefly in the deck.
    private(set) var lastTakeResult: (clipIndex: Int, accuracy: Double)?
    private var pitchLoads: Set<String> = []
    /// The script editor is open; single-key shortcuts are switched off so you can type.
    var isEditingScript = false

    // MARK: Script projects (Milestone 3)

    /// The "New Script Project" sheet is open.
    var isShowingNewScript = false
    /// Karaoke pace for script projects (words per minute at [normal]).
    var scriptWPM: Double = StyleProfileService.baselineWPM {
        didSet { UserDefaults.standard.set(scriptWPM, forKey: Keys.scriptWPM) }
    }
    /// Set the karaoke pace from your own clear takes (after 3).
    var matchMyPace = true {
        didSet {
            UserDefaults.standard.set(matchMyPace, forKey: Keys.matchMyPace)
            if matchMyPace { updateLearnedPace() }
        }
    }
    /// Reads the current line aloud (R in script projects).
    let speaker = LineSpeaker()
    /// Phrase the voice is reading, so its words can light up.
    private(set) var speakingClipIndex: Int?
    private(set) var spokenLine: LineSpeaker.SpokenLine?
    /// The voice is being rendered (a moment before it plays).
    private(set) var isPreparingSpeech = false
    private var speechTask: Task<Void, Never>?
    /// Coaching note for the take shown, keyed by take file name.
    private(set) var coachingNotes: [String: DeliveryCoach.Note] = [:]

    // MARK: Script editing

    /// The "Edit Script" sheet is open.
    var isShowingEditScript = false
    /// The export settings sheet is open.
    var isShowingExport = false

    // MARK: Audio devices

    #if os(macOS)
    private(set) var inputDevices: [AudioDeviceService.Device] = []
    private(set) var outputDevices: [AudioDeviceService.Device] = []
    /// Chosen microphone (device UID); nil = system default.
    var inputDeviceUID: String? {
        didSet {
            UserDefaults.standard.set(inputDeviceUID, forKey: Keys.inputDevice)
            audio.inputDeviceUID = inputDeviceUID
        }
    }
    /// Chosen speakers or headphones (device UID); nil = system default.
    var outputDeviceUID: String? {
        didSet {
            UserDefaults.standard.set(outputDeviceUID, forKey: Keys.outputDevice)
            audio.outputDeviceUID = outputDeviceUID
        }
    }
    @ObservationIgnored private var deviceListener: Any?
    #endif

    // MARK: Hands-free

    enum HandsFreePhase: Equatable {
        case off
        /// Playing the reference (or reading the line aloud) before listening.
        case cue
        /// Recording; stops when you've been quiet for `handsFreeSilence`.
        case listening
        case paused
    }

    private(set) var handsFree: HandsFreePhase = .off
    /// Speech has been heard in the take being recorded.
    private(set) var handsFreeHeardSpeech = false
    /// Why hands-free paused or stopped, shown in its bar.
    private(set) var handsFreeMessage: String?
    /// Takes recorded since hands-free started.
    private(set) var handsFreeTakeCount = 0
    /// Seconds of quiet that end a take.
    var handsFreeSilence: Double = 1.2 {
        didSet { UserDefaults.standard.set(handsFreeSilence, forKey: Keys.handsFreeSilence) }
    }
    /// Script projects: the Mac reads each line before you do.
    var handsFreeReadAloud = false {
        didSet { UserDefaults.standard.set(handsFreeReadAloud, forKey: Keys.handsFreeReadAloud) }
    }
    /// Move past phrases that already have a take.
    var handsFreeSkipRecorded = true {
        didSet { UserDefaults.standard.set(handsFreeSkipRecorded, forKey: Keys.handsFreeSkipRecorded) }
    }
    /// Songs: no guide singer while recording through the Mac's own
    /// speakers, so the mic doesn't record it into your take.
    var muteGuideOnSpeakers = true {
        didSet {
            UserDefaults.standard.set(muteGuideOnSpeakers, forKey: Keys.muteGuideOnSpeakers)
            if transport == .recording, let info = song { audio.setStemVolumes([recordingGuideLevel(info), info.backingLevel]) }
        }
    }
    private var detector = SpeechEndDetector()
    /// Bumped whenever hands-free changes step, so late callbacks are ignored.
    private var handsFreeToken = 0
    /// Hands-free is moving to the next phrase itself (not a manual move).
    private var handsFreeIsNavigating = false
    var isHandsFree: Bool { handsFree != .off }

    // MARK: Fix loop (Milestone 5)

    enum FixPhase: Equatable {
        case off
        /// Playing the stretch (or the Mac voice reading it).
        case cue
        /// Recording your attempt; stops when you go quiet.
        case listening
        /// Checking the attempt.
        case checking
        /// Showing what was wrong before the next round.
        case result
        /// Passed; a moment before moving on.
        case passed
        case paused
        /// "Ask me each time": waiting for a choice.
        case choosing
        /// Making the patched take.
        case patching
        /// Finished; the bar closes by itself.
        case done
    }

    private(set) var fix: FixPhase = .off
    private(set) var fixSections: [FixLoop.Section] = []
    private(set) var fixSectionIndex = 0
    /// The latest attempt's result.
    private(set) var fixVerdict: FixLoop.Verdict?
    /// Attempts at the current stretch.
    private(set) var fixRound = 0
    private(set) var fixMessage: String?
    private(set) var fixHeardSpeech = false
    /// Pitch of the stretch being fixed, from 0 (reference or Mac voice).
    private(set) var fixReferencePitch: [PitchPoint] = []
    /// Word timings of the stretch being fixed, from 0.
    private(set) var fixReferenceWords: [TimedWord] = []
    private(set) var fixAttemptPitch: [PitchPoint] = []
    /// Words ⌘-clicked to practise (script indices of the phrase on screen).
    private(set) var fixSelection: Set<Int> = []
    /// What happens once every stretch passes.
    var fixAfterPass: FixLoop.AfterPass = .practiceOnly {
        didSet { UserDefaults.standard.set(fixAfterPass.rawValue, forKey: Keys.fixAfterPass) }
    }
    var isFixing: Bool { fix != .off }
    var fixSection: FixLoop.Section? { fixSections.indices.contains(fixSectionIndex) ? fixSections[fixSectionIndex] : nil }
    /// Passing attempts, kept for "Patch into my take".
    @ObservationIgnored private var fixPasses: [(section: FixLoop.Section, url: URL)] = []
    @ObservationIgnored private var fixAttemptURL: URL?
    @ObservationIgnored private var fixRecordingLive = false
    @ObservationIgnored private var fixSpoken: LineSpeaker.SpokenLine?
    @ObservationIgnored private var fixToken = 0
    @ObservationIgnored private var fixIsNavigating = false
    /// Reads the stretch aloud in script projects (its own voice, so Read Aloud isn't cut off).
    @ObservationIgnored private let fixSpeaker = LineSpeaker()
    /// Records the whole phrase once (after a pass), then stops.
    @ObservationIgnored private var handsFreeSingle = false

    // MARK: Pitch reference for script projects

    /// The Mac voice reading a line: its pitch and word timings, the
    /// reference for the pitch views in script projects.
    struct VoiceReference {
        var text: String
        var pitch: [PitchPoint]
        var words: [TimedWord]
        var duration: TimeInterval
    }

    private(set) var voiceReferences: [UUID: VoiceReference] = [:]

    // MARK: Reference in my voice (Milestone 7)

    /// R plays the reference re-voiced in your voice (songs and recordings).
    var useMyVoice = false {
        didSet { UserDefaults.standard.set(useMyVoice, forKey: Keys.useMyVoice) }
    }
    /// The converter is installed (Settings ▸ My Voice).
    private(set) var myVoiceInstalled = MyVoiceHelper.isInstalled
    /// Setting up the converter: step, total, what it's doing.
    private(set) var myVoiceSetupStep: (step: Int, total: Int, text: String)?
    private(set) var myVoiceSetupError: String?
    /// Bytes the converter takes on disk (filled in by Settings).
    private(set) var myVoiceDiskSize: Int64?
    /// Your voice sample for the open project.
    private(set) var myVoiceSample: MyVoice.Sample?
    /// Seconds of your takes available when there's too little for a sample.
    private(set) var myVoiceShortBy: TimeInterval?
    /// Phrases being converted now.
    private(set) var myVoiceConverting: Set<Int> = []
    private(set) var myVoiceError: String?
    /// Seconds the last conversion took, and the phrase's length.
    private(set) var myVoiceLastTiming: (seconds: Double, length: Double)?
    private(set) var isBuildingMyVoiceSample = false
    private var myVoiceJobs: [String: Task<URL?, Never>] = [:]
    /// The phrase R was pressed on while it was still being converted.
    private var myVoicePlayWhenReady: Int?
    /// Where your voice comes from: your recording (every project) or each project's takes.
    var myVoiceSource: MyVoice.Source = .recorded {
        didSet {
            UserDefaults.standard.set(myVoiceSource.rawValue, forKey: Keys.myVoiceSource)
            if oldValue != myVoiceSource { myVoiceProjectChanged() }
        }
    }
    /// Your recording of you reading (Settings ▸ My Voice), if made.
    private(set) var recordedVoiceSample: MyVoice.Sample? = MyVoice.recordedStore.loadSample()
    /// Recording your voice sample now.
    private(set) var isRecordingVoiceSample = false
    /// What happened with the last voice-sample recording.
    var voiceSampleMessage: (text: String, ok: Bool)?
    private var voiceSampleURL: URL?
    /// A new recording of you, held until you choose to use it.
    private(set) var pendingVoiceRecording: URL?
    private var voiceSampleAutoStop: Task<Void, Never>?
    /// "Make all in my voice": how far it's got.
    private(set) var myVoiceBatch: (done: Int, total: Int, failed: Int, secondsLeft: Double?)?
    private var myVoiceBatchTask: Task<[Int: URL]?, Never>?
    /// Export the phrases in your voice instead of your takes.
    var exportInMyVoice = UserDefaults.standard.bool(forKey: Keys.exportInMyVoice) {
        didSet { UserDefaults.standard.set(exportInMyVoice, forKey: Keys.exportInMyVoice) }
    }

    // MARK: Song projects (Milestone 6)

    /// The "New Song Project" sheet is open.
    var isShowingNewSong = false
    /// The take open in the waveform editor.
    var takeEditor: TakeEditorModel? {
        didSet { if oldValue !== takeEditor { oldValue?.forgetUndoSteps() } }
    }
    /// The take waiting for "Move to Trash?" in the takes inspector.
    var takeToDelete: Int?
    /// The voice-sample recorder sheet is open (from the My Voice bar or Settings).
    var isShowingVoiceSample = false

    // MARK: Window, menus and undo

    /// The main window's undo manager (Edit ▸ Undo for take and style changes).
    @ObservationIgnored weak var undoManager: UndoManager?

    /// A sheet, dialog or alert is up over the main window, so the menu
    /// commands (and their single-key shortcuts) step aside for it.
    var isModalOpen: Bool {
        isShowingNewScript || isShowingEditScript || isShowingExport || isShowingNewSong
            || takeEditor != nil || takeToDelete != nil || isShowingVoiceSample
            || fileDialog != nil || alertMessage != nil || isSlicing
    }

    /// Projects opened recently, newest first (File ▸ Open Recent and the welcome screen).
    private(set) var recentProjects: [URL] = StudioViewModel.loadRecentProjects()

    private static func loadRecentProjects() -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: Keys.recentProjects) ?? []
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.appending(path: ProjectSession.fileName).path) }
    }

    private func noteRecentProject(_ path: String) {
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        recentProjects = Array(([url] + recentProjects.filter { $0.standardizedFileURL != url }).prefix(10))
        UserDefaults.standard.set(recentProjects.map(\.path), forKey: Keys.recentProjects)
    }

    func clearRecentProjects() {
        recentProjects = []
        UserDefaults.standard.removeObject(forKey: Keys.recentProjects)
    }

    /// The Export sheet has something to export (the menu item, the
    /// inspector button and the sheet agree).
    var canExport: Bool {
        guard hasSession, !isExporting else { return false }
        if isSongProject { return songExportableCount > 0 }
        return completedCount > 0 || (exportInMyVoice && myVoiceInstalled)
    }

    /// Work that quitting would cut short, for the "Quit anyway?" alert.
    var unfinishedWork: String? {
        if isExporting { return "An export is still running. Quitting stops it, and the unfinished file is removed." }
        if isSlicing { return (splitProgress != nil ? "The song is still being separated" : "The reference is still being cut into phrases") + ". Quitting stops it, and the new project isn't made." }
        if myVoiceBatch != nil { return "Phrases are still being made in your voice. Quitting stops it; the ones already made are kept." }
        if myVoiceSetupStep != nil { return "My Voice is still being set up. Quitting stops it; you can set it up again later." }
        if songSplitterSetupStep != nil { return "The song splitter is still being set up. Quitting stops it; you can set it up again later." }
        if takeEditor?.isEdited == true { return "Your edits to a take aren't saved. Quitting discards them." }
        return nil
    }
    /// Song time of the take being recorded's first sample (once the backing started).
    private(set) var liveSongStart: TimeInterval?
    /// Where the backing started for the take being recorded (song seconds).
    private(set) var liveSongPlayFrom: TimeInterval?
    /// Song time a sung take's playback (over the backing) started from.
    var takePlayFrom: TimeInterval?
    /// The last song export.
    private(set) var lastSongExport: SongMixer.Result?
    /// What the recogniser heard in each phrase (anchors for the lyrics).
    @ObservationIgnored private var songHeard: [UUID: [TimedWord]] = [:]
    /// Seconds of backing before each phrase when recording.
    static let songCountIn: TimeInterval = 1.5
    @ObservationIgnored private var voiceLoads: Set<UUID> = []
    @ObservationIgnored private let voiceSpeaker = LineSpeaker()

    private enum Keys {
        static let fixAfterPass = "fixAfterPass"
        static let lastProject = "lastProjectPath"
        static let recentProjects = "recentProjects"
        static let autoAdvance = "autoAdvance"
        static let scriptWPM = "scriptWPM"
        static let matchMyPace = "matchMyPace"
        static let exportOptions = "exportOptions"
        static let exportInMyVoice = "exportInMyVoice"
        static let markerFormats = "markerFormats"
        static let resolveSettings = "resolveSettings"
        static let inputDevice = "inputDeviceUID"
        static let outputDevice = "outputDeviceUID"
        static let handsFreeSilence = "handsFreeSilence"
        static let handsFreeReadAloud = "handsFreeReadAloud"
        static let handsFreeSkipRecorded = "handsFreeSkipRecorded"
        static let muteGuideOnSpeakers = "muteGuideOnSpeakers"
        static let useMyVoice = "useMyVoice"
        static let myVoiceSource = "myVoiceSource"
    }

    /// Exports trim the silence around each take unless you switch it off.
    private static var defaultExportOptions: AudioExportService.Options {
        var o = AudioExportService.Options()
        o.trimSilence = true
        return o
    }

    private static func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    init() {
        speechModel = TranscriptionService.shared.isModelDownloaded ? .loading : .notDownloaded
        useMyVoice = UserDefaults.standard.bool(forKey: Keys.useMyVoice)
        if let raw = UserDefaults.standard.string(forKey: Keys.myVoiceSource), let source = MyVoice.Source(rawValue: raw) {
            myVoiceSource = source
        }
        if UserDefaults.standard.object(forKey: Keys.autoAdvance) != nil {
            autoAdvance = UserDefaults.standard.bool(forKey: Keys.autoAdvance)
        }
        let defaults = UserDefaults.standard
        let wpm = defaults.double(forKey: Keys.scriptWPM)
        if wpm >= 100, wpm <= 200 { scriptWPM = wpm }
        if defaults.object(forKey: Keys.matchMyPace) != nil { matchMyPace = defaults.bool(forKey: Keys.matchMyPace) }
        if let o = Self.load(AudioExportService.Options.self, key: Keys.exportOptions) { exportOptions = o }
        if let f = Self.load(Set<MarkerExportService.Format>.self, key: Keys.markerFormats) { markerFormats = f }
        if let r = Self.load(MarkerExportService.ResolveSettings.self, key: Keys.resolveSettings) { resolveSettings = r }
        let silence = defaults.double(forKey: Keys.handsFreeSilence)
        if silence >= 0.5, silence <= 4 { handsFreeSilence = silence }
        handsFreeReadAloud = defaults.bool(forKey: Keys.handsFreeReadAloud)
        if defaults.object(forKey: Keys.handsFreeSkipRecorded) != nil { handsFreeSkipRecorded = defaults.bool(forKey: Keys.handsFreeSkipRecorded) }
        if defaults.object(forKey: Keys.muteGuideOnSpeakers) != nil { muteGuideOnSpeakers = defaults.bool(forKey: Keys.muteGuideOnSpeakers) }
        audio.onPlaybackFinished = { [weak self] in
            guard let self else { return }
            if let editor = self.takeEditor, editor.isPlaying {
                editor.playbackFinished()
                return
            }
            self.speakingClipIndex = nil
            self.spokenLine = nil
            if self.transport != .recording { self.transport = .idle }
            if self.handsFree == .cue { self.listenSoon() }
            if self.fix == .cue { self.fixListenSoon() }
            if self.transport == .recording, self.isSongProject, self.liveSongStart != nil {
                self.stopRecording(advance: self.autoAdvance)
            }
        }
        audio.onInputLevel = { [weak self] db, time in
            self?.handsFreeLevel(db, at: time)
            self?.fixLevel(db, at: time)
        }
        if let raw = defaults.string(forKey: Keys.fixAfterPass), let choice = FixLoop.AfterPass(rawValue: raw) { fixAfterPass = choice }
        #if os(macOS)
        inputDeviceUID = defaults.string(forKey: Keys.inputDevice)
        outputDeviceUID = defaults.string(forKey: Keys.outputDevice)
        refreshDevices()
        deviceListener = AudioDeviceService.observeChanges { [weak self] in
            Task { @MainActor in self?.refreshDevices() }
        }
        #endif
        #if os(macOS)
        // Posted on the main thread just before exit (⌘Q or closing the last
        // window); save any take in progress.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareForQuit() }
        }
        #endif
    }

    // MARK: Derived

    var clips: [PhraseClip] { session?.clips ?? [] }
    var activeClip: PhraseClip? { clips.indices.contains(activeIndex) ? clips[activeIndex] : nil }
    var hasSession: Bool { session != nil }
    var canGoNext: Bool { activeIndex + 1 < clips.count }
    var canGoPrevious: Bool { activeIndex > 0 }
    var completedCount: Int { session?.completedCount ?? 0 }
    var isRecording: Bool { transport == .recording }
    /// Phrases whose chosen take scored under 85%.
    var needsWorkCount: Int { clips.reduce(0) { $0 + ($1.status.needsWork ? 1 : 0) } }

    /// Status shown in the list: scored status, or "checking" while a take is being checked.
    func displayStatus(of clip: PhraseClip) -> PhraseStatus? {
        if let take = clip.selectedTakeURL, isEvaluating(take) { return nil }
        return clip.status
    }

    /// Moves to the next phrase (after this one, wrapping) that needs a retake or a listen.
    func jumpToNextNeedingWork() {
        let all = clips
        guard !all.isEmpty else { return }
        for offset in 1...all.count {
            let i = (activeIndex + offset) % all.count
            if all[i].status.needsWork { select(i); return }
        }
    }

    /// ⌘J — the next phrase (after this one, wrapping) with no take yet.
    func jumpToNextUnrecorded() {
        let all = clips
        guard !all.isEmpty else { return }
        for offset in 1...all.count {
            let i = (activeIndex + offset) % all.count
            if all[i].userTakes.isEmpty { select(i); return }
        }
    }

    var isScriptProject: Bool { session?.isScriptProject ?? false }
    var isSongProject: Bool { session?.isSongProject ?? false }
    var song: SongInfo? { session?.song }
    var hasChapters: Bool { session?.hasChapters ?? false }
    var chapters: [Chapter] { session?.chapters ?? [] }

    /// Karaoke speed for a phrase: your WPM × its style's multiplier.
    func scriptPace(for clip: PhraseClip) -> Double { scriptWPM * clip.deliveryStyle.sweepMultiplier }

    /// How long a script phrase should take at your pace.
    func estimatedDuration(of clip: PhraseClip) -> TimeInterval {
        clip.duration * StyleProfileService.baselineWPM / scriptPace(for: clip)
    }

    /// Estimated read time of phrases (script projects: at your pace; audio: the reference length).
    func estimatedDuration(ofClips indices: [Int]) -> TimeInterval {
        let all = clips
        return indices.reduce(0) { sum, i in
            guard all.indices.contains(i) else { return sum }
            return sum + (isScriptProject ? estimatedDuration(of: all[i]) : all[i].duration)
        }
    }

    /// Coaching note for the take shown (script and audio projects, once pace is measured).
    var displayedCoachingNote: DeliveryCoach.Note? {
        guard let name = displayedTakeName else { return nil }
        if let note = coachingNotes[name] { return note }
        guard let clip = activeClip, let e = clip.takeEvaluations[name] else { return nil }
        return DeliveryCoach.note(
            wordsPerMinute: e.wordsPerMinute, loudnessDB: e.loudnessDB, style: e.style ?? clip.deliveryStyle,
            baseline: DeliveryCoach.baseline(from: clips, excludingTake: name)
        )
    }

    var transcribedCount: Int { clips.reduce(0) { $0 + ($1.isTranscribed ? 1 : 0) } }
    var speechModelOnDisk: Bool { speech.isModelDownloaded }

    /// Seconds into the reference phrase the karaoke highlight should be at:
    /// the playback position while the reference plays, or the speaker's
    /// timing (scaled by the practice speed) while recording.
    var karaokeTime: TimeInterval? {
        if isFixing { return fixKaraokeTime }
        switch transport {
        case .playingReference:
            guard isScriptProject else { return audio.playbackTime }
            // The Mac voice reading the line: light the word it's on.
            if speakingClipIndex == activeIndex, let clip = activeClip, let line = spokenLine,
               let i = line.wordIndex(at: audio.playbackTime), clip.words.indices.contains(i) {
                return clip.words[i].startTime + 0.01
            }
            return nil
        case .recording:
            if isSongProject {
                guard let from = liveSongPlayFrom, let clip = activeClip, audio.isPlaying else { return nil }
                return audio.playbackTime + from - clip.startTime
            }
            if isScriptProject, let clip = activeClip {
                // Word timings are laid out at the baseline pace; sweep at yours.
                return audio.recordedDuration * scriptPace(for: clip) / StyleProfileService.baselineWPM
            }
            return audio.recordedDuration * Double(speed.rawValue)
        default:
            return nil
        }
    }

    /// The take whose result the teleprompter shows: the selected take.
    var displayedTakeName: String? { activeClip?.selectedTakeURL?.lastPathComponent }
    var displayedEvaluation: TakeEvaluation? {
        guard let clip = activeClip, let name = displayedTakeName else { return nil }
        return clip.takeEvaluations[name]
    }

    func duration(of url: URL) -> TimeInterval? {
        if let d = durations[url.path] { return d }
        let d = StudioAudioFormat.duration(of: url)
        durations[url.path] = d
        return d
    }

    /// Cached peaks for `url`; starts loading them on first request.
    func waveform(for url: URL?) -> [Float]? {
        guard let url else { return nil }
        if let w = waveforms[url.path] { return w }
        loadWaveform(url)
        return nil
    }

    private func loadWaveform(_ url: URL) {
        let key = url.path
        guard !waveformLoads.contains(key) else { return }
        waveformLoads.insert(key)
        Task {
            let peaks = (try? await WaveformSampler.peaks(of: url, bucketCount: 360)) ?? []
            waveforms[key] = peaks
            waveformLoads.remove(key)
        }
    }

    // MARK: - Projects

    func restoreLastProject() {
        guard session == nil, !isSlicing, let path = UserDefaults.standard.string(forKey: Keys.lastProject) else { return }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.appending(path: ProjectSession.fileName).path) else { return }
        openProject(at: dir, quiet: true)
    }

    func openProject(at directory: URL, quiet: Bool = false) {
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        do {
            // Accept the project folder, its session.json, or a folder inside it (reference/, takes/…).
            var folder = directory
            if folder.lastPathComponent == ProjectSession.fileName { folder.deleteLastPathComponent() }
            let fm = FileManager.default
            if !fm.fileExists(atPath: folder.appending(path: ProjectSession.fileName).path),
               fm.fileExists(atPath: folder.deletingLastPathComponent().appending(path: ProjectSession.fileName).path) {
                folder.deleteLastPathComponent()
            }
            guard fm.fileExists(atPath: folder.appending(path: ProjectSession.fileName).path) else {
                if !quiet { alertMessage = "“\(directory.lastPathComponent)” isn't a Shadow Studio project. Choose a folder inside Documents ▸ Shadow Studio (it has a session.json)." }
                return
            }
            var loaded = try ProjectSession.load(from: folder)
            // "Recorded" follows the takes on disk; older or hand-edited
            // sessions can disagree, which threw the counts off.
            let before = loaded.clips.map(\.isCompleted)
            for i in loaded.clips.indices { loaded.clips[i].normalizeTakeSelection() }
            if loaded.clips.map(\.isCompleted) != before { try? loaded.save() }
            // An export interrupted by quitting leaves a half-written file.
            let exports = (try? FileManager.default.contentsOfDirectory(at: loaded.exportsDirectory, includingPropertiesForKeys: nil)) ?? []
            for file in exports where file.lastPathComponent.hasSuffix(".partial.wav") {
                try? FileManager.default.removeItem(at: file)
            }
            stopAll()
            stopGeneratingScripts()
            coachingNotes = [:]
            clearProjectState()
            session = loaded
            slicerSettings = loaded.slicerSettings
            activeIndex = loaded.clips.firstIndex { !$0.isCompleted } ?? 0
            activeClipChanged()
            UserDefaults.standard.set(loaded.outputDirectoryURL.path, forKey: Keys.lastProject)
            noteRecentProject(loaded.outputDirectoryURL.path)
            updateLearnedPace()
            // Carry on with a script that was started before.
            if loaded.clips.contains(where: \.isTranscribed), loaded.clips.contains(where: { !$0.isTranscribed }) {
                generateScripts()
            }
        } catch {
            if !quiet { alertMessage = "Couldn't open project: \(error.localizedDescription)" }
        }
    }

    func closeProject() {
        stopAll()
        coachingNotes = [:]
        stopGeneratingScripts()
        session = nil
        activeIndex = 0
        clearProjectState()
        UserDefaults.standard.removeObject(forKey: Keys.lastProject)
    }

    /// What belongs to the open project only: its last export and undo steps.
    private func clearProjectState() {
        lastExport = nil
        lastSongExport = nil
        lastTakeResult = nil
        undoManager?.removeAllActions(withTarget: self)
    }

    /// A file or folder dropped on the window (or the Dock icon): a project
    /// folder opens, an audio file is imported as a new reference project.
    func openDropped(_ url: URL) {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            openProject(at: url)
            return
        }
        let type = UTType(filenameExtension: url.pathExtension)
        guard let type, AudioSlicerService.supportedTypes.contains(where: { type.conforms(to: $0) }) else {
            alertMessage = "“\(url.lastPathComponent)” isn't an audio file. Drop a WAV, MP3, M4A or AAC recording, or a project folder."
            return
        }
        importReference(url)
    }

    /// Creates a project folder for `sourceURL` and slices it into phrases.
    func importReference(_ sourceURL: URL) {
        guard !isSlicing else { return }
        if (try? sourceURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            // A project folder picked in the import panel: open it instead.
            openProject(at: sourceURL)
            return
        }
        stopAll()
        stopGeneratingScripts()
        let name = sourceURL.deletingPathExtension().lastPathComponent
        let directory: URL
        do {
            directory = try Self.newProjectDirectory(named: name)
        } catch {
            alertMessage = "Couldn't create the project folder: \(error.localizedDescription)"
            return
        }
        var newSession = ProjectSession(
            name: name, sourceAudioURL: sourceURL, outputDirectoryURL: directory, slicerSettings: slicerSettings
        )
        isSlicing = true
        sliceProgress = 0
        sliceTask = Task {
            let scoped = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if scoped { sourceURL.stopAccessingSecurityScopedResource() }
                isSlicing = false
            }
            do {
                try newSession.createDirectories()
                let job = AudioSlicerService().slice(
                    sourceURL: sourceURL,
                    outputDirectory: newSession.referenceDirectory,
                    settings: slicerSettings
                )
                for await p in job.progress { sliceProgress = p }
                let result = try await job.value
                newSession.clips = result.clips
                newSession.slicerSettings = result.settings  // records the chosen threshold
                try newSession.save()
                session = newSession
                activeIndex = 0
                activeClipChanged()
                lastExport = nil
                UserDefaults.standard.set(directory.path, forKey: Keys.lastProject)
                noteRecentProject(directory.path)
                generateScripts()
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: directory)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                alertMessage = error.localizedDescription
            }
        }
    }

    func cancelSlicing() { sliceTask?.cancel() }

    /// Creates a script project: the text is saved as script.md beside
    /// session.json, and each sentence becomes a phrase to record.
    func createScriptProject(title: String, script: String) {
        let parsed = StyleProfileService.parse(script)
        guard !parsed.sentences.isEmpty else {
            alertMessage = "The script has no sentences to record."
            return
        }
        stopAll()
        stopGeneratingScripts()
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "Untitled Script" : trimmed.replacingOccurrences(of: "/", with: "-")
        do {
            let directory = try Self.newProjectDirectory(named: name)
            var s = ProjectSession(
                name: name,
                sourceAudioURL: directory.appending(path: ProjectSession.scriptFileName),
                outputDirectoryURL: directory,
                clips: StyleProfileService.makeClips(from: parsed),
                kind: .script
            )
            try s.createDirectories()
            try script.write(to: s.scriptFileURL, atomically: true, encoding: .utf8)
            try s.save()
            session = s
            coachingNotes = [:]
            lastExport = nil
            activeIndex = 0
            activeClipChanged()
            UserDefaults.standard.set(directory.path, forKey: Keys.lastProject)
            noteRecentProject(directory.path)
            isShowingNewScript = false
        } catch {
            alertMessage = "Couldn't create the script project: \(error.localizedDescription)"
        }
    }

    /// Called just before the app quits: a take in progress is stopped and
    /// saved (otherwise its WAV header is never written and it's lost).
    func prepareForQuit() {
        finishRecordingIfNeeded()
        audio.stopPlayback()
    }

    static func projectsRoot() throws -> URL {
        let docs = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return docs.appending(path: "Shadow Studio", directoryHint: .isDirectory)
    }

    private static func newProjectDirectory(named name: String) throws -> URL {
        let root = try projectsRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var candidate = root.appending(path: name, directoryHint: .isDirectory)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appending(path: "\(name) \(n)", directoryHint: .isDirectory)
            n += 1
        }
        return candidate
    }

    private func persist() {
        guard var s = session else { return }
        do { try s.save() } catch { alertMessage = "Couldn't save progress: \(error.localizedDescription)" }
        session = s
    }

    // MARK: - Navigation

    func select(_ index: Int) {
        guard clips.indices.contains(index), index != activeIndex else { return }
        if isHandsFree, !handsFreeIsNavigating { pauseHandsFree(message: nil) }
        if isFixing { stopFix() }
        finishRecordingIfNeeded()
        stopPlayback()
        activeIndex = index
    }

    func nextPhrase() { select(activeIndex + 1) }
    func previousPhrase() { select(activeIndex - 1) }

    // MARK: - Transport

    /// R — play / stop the reference phrase.
    func toggleReference() {
        if isHandsFree { pauseHandsFree(message: nil) }
        if isFixing { pauseFix(message: nil) }
        if transport == .playingReference || isPreparingSpeech { stopPlayback(); return }
        finishRecordingIfNeeded()
        playReference()
    }

    /// R in a script project: the Mac reads the line aloud (offline voice),
    /// through the speakers chosen in Settings.
    func speakCurrentLine() {
        guard let clip = activeClip, !clip.transcriptText.isEmpty else { return }
        stopPlayback()
        let index = activeIndex
        isPreparingSpeech = true
        speechTask = Task {
            let line = await renderScriptLine(clip)
            guard !Task.isCancelled, activeIndex == index else { return }
            // "My voice": the Mac's reading, re-voiced in your voice (same length, so the karaoke timings hold).
            var mine: URL?
            if let line, useMyVoice, myVoiceInstalled {
                let cached = myVoiceLineURL(line) != nil
                if !cached, handsFree == .cue { handsFreeMessage = "Making line \(index + 1) in your voice…" }
                mine = await myVoiceLine(line, index: index)
                if handsFree == .cue { handsFreeMessage = nil }
                guard !Task.isCancelled, activeIndex == index else { return }
                prefetchMyVoiceLines(after: index)
            }
            isPreparingSpeech = false
            speechTask = nil
            guard let line else {
                if handsFree == .cue { listenSoon() }
                return
            }
            do {
                if let mine { try audio.play(url: mine) } else { try audio.play(buffer: line.buffer) }
                spokenLine = line
                speakingClipIndex = index
                transport = .playingReference
            } catch {
                alertMessage = "Couldn't read the line aloud: \(error.localizedDescription)"
                if handsFree == .cue { listenSoon() }
            }
        }
    }

    private func stopSpeaking() {
        speechTask?.cancel()
        speechTask = nil
        isPreparingSpeech = false
        speakingClipIndex = nil
        spokenLine = nil
    }

    func playReference() {
        if isScriptProject { speakCurrentLine(); return }
        if useMyVoice, myVoiceApplies { playMyVoiceReference(); return }
        playOriginalReference()
    }

    /// The reference as recorded (the singer and backing in a song).
    func playOriginalReference() {
        if isSongProject { playSongPhrase(); return }
        guard let url = activeClip?.referenceClipURL else { return }
        do {
            try audio.play(url: url, speed: speed)
            transport = .playingReference
        } catch {
            alertMessage = "Couldn't play the reference: \(error.localizedDescription)"
        }
    }

    /// P — play / stop the selected take.
    func toggleSelectedTake() {
        if isHandsFree { pauseHandsFree(message: nil) }
        if isFixing { pauseFix(message: nil) }
        if transport.isPlayingTake { stopPlayback(); return }
        finishRecordingIfNeeded()
        guard let clip = activeClip, let i = clip.selectedTakeIndex ?? clip.userTakes.indices.last else { return }
        playTake(i)
    }

    func playTake(_ takeIndex: Int) {
        guard let clip = activeClip, clip.userTakes.indices.contains(takeIndex) else { return }
        if transport == .playingTake(takeIndex) { stopPlayback(); return }
        finishRecordingIfNeeded()
        takePlayFrom = nil
        if isSongProject, playSungTake(takeIndex, of: clip) { return }
        do {
            // Takes always play at natural speed so you hear yourself as recorded.
            try audio.play(url: clip.userTakes[takeIndex], speed: .normal)
            transport = .playingTake(takeIndex)
        } catch {
            alertMessage = "Couldn't play the take: \(error.localizedDescription)"
        }
    }

    /// Space — start / stop recording a take.
    func toggleRecording() {
        if isHandsFree { toggleHandsFreePause(); return }
        if isFixing { toggleFixPause(); return }
        if transport == .recording {
            stopRecording(advance: autoAdvance)
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        if isSongProject { startSongRecording(); return }
        guard let s = session, let clip = activeClip else { return }
        stopPlayback()
        stopSpeaking()
        let url = Self.nextTakeURL(for: clip, in: s.takesDirectory)
        let clipIndex = activeIndex
        transport = .recording
        Task {
            do {
                try await audio.startRecording(to: url)
                // Stopped (or moved on) while the mic was still starting up.
                guard transport == .recording, activeIndex == clipIndex else {
                    audio.stopRecording()
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                pendingTake = (url, clipIndex)
                // A mic that opens but sends nothing would leave the take (and hands-free) waiting forever.
                try? await Task.sleep(for: .seconds(3))
                if transport == .recording, pendingTake?.url == url, audio.recordedDuration == 0 {
                    let message = "No sound is coming from the microphone\(micName). Check it in Shadow Studio ▸ Settings."
                    if isHandsFree {
                        discardRecording()
                        pauseHandsFree(message: message)
                    } else {
                        discardRecording()
                        alertMessage = message
                    }
                }
            } catch {
                if transport == .recording { transport = .idle }
                alertMessage = error.localizedDescription
            }
        }
    }

    private var pendingTake: (url: URL, clipIndex: Int)?

    private func stopRecording(advance: Bool) {
        let seconds = audio.stopRecording()
        transport = .idle
        let songStart = liveSongStart
        if isSongProject {
            audio.stopPlayback()
            liveSongStart = nil
            liveSongPlayFrom = nil
        }
        guard let (url, clipIndex) = pendingTake else { return }
        pendingTake = nil
        // Discard accidental taps of the record key.
        guard seconds >= 0.3 else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard var s = session, s.clips.indices.contains(clipIndex) else { return }
        s.clips[clipIndex].userTakes.append(url)
        s.clips[clipIndex].selectedTakeIndex = s.clips[clipIndex].userTakes.count - 1
        s.clips[clipIndex].normalizeTakeSelection()
        if let songStart { s.clips[clipIndex].takeSongStarts[url.lastPathComponent] = songStart }
        session = s
        durations[url.path] = seconds
        persist()
        if s.isSongProject { evaluateSungTake(url: url, clipIndex: clipIndex) } else { evaluateTake(url: url, clipIndex: clipIndex) }
        if advance, canGoNext {
            activeIndex += 1
            // Script projects have no reference to play; the next line just waits for you.
            if !isScriptProject { playReference() }
        }
    }

    /// Saves a running take before another action takes over.
    private func finishRecordingIfNeeded() {
        if transport == .recording { stopRecording(advance: false) }
    }

    func stopPlayback() {
        stopSpeaking()
        audio.stopPlayback()
        if transport != .recording { transport = .idle }
    }

    private func stopAll() {
        if isHandsFree { stopHandsFree() }
        if isFixing { stopFix() }
        finishRecordingIfNeeded()
        stopPlayback()
    }

    private static func nextTakeURL(for clip: PhraseClip, in directory: URL) -> URL {
        var n = clip.userTakes.count + 1
        while true {
            let url = directory.appending(path: String(format: "phrase_%04d_take%02d.wav", clip.index + 1, n))
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    // MARK: - Takes

    func selectTake(_ takeIndex: Int) {
        guard var s = session, s.clips[activeIndex].userTakes.indices.contains(takeIndex) else { return }
        let previous = s.clips[activeIndex].selectedTakeIndex
        if previous != takeIndex, let previous {
            let clipIndex = activeIndex
            registerUndo("Use Take \(takeIndex + 1) for Export") { model in
                model.select(clipIndex)
                model.selectTake(previous)
            }
        }
        s.clips[activeIndex].selectedTakeIndex = takeIndex
        s.clips[activeIndex].normalizeTakeSelection()
        session = s
        persist()
        loadPitchIfNeeded()
    }

    func deleteTake(_ takeIndex: Int) {
        guard var s = session, s.clips[activeIndex].userTakes.indices.contains(takeIndex) else { return }
        if case .playingTake = transport { stopPlayback() }
        let clipBefore = s.clips[activeIndex]
        let url = s.clips[activeIndex].userTakes.remove(at: takeIndex)
        if let sel = s.clips[activeIndex].selectedTakeIndex {
            if sel == takeIndex { s.clips[activeIndex].selectedTakeIndex = nil }
            else if sel > takeIndex { s.clips[activeIndex].selectedTakeIndex = sel - 1 }
        }
        s.clips[activeIndex].takeEvaluations[url.lastPathComponent] = nil
        s.clips[activeIndex].takePitchMap[url.lastPathComponent] = nil
        s.clips[activeIndex].singingEvaluations[url.lastPathComponent] = nil
        s.clips[activeIndex].takeSongStarts[url.lastPathComponent] = nil
        s.clips[activeIndex].normalizeTakeSelection()
        session = s
        persist()
        loadPitchIfNeeded()
        // The take and, if it was edited, its kept recording go to the Trash
        // together, so Edit ▸ Undo (or Put Back) brings both back.
        var moved: [(from: URL, to: URL)] = []
        for file in [url] + TakeOriginals.keptFiles(for: url) {
            var trashed: NSURL?
            if (try? FileManager.default.trashItem(at: file, resultingItemURL: &trashed)) != nil, let to = trashed as URL? {
                moved.append((file, to))
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
        waveforms[url.path] = nil
        durations[url.path] = nil
        if moved.first?.from == url {
            let clipIndex = activeIndex
            registerUndo("Delete Take \(takeIndex + 1)") { model in
                model.restoreDeletedTake(clipBefore, files: moved, takeIndex: takeIndex, clipIndex: clipIndex)
            }
        }
    }

    /// Undo for `deleteTake`: files back from the Trash, the phrase as it was.
    private func restoreDeletedTake(_ clip: PhraseClip, files: [(from: URL, to: URL)], takeIndex: Int, clipIndex: Int) {
        guard var s = session, let ci = s.clips.firstIndex(where: { $0.id == clip.id }) else { return }
        let fm = FileManager.default
        for f in files {
            try? fm.createDirectory(at: f.from.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.moveItem(at: f.to, to: f.from)
        }
        guard let take = files.first?.from, fm.fileExists(atPath: take.path) else {
            alertMessage = "The take is no longer in the Trash, so it can't be brought back."
            return
        }
        s.clips[ci] = clip
        session = s
        persist()
        select(ci)
        loadPitchIfNeeded()
        registerUndo("Delete Take \(takeIndex + 1)") { model in
            model.select(clipIndex)
            model.deleteTake(takeIndex)
        }
    }

    /// Registers an undo step on the main window (redo comes from the step
    /// registering its own undo while it runs).
    private func registerUndo(_ name: String, _ action: @escaping @MainActor (StudioViewModel) -> Void) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { action(model) }
        }
        undoManager.setActionName(name)
    }

    // MARK: - Take editor

    /// Opens a take of the current phrase in the waveform editor.
    func editTake(_ takeIndex: Int) {
        guard let clip = activeClip, clip.userTakes.indices.contains(takeIndex) else { return }
        stopAll()
        let url = clip.userTakes[takeIndex]
        do {
            takeEditor = try TakeEditorModel(takeURL: url, takeNumber: takeIndex + 1, clip: clip,
                                             songStart: clip.takeSongStarts[url.lastPathComponent], engine: audio)
        } catch {
            alertMessage = "Couldn't open the take: \(error.localizedDescription)"
        }
    }

    func closeTakeEditor() {
        takeEditor?.stop()
        takeEditor = nil
    }

    /// Writes the edited take (the recording is kept in takes/originals the
    /// first time), moves a song take on the timeline if its start was cut,
    /// and checks it again.
    func saveTakeEditor() {
        guard let editor = takeEditor else { return }
        editor.stop()
        guard editor.isEdited else { takeEditor = nil; return }
        guard var s = session, let ci = s.clips.firstIndex(where: { $0.id == editor.clipID }),
              s.clips[ci].userTakes.contains(editor.takeURL) else {
            takeEditor = nil
            return
        }
        let url = editor.takeURL, name = url.lastPathComponent
        do {
            try TakeOriginals.keepOriginal(of: url, songStart: s.clips[ci].takeSongStarts[name])
            try editor.audio.write(to: url)
        } catch {
            alertMessage = "Couldn't save the take: \(error.localizedDescription)"
            return
        }
        s.clips[ci].takeEvaluations[name] = nil
        s.clips[ci].takePitchMap[name] = nil
        s.clips[ci].singingEvaluations[name] = nil
        if let start = s.clips[ci].takeSongStarts[name] { s.clips[ci].takeSongStarts[name] = start + editor.audio.timelineStart }
        coachingNotes[name] = nil
        session = s
        persist()
        waveforms[url.path] = nil
        durations[url.path] = nil
        takeEditor = nil
        loadPitchIfNeeded()
        if s.isSongProject { evaluateSungTake(url: url, clipIndex: ci) } else { evaluateTake(url: url, clipIndex: ci) }
    }

    /// True once a take has been edited and saved (its recording is kept).
    func isEdited(_ take: URL) -> Bool { TakeOriginals.hasOriginal(take) }

    // MARK: - Delivery style

    /// Keys 1–5: changes how the current phrase should be delivered.
    func setStyle(_ style: DeliveryStyle) {
        guard var s = session, s.clips.indices.contains(activeIndex),
              s.clips[activeIndex].deliveryStyle != style else { return }
        let previous = s.clips[activeIndex].deliveryStyle, clipIndex = activeIndex
        registerUndo("Delivery Style") { model in
            model.select(clipIndex)
            model.setStyle(previous)
        }
        s.clips[activeIndex].deliveryStyle = style
        session = s
        persist()
    }

    // MARK: - Karaoke script

    /// Transcribes every phrase that has no script yet, in the background,
    /// starting from the phrase on screen. Downloads the speech model first
    /// if this Mac doesn't have it.
    func generateScripts() {
        guard session != nil, scriptTask == nil else { return }
        scriptError = nil
        isGeneratingScripts = true
        scriptTask = Task {
            defer {
                isGeneratingScripts = false
                scriptTask = nil
            }
            guard await prepareSpeechModel() else { return }
            var sinceSave = 0
            while !Task.isCancelled, let i = nextClipNeedingScript() {
                await transcribeReference(at: i, urgent: false)
                sinceSave += 1
                if sinceSave >= 25 { persist(); sinceSave = 0 }
            }
            if !Task.isCancelled { matchLyricsToHeardWords() }
            persist()
        }
    }

    func stopGeneratingScripts() {
        scriptTask?.cancel()
        scriptTask = nil
        isGeneratingScripts = false
    }

    /// Loads the speech model, downloading it the first time. Returns false on failure.
    private func prepareSpeechModel() async -> Bool {
        do {
            try await speech.prepare { [weak self] state in
                Task { @MainActor in self?.speechModel = state }
            }
            speechModel = .ready
            return true
        } catch {
            speechModel = .failed(error.localizedDescription)
            scriptError = speechModelOnDisk
                ? "Couldn't load the speech model: \(error.localizedDescription)"
                : "The speech model needs a one-time download (about 145 MB). Connect to the internet and try again."
            return false
        }
    }

    /// The phrase on screen first, then the ones after it, then from the top.
    private func nextClipNeedingScript() -> Int? {
        let all = clips
        guard !all.isEmpty else { return nil }
        for offset in 0..<all.count {
            let i = (activeIndex + offset) % all.count
            if !all[i].isTranscribed, all[i].referenceClipURL != nil { return i }
        }
        return nil
    }

    /// Script + pitch for one reference phrase.
    private func transcribeReference(at index: Int, urgent: Bool) async {
        guard let sessionID = session?.id, clips.indices.contains(index),
              let url = clips[index].referenceClipURL else { return }
        let clipID = clips[index].id
        do {
            let samples = try await Task.detached(priority: .utility) { try AudioSampleLoader.mono16k(url) }.value
            let transcript = try await speech.transcribe(samples: samples, urgent: urgent)
            let singing = isSongProject
            let pitch = await Task.detached(priority: .utility) { PitchTrackerService.contour(samples: samples, singing: singing) }.value
            guard var s = session, s.id == sessionID, s.clips.indices.contains(index), s.clips[index].id == clipID else { return }
            if s.song?.lyricWords.isEmpty == false {
                songHeard[clipID] = transcript.words
            } else {
                s.clips[index].words = transcript.words
                s.clips[index].transcriptText = transcript.text
            }
            s.clips[index].isTranscribed = true
            if s.clips[index].referencePitch.isEmpty { s.clips[index].referencePitch = pitch }
            session = s
        } catch is CancellationError {
        } catch {
            scriptError = "Phrase \(index + 1): \(error.localizedDescription)"
            // Mark it done so one bad file doesn't stall the queue.
            if var s = session, s.id == sessionID, s.clips.indices.contains(index), s.clips[index].id == clipID {
                s.clips[index].isTranscribed = true
                session = s
            }
        }
    }

    /// Corrected script text for a phrase (double-click edit).
    func editTranscript(at index: Int, to text: String) {
        guard var s = session, s.clips.indices.contains(index) else { return }
        s.clips[index].applyEditedTranscript(text)
        s.clips[index].isTranscribed = true
        if s.isScriptProject {
            // No reference audio: lay the words out again at the baseline pace.
            let words = StyleProfileService.estimatedWords(for: s.clips[index].transcriptText)
            s.clips[index].words = words
            s.clips[index].endTime = s.clips[index].startTime + (words.last?.endTime ?? 0.5)
        }
        // Re-score earlier takes against the new script from what was heard.
        for name in s.clips[index].takeEvaluations.keys { coachingNotes[name] = nil }
        s.clips[index].rescoreTakes()
        session = s
        persist()
    }

    // MARK: - Take check

    /// Recognises what was said in a take and scores it against the script.
    private func evaluateTake(url: URL, clipIndex: Int) {
        guard let sessionID = session?.id, clips.indices.contains(clipIndex) else { return }
        let name = url.lastPathComponent
        let clipID = clips[clipIndex].id
        evaluatingTakes.insert(name)
        Task {
            defer { evaluatingTakes.remove(name) }
            guard await prepareSpeechModel() else { return }
            if clips.indices.contains(clipIndex), clips[clipIndex].id == clipID, !clips[clipIndex].isTranscribed {
                await transcribeReference(at: clipIndex, urgent: true)
            }
            do {
                let samples = try await Task.detached(priority: .userInitiated) { try AudioSampleLoader.mono16k(url) }.value
                async let pitchJob = Task.detached(priority: .userInitiated) { PitchTrackerService.contour(samples: samples) }.value
                let transcript = try await speech.transcribe(samples: samples, urgent: true)
                let pitch = await pitchJob
                guard var s = session, s.id == sessionID, s.clips.indices.contains(clipIndex),
                      s.clips[clipIndex].id == clipID, s.clips[clipIndex].userTakes.contains(url) else { return }
                var result = PronunciationEvaluator.evaluate(
                    expected: s.clips[clipIndex].words.map(\.word),
                    heard: transcript.words.map(\.word),
                    scriptText: s.clips[clipIndex].transcriptText
                )
                let wordCount = s.clips[clipIndex].words.count
                let measured = await Task.detached(priority: .userInitiated) {
                    DeliveryCoach.measure(samples: samples, wordCount: wordCount)
                }.value
                result.wordsPerMinute = measured?.wordsPerMinute
                result.loudnessDB = measured?.loudnessDB
                result.style = s.clips[clipIndex].deliveryStyle
                result.wordTimings = FixLoop.wordTimings(expected: s.clips[clipIndex].words.map(\.word), heard: transcript.words)
                s.clips[clipIndex].takeEvaluations[name] = result
                if let note = DeliveryCoach.note(
                    wordsPerMinute: result.wordsPerMinute, loudnessDB: result.loudnessDB, style: s.clips[clipIndex].deliveryStyle,
                    baseline: DeliveryCoach.baseline(from: s.clips, excludingTake: name)
                ) { coachingNotes[name] = note }
                s.clips[clipIndex].takePitchMap[name] = pitch
                session = s
                persist()
                lastTakeResult = (clipIndex, result.accuracy)
                updateLearnedPace()
            } catch {
                scriptError = "Couldn't check the take: \(error.localizedDescription)"
            }
        }
    }

    func isEvaluating(_ takeURL: URL) -> Bool { evaluatingTakes.contains(takeURL.lastPathComponent) }

    // MARK: - Pitch

    private func activeClipChanged() {
        fixSelection = []
        lastTakeResult = lastTakeResult.flatMap { $0.clipIndex == activeIndex - 1 || $0.clipIndex == activeIndex ? $0 : nil }
        loadPitchIfNeeded()
    }

    /// Computes the reference and selected-take pitch for the phrase on
    /// screen (≈0.03 s each; kept in memory only).
    func loadPitchIfNeeded() {
        loadVoiceReferenceIfNeeded()
        guard let clip = activeClip, let sessionID = session?.id else { return }
        let index = activeIndex
        var jobs: [(key: String, url: URL, take: String?)] = []
        if clip.referencePitch.isEmpty, let url = clip.referenceClipURL { jobs.append((url.path, url, nil)) }
        if let take = clip.selectedTakeURL, clip.takePitchMap[take.lastPathComponent] == nil {
            jobs.append((take.path, take, take.lastPathComponent))
        }
        backfillWordTimings(clip: clip, index: index)
        for job in jobs where !pitchLoads.contains(job.key) {
            pitchLoads.insert(job.key)
            let url = job.url
            Task {
                defer { pitchLoads.remove(job.key) }
                guard let points = try? await PitchTrackerService.contour(of: url, singing: self.isSongProject),
                      var s = session, s.id == sessionID, s.clips.indices.contains(index) else { return }
                if let take = job.take { s.clips[index].takePitchMap[take] = points }
                else { s.clips[index].referencePitch = points }
                session = s
            }
        }
    }

    /// Takes checked before Milestone 5 don't know where their words fall;
    /// work it out for the take on screen so the pitch views line up word by word.
    private func backfillWordTimings(clip: PhraseClip, index: Int) {
        guard let take = clip.selectedTakeURL, let e = clip.evaluation(forTake: take), e.wordTimings == nil,
              speech.isModelDownloaded, let sessionID = session?.id else { return }
        let key = "timings:" + take.path
        guard !pitchLoads.contains(key) else { return }
        pitchLoads.insert(key)
        let name = take.lastPathComponent
        let script = clip.words.map(\.word)
        Task {
            defer { pitchLoads.remove(key) }
            guard await prepareSpeechModel(), let transcript = try? await speech.transcribe(url: take) else { return }
            guard var s = session, s.id == sessionID, s.clips.indices.contains(index),
                  s.clips[index].words.map(\.word) == script, s.clips[index].takeEvaluations[name] != nil else { return }
            s.clips[index].takeEvaluations[name]?.wordTimings = FixLoop.wordTimings(expected: script, heard: transcript.words)
            session = s
            persist()
        }
    }

    // MARK: - Karaoke pace

    /// Your usual pace from clear takes in this project (style adjustments removed).
    var paceBaseline: DeliveryCoach.Baseline { DeliveryCoach.baseline(from: clips) }

    /// With "Match my pace" on, the karaoke follows how fast you really read
    /// once 3 takes are mostly right.
    func updateLearnedPace() {
        guard matchMyPace, isScriptProject else { return }
        let b = paceBaseline
        guard b.isReady, let pace = b.paceWPM else { return }
        let rounded = min(200, max(100, (pace / 5).rounded() * 5))
        if rounded != scriptWPM { scriptWPM = rounded }
    }

    /// Moving the slider yourself switches "Match my pace" off.
    func setScriptWPMManually(_ wpm: Double) {
        if matchMyPace { matchMyPace = false }
        scriptWPM = wpm
    }

    // MARK: - Edit script

    /// The script as last saved (script.md).
    func currentScriptText() -> String {
        guard let s = session, s.isScriptProject else { return "" }
        return (try? String(contentsOf: s.scriptFileURL, encoding: .utf8)) ?? ""
    }

    /// What applying `text` would do (nothing is changed).
    func previewScriptEdit(_ parsed: StyleProfileService.ParsedScript) -> ScriptRevision.Result? {
        guard let s = session, s.isScriptProject else { return nil }
        return ScriptRevision.apply(parsed, to: s.clips)
    }

    /// Saves the edited script. Unchanged sentences keep their takes;
    /// reworded ones keep theirs (re-scored); takes of removed sentences go
    /// to the Trash. The old script is kept as script.previous.md.
    func applyScriptEdit(_ text: String) {
        guard var s = session, s.isScriptProject else { return }
        let parsed = StyleProfileService.parse(text)
        guard !parsed.sentences.isEmpty else {
            alertMessage = "The script has no sentences to record."
            return
        }
        stopAll()
        let result = ScriptRevision.apply(parsed, to: s.clips)
        let activeID = activeClip?.id
        do {
            let previous = s.outputDirectoryURL.appending(path: "script.previous.md")
            if FileManager.default.fileExists(atPath: s.scriptFileURL.path) {
                try? FileManager.default.removeItem(at: previous)
                try FileManager.default.copyItem(at: s.scriptFileURL, to: previous)
            }
            try text.write(to: s.scriptFileURL, atomically: true, encoding: .utf8)
        } catch {
            alertMessage = "Couldn't save the script: \(error.localizedDescription)"
            return
        }
        for clip in result.removed {
            for url in clip.userTakes {
                #if os(macOS)
                if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) == nil { try? FileManager.default.removeItem(at: url) }
                #else
                try? FileManager.default.removeItem(at: url)
                #endif
                waveforms[url.path] = nil
                durations[url.path] = nil
            }
        }
        s.clips = result.clips
        session = s
        persist()
        coachingNotes = [:]
        lastExport = nil
        activeIndex = result.clips.firstIndex { $0.id == activeID } ?? min(activeIndex, max(0, result.clips.count - 1))
        activeClipChanged()
        isShowingEditScript = false
    }

    // MARK: - Audio devices

    #if os(macOS)
    func refreshDevices() {
        let all = AudioDeviceService.devices()
        inputDevices = all.filter(\.hasInput)
        outputDevices = all.filter(\.hasOutput)
    }

    /// The output in use is the Mac's own speakers (the mic can hear them).
    var outputIsBuiltInSpeaker: Bool {
        let id = AudioDeviceService.device(uid: outputDeviceUID)?.id ?? AudioDeviceService.defaultDevice(input: false)
        return outputDevices.first { $0.id == id }?.isBuiltInSpeaker ?? false
    }

    /// The guide singer is silent while recording (muted on the Mac's speakers).
    var guideMutedWhileRecording: Bool { muteGuideOnSpeakers && outputIsBuiltInSpeaker }

    /// How loud the guide singer plays under a take.
    func recordingGuideLevel(_ info: SongInfo) -> Float { guideMutedWhileRecording ? 0 : info.guideLevel }

    /// Name of the microphone takes are recorded from.
    var inputDeviceName: String {
        if let d = inputDevices.first(where: { $0.uid == inputDeviceUID }) { return d.name }
        let id = AudioDeviceService.defaultDevice(input: true)
        return inputDevices.first { $0.id == id }?.name ?? "System default"
    }
    #endif

    // MARK: - Hands-free

    /// Plays the cue, records until you go quiet, moves on, repeats.
    func startHandsFree() {
        guard session != nil, !isHandsFree, !isSongProject else { return }
        stopPlayback()
        finishRecordingIfNeeded()
        handsFreeTakeCount = 0
        handsFreeMessage = nil
        if handsFreeSkipRecorded, activeClip?.userTakes.isEmpty == false {
            guard let next = nextUnrecorded(from: activeIndex) else {
                handsFreeMessage = "Every phrase already has a take. Turn off “Skip recorded phrases” to go through them again."
                handsFree = .paused
                return
            }
            moveForHandsFree(to: next)
        }
        runCue()
    }

    /// Space or the Pause button.
    func toggleHandsFreePause() {
        switch handsFree {
        case .paused: continueHandsFree()
        case .cue, .listening: pauseHandsFree(message: nil)
        case .off: break
        }
    }

    func continueHandsFree() {
        guard handsFree == .paused else { return }
        handsFreeMessage = nil
        if handsFreeSkipRecorded, activeClip?.userTakes.isEmpty == false {
            guard let next = nextUnrecorded(from: activeIndex) else {
                handsFreeMessage = "Every phrase has a take."
                return
            }
            moveForHandsFree(to: next)
        }
        runCue()
    }

    /// Stops the current step. A take that already has speech in it is kept;
    /// an empty one is thrown away.
    func pauseHandsFree(message: String?) {
        guard isHandsFree else { return }
        handsFreeToken += 1
        if transport == .recording {
            if handsFreeHeardSpeech { stopRecording(advance: false) } else { discardRecording() }
        }
        stopPlayback()
        handsFreeHeardSpeech = false
        handsFree = .paused
        handsFreeMessage = message
    }

    func stopHandsFree() {
        handsFreeSingle = false
        guard isHandsFree else { return }
        pauseHandsFree(message: nil)
        handsFree = .off
        handsFreeMessage = nil
    }

    private func runCue() {
        guard activeClip != nil else { stopHandsFree(); return }
        handsFreeToken += 1
        handsFree = .cue
        handsFreeHeardSpeech = false
        if isScriptProject {
            if handsFreeReadAloud { speakCurrentLine() } else { listenSoon(after: 0.6) }
        } else if let clip = activeClip, clip.referenceClipURL != nil {
            let token = handsFreeToken
            let started = cueInMyVoice(
                clip,
                message: { [weak self] in self?.handsFreeMessage = $0 },
                stillWanted: { [weak self] in self?.handsFree == .cue && self?.handsFreeToken == token },
                play: { [weak self] mine in
                    guard let self else { return }
                    if let mine { self.playConverted(mine, clip: clip) } else { self.playOriginalReference() }
                    if self.transport != .playingReference { self.listenSoon() }
                }
            )
            if !started {
                playOriginalReference()
                if transport != .playingReference { listenSoon() }
            }
        } else {
            listenSoon()
        }
    }

    /// Starts recording after a short beat (lets the speaker's sound die away).
    private func listenSoon(after delay: TimeInterval = 0.3) {
        let token = handsFreeToken
        Task {
            try? await Task.sleep(for: .seconds(delay))
            guard handsFree == .cue, token == handsFreeToken else { return }
            beginListening()
        }
    }

    private func beginListening() {
        guard let clip = activeClip else { return }
        let expected = isScriptProject ? estimatedDuration(of: clip) : clip.duration
        detector = SpeechEndDetector(silenceToStop: handsFreeSilence, noSpeechTimeout: 8, maxDuration: max(20, expected * 3 + 5))
        handsFreeHeardSpeech = false
        handsFree = .listening
        startRecording()
    }

    private func handsFreeLevel(_ db: Float, at time: TimeInterval) {
        guard handsFree == .listening, transport == .recording, pendingTake != nil else { return }
        switch detector.process(levelDB: db, at: time) {
        case .speechStarted?:
            handsFreeHeardSpeech = true
        case .speechEnded?, .tooLong?:
            stopRecording(advance: false)
            handsFreeTakeCount += 1
            handsFreeHeardSpeech = false
            if handsFreeSingle {
                stopHandsFree()
                return
            }
            let next = handsFreeSkipRecorded ? nextUnrecorded(from: activeIndex) : (canGoNext ? activeIndex + 1 : nil)
            guard let next else {
                stopHandsFree()
                handsFreeMessage = nil
                alertMessage = "Hands-free finished: every phrase has a take. Use Transport ▸ Next Phrase to Retry (⌥⌘→) to find any to do again."
                return
            }
            moveForHandsFree(to: next)
            runCue()
        case .noSpeech?:
            discardRecording()
            pauseHandsFree(message: "Didn't hear anything, so hands-free paused. Press Space or Continue when you're ready.")
        case nil:
            break
        }
    }

    /// The next phrase after `index` with no take (no wrapping: hands-free goes forward).
    private func nextUnrecorded(from index: Int) -> Int? {
        let all = clips
        return all.indices.first { $0 > index && all[$0].userTakes.isEmpty }
    }

    private func moveForHandsFree(to index: Int) {
        handsFreeIsNavigating = true
        select(index)
        handsFreeIsNavigating = false
    }

    private var micName: String {
        #if os(macOS)
        " (\(inputDeviceName))"
        #else
        ""
        #endif
    }

    /// Stops the mic and deletes the take being recorded.
    private func discardRecording() {
        audio.stopRecording()
        transport = .idle
        if let (url, _) = pendingTake { try? FileManager.default.removeItem(at: url) }
        pendingTake = nil
    }

    // MARK: - Fix loop

    /// ⌘-click on a word: add it to (or take it out of) the words to practise.
    func toggleFixWord(_ index: Int) {
        guard !isFixing, let clip = activeClip, clip.words.indices.contains(index) else { return }
        if fixSelection.contains(index) { fixSelection.remove(index) } else { fixSelection.insert(index) }
    }

    func clearFixSelection() { fixSelection = [] }

    /// The words the Fix button will loop: the ⌘-clicked ones, else the
    /// selected take's missed and close words.
    var fixTargets: [Int] {
        guard let clip = activeClip else { return [] }
        if !fixSelection.isEmpty { return fixSelection.sorted() }
        return FixLoop.wrongWords(in: clip.selectedTakeURL.flatMap { clip.evaluation(forTake: $0) })
    }

    /// F — loop the wrong (or chosen) words until they pass. F again stops.
    func startFix() {
        if isFixing { stopFix(); return }
        guard let clip = activeClip, !isSongProject else { return }
        guard clip.hasScript else {
            alertMessage = "This phrase has no script yet, so there are no words to check."
            return
        }
        let targets = fixTargets
        guard !targets.isEmpty else {
            alertMessage = clip.selectedTakeURL == nil
                ? "Record a take first, or ⌘-click the words you want to practise."
                : "Every word in this take is clear. ⌘-click words to practise them anyway."
            return
        }
        if isHandsFree { stopHandsFree() }
        finishRecordingIfNeeded()
        stopPlayback()
        fixSections = FixLoop.sections(targets: targets, words: clip.words, phraseDuration: isScriptProject ? nil : clip.duration)
        fixSectionIndex = 0
        fixPasses = []
        fixMessage = nil
        if !isScriptProject, clip.referencePitch.isEmpty { loadPitchIfNeeded() }
        prepareFixSection()
    }

    private func prepareFixSection() {
        guard let clip = activeClip, let section = fixSection else { stopFix(); return }
        fixRound = 0
        fixVerdict = nil
        fixAttemptPitch = []
        fixSpoken = nil
        if isScriptProject {
            fixReferencePitch = []
            fixReferenceWords = []
        } else {
            fixReferencePitch = FixLoop.slice(clip.referencePitch, from: section.start, to: section.end)
            fixReferenceWords = clip.words[section.range].map {
                TimedWord(word: $0.word, startTime: max(0, $0.startTime - section.start), endTime: max(0, $0.endTime - section.start), confidence: $0.confidence)
            }
        }
        runFixCue()
    }

    /// Plays the stretch: the reference, or the Mac voice reading it.
    private func runFixCue() {
        guard let clip = activeClip, let section = fixSection else { stopFix(); return }
        fixToken += 1
        let token = fixToken
        fix = .cue
        fixHeardSpeech = false
        if isScriptProject {
            let text = clip.words[section.range].map(\.word).joined(separator: " ")
            let speed = Float(scriptPace(for: clip) / 180).clamped(0.6, 1.3)
            Task {
                if fixSpoken == nil {
                    guard let line = await fixSpeaker.render(text, speed: speed) else {
                        if token == fixToken, fix == .cue { fixListenSoon() }
                        return
                    }
                    let pitch = await Task.detached(priority: .userInitiated) {
                        PitchTrackerService.contour(samples: (try? AudioSampleLoader.mono16k(buffer: line.buffer)) ?? [])
                    }.value
                    guard token == fixToken, fix == .cue else { return }
                    fixSpoken = line
                    fixReferencePitch = pitch
                    fixReferenceWords = line.timedWords
                }
                guard token == fixToken, fix == .cue, let line = fixSpoken else { return }
                var mine: URL?
                if useMyVoice, myVoiceInstalled {
                    if myVoiceLineURL(line) == nil { fixMessage = "Making it in your voice…" }
                    mine = await myVoiceLine(line, index: clip.index)
                    guard token == fixToken, fix == .cue else { return }
                    fixMessage = nil
                }
                do {
                    if let mine { try audio.play(url: mine) } else { try audio.play(buffer: line.buffer) }
                    transport = .playingReference
                } catch {
                    fixListenSoon()
                }
            }
        } else if let url = clip.referenceClipURL {
            // The converted phrase has the reference's exact length, so the
            // section's times hold in either.
            let play: @MainActor (URL?) -> Void = { [weak self] mine in
                guard let self else { return }
                do {
                    try self.audio.play(url: mine ?? url, from: section.start, to: section.end, speed: self.speed)
                    self.transport = .playingReference
                } catch {
                    self.fixListenSoon()
                }
            }
            let started = cueInMyVoice(
                clip,
                message: { [weak self] in self?.fixMessage = $0 },
                stillWanted: { [weak self] in self?.fix == .cue && self?.fixToken == token },
                play: play
            )
            if !started { play(nil) }
        } else {
            fixListenSoon()
        }
    }

    private func fixListenSoon(after delay: TimeInterval = 0.3) {
        let token = fixToken
        Task {
            try? await Task.sleep(for: .seconds(delay))
            guard fix == .cue, token == fixToken else { return }
            fixBeginListening()
        }
    }

    nonisolated private static var fixFolder: URL {
        FileManager.default.temporaryDirectory.appending(path: "ShadowStudioFix", directoryHint: .isDirectory)
    }

    /// Records your attempt; it stops when you go quiet.
    private func fixBeginListening() {
        guard let section = fixSection else { return }
        try? FileManager.default.createDirectory(at: Self.fixFolder, withIntermediateDirectories: true)
        let url = Self.fixFolder.appending(path: "attempt-\(UUID().uuidString).wav")
        let expected = isScriptProject ? (fixSpoken?.duration ?? section.duration) : section.duration / Double(speed.rawValue)
        detector = SpeechEndDetector(silenceToStop: handsFreeSilence, noSpeechTimeout: 8, maxDuration: max(10, expected * 3 + 4))
        fixHeardSpeech = false
        fixAttemptURL = url
        fixRecordingLive = false
        fix = .listening
        transport = .recording
        let token = fixToken
        Task {
            do {
                try await audio.startRecording(to: url)
            } catch {
                guard token == fixToken else { return }
                fixAttemptURL = nil
                transport = .idle
                pauseFix(message: error.localizedDescription)
                return
            }
            guard token == fixToken, fix == .listening else {
                audio.stopRecording()
                try? FileManager.default.removeItem(at: url)
                return
            }
            fixRecordingLive = true
            try? await Task.sleep(for: .seconds(3))
            if token == fixToken, fix == .listening, audio.recordedDuration == 0 {
                discardFixAttempt()
                pauseFix(message: "No sound is coming from the microphone\(micName). Check it in Shadow Studio ▸ Settings.")
            }
        }
    }

    private func fixLevel(_ db: Float, at time: TimeInterval) {
        guard fix == .listening, fixRecordingLive, transport == .recording, let url = fixAttemptURL else { return }
        switch detector.process(levelDB: db, at: time) {
        case .speechStarted?:
            fixHeardSpeech = true
        case .speechEnded?, .tooLong?:
            audio.stopRecording()
            transport = .idle
            fixRecordingLive = false
            fixAttemptURL = nil
            checkFixAttempt(url)
        case .noSpeech?:
            discardFixAttempt()
            pauseFix(message: "Didn't hear anything, so the fix loop paused. Press Space or Continue when you're ready.")
        case nil:
            break
        }
    }

    /// Checks only the stretch's words (leniently) and its rise and fall.
    private func checkFixAttempt(_ url: URL) {
        fix = .checking
        let token = fixToken
        Task {
            guard await prepareSpeechModel() else {
                try? FileManager.default.removeItem(at: url)
                if token == fixToken { pauseFix(message: "The speech model isn't ready yet.") }
                return
            }
            do {
                let samples = try await Task.detached(priority: .userInitiated) { try AudioSampleLoader.mono16k(url) }.value
                async let pitchJob = Task.detached(priority: .userInitiated) { PitchTrackerService.contour(samples: samples) }.value
                let transcript = try await speech.transcribe(samples: samples, urgent: true)
                let pitch = await pitchJob
                guard token == fixToken, fix == .checking, let clip = activeClip, let section = fixSection,
                      clip.words.indices.contains(section.range.upperBound) else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                let verdict = FixLoop.check(
                    sectionWords: clip.words[section.range].map(\.word), targets: section.relativeTargets,
                    heard: transcript.words.map(\.word),
                    referencePitch: fixReferencePitch.isEmpty ? nil : fixReferencePitch, attemptPitch: pitch
                )
                fixVerdict = verdict
                fixAttemptPitch = pitch
                fixRound += 1
                if verdict.passed {
                    fixPasses.append((section, url))
                    fixMessage = nil
                    fix = .passed
                    try? await Task.sleep(for: .seconds(1.2))
                    guard token == fixToken, fix == .passed else { return }
                    if fixSectionIndex + 1 < fixSections.count {
                        fixSectionIndex += 1
                        prepareFixSection()
                    } else {
                        finishFix()
                    }
                } else {
                    try? FileManager.default.removeItem(at: url)
                    fixMessage = describe(verdict, section: section, clip: clip)
                    fix = .result
                    try? await Task.sleep(for: .seconds(2))
                    guard token == fixToken, fix == .result else { return }
                    runFixCue()
                }
            } catch {
                try? FileManager.default.removeItem(at: url)
                if token == fixToken { pauseFix(message: "Couldn't check the attempt: \(error.localizedDescription)") }
            }
        }
    }

    private func describe(_ verdict: FixLoop.Verdict, section: FixLoop.Section, clip: PhraseClip) -> String {
        var parts: [String] = []
        for i in section.relativeTargets where verdict.scores.indices.contains(i) {
            let word = clip.words[section.range.lowerBound + i].word
            switch verdict.scores[i].status {
            case .matched: break
            case .close: parts.append("“\(word)” sounded like “\(verdict.scores[i].heard ?? "")”")
            case .missed: parts.append(verdict.scores[i].heard.map { "“\(word)” sounded like “\($0)”" } ?? "“\(word)” wasn't heard")
            }
        }
        if !verdict.pitchPassed, let s = verdict.pitchSimilarity {
            parts.append("the pitch moved differently (\(Int((s * 100).rounded()))% alike)")
        }
        guard !parts.isEmpty else { return "Not yet. Again." }
        return "Not yet: " + parts.joined(separator: "; ") + ". Again."
    }

    /// Every stretch passed: do what the setting says.
    private func finishFix() {
        switch fixAfterPass {
        case .practiceOnly: endFix(message: "Fixed! Practice only, so nothing was saved.")
        case .recordWholePhrase: chooseAfterPass(.recordWholePhrase)
        case .patchTake: chooseAfterPass(.patchTake)
        case .ask:
            fix = .choosing
            fixMessage = "All clear. What now?"
        }
    }

    /// The choice after a pass (also the buttons of "Ask me each time").
    func chooseAfterPass(_ choice: FixLoop.AfterPass) {
        switch choice {
        case .practiceOnly, .ask:
            endFix(message: "Fixed! Nothing was saved.")
        case .recordWholePhrase:
            cleanUpFix()
            fix = .off
            recordWholePhrase()
        case .patchTake:
            patchFixIntoTake()
        }
    }

    /// One hands-free take of the whole phrase: cue, record, stop when quiet.
    private func recordWholePhrase() {
        guard activeClip != nil, !isHandsFree else { return }
        stopPlayback()
        handsFreeTakeCount = 0
        handsFreeMessage = nil
        handsFreeSingle = true
        runCue()
    }

    /// Joins the passing attempts into the selected take as a new take.
    private func patchFixIntoTake() {
        guard let clip = activeClip, let take = clip.selectedTakeURL, let s = session else {
            endFix(message: "Fixed! There's no take to patch into, so nothing was saved.")
            return
        }
        fix = .patching
        fixMessage = "Joining your attempt into take \((clip.selectedTakeIndex ?? 0) + 1) and listening back to the joins…"
        fixToken += 1
        let token = fixToken
        let clipID = clip.id
        let script = clip.words.map(\.word)
        let passes = fixPasses.sorted { $0.section.range.lowerBound > $1.section.range.lowerBound }
        let output = Self.nextTakeURL(for: clip, in: s.takesDirectory)
        let originalNumber = (clip.selectedTakeIndex ?? 0) + 1
        let newNumber = clip.userTakes.count + 1
        var timings = clip.evaluation(forTake: take)?.wordTimings
        Task {
            do {
                if timings?.count != script.count {
                    guard await prepareSpeechModel() else { throw StudioAudioError.formatConversionFailed("speech model not ready") }
                    let transcript = try await speech.transcribe(url: take, urgent: true)
                    timings = FixLoop.wordTimings(expected: script, heard: transcript.words)
                }
                guard var timings else { return }
                if let span = try? await Task.detached(priority: .userInitiated, operation: { try TakePatcher.speechSpan(of: take) }).value {
                    timings = TakePatcher.fitTimings(timings, toSpeech: span)
                }
                // Right to left, so the earlier words' timings still hold.
                var source = take
                var duration = StudioAudioFormat.duration(of: take) ?? 0
                var made: URL?
                for (i, pass) in passes.enumerated() {
                    guard let w = TakePatcher.cutWindows(timings: timings, range: pass.section.range, takeDuration: duration) else { made = nil; break }
                    let out = i == passes.count - 1 ? output : Self.fixFolder.appending(path: "patch-\(UUID().uuidString).wav")
                    guard let best = try await bestPatch(source: source, windows: w, insert: pass.url, script: script, token: token) else { return }
                    if source != take { try? FileManager.default.removeItem(at: source) }
                    try? FileManager.default.removeItem(at: out)
                    try FileManager.default.moveItem(at: best.url, to: out)
                    source = out
                    duration = best.duration
                    made = out
                }
                guard token == fixToken else { return }
                guard let made, var s = session, let i = s.clips.firstIndex(where: { $0.id == clipID }) else {
                    endFix(message: "Fixed, but your take's words couldn't be found to join into, so nothing was saved.")
                    return
                }
                s.clips[i].userTakes.append(made)
                s.clips[i].normalizeTakeSelection()
                session = s
                durations[made.path] = nil
                persist()
                evaluateTake(url: made, clipIndex: i)
                endFix(message: "Made take \(newNumber): take \(originalNumber) with the fixed words joined in (take \(originalNumber) is unchanged). Play it in the Takes panel and star it if it sounds right.", linger: 8)
            } catch {
                if token == fixToken { endFix(message: "Couldn't make the patched take: \(error.localizedDescription)", linger: 8) }
            }
        }
    }

    /// The recogniser's word times are only good to about ±0.1 s, so a few
    /// cut positions around each join are tried; each result is listened
    /// back to and the one that reads the whole phrase best is kept.
    private func bestPatch(
        source: URL, windows: (cutIn: ClosedRange<TimeInterval>, cutOut: ClosedRange<TimeInterval>),
        insert: URL, script: [String], token: Int
    ) async throws -> (url: URL, duration: TimeInterval)? {
        var best: (url: URL, duration: TimeInterval, score: Double)?
        for shift in TakePatcher.candidateShifts {
            guard token == fixToken else {
                if let best { try? FileManager.default.removeItem(at: best.url) }
                return nil
            }
            let cutIn = TakePatcher.shift(windows.cutIn, by: shift.cutIn), cutOut = TakePatcher.shift(windows.cutOut, by: shift.cutOut)
            let url = Self.fixFolder.appending(path: "try-\(UUID().uuidString).wav")
            let result = try await Task.detached(priority: .userInitiated) {
                try TakePatcher.patch(original: source, cutInWindow: cutIn, cutOutWindow: cutOut, insert: insert, output: url)
            }.value
            let heard = try await speech.transcribe(url: url, urgent: true).words.map(\.word)
            let score = FixLoop.patchScore(expected: script, heard: heard)
            if score > (best?.score ?? -.infinity) {
                if let old = best { try? FileManager.default.removeItem(at: old.url) }
                best = (url, result.duration, score)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
            if score >= 100 { break }
        }
        return best.map { ($0.url, $0.duration) }
    }

    /// Space or the Pause button.
    func toggleFixPause() {
        switch fix {
        case .paused: continueFix()
        case .cue, .listening, .checking, .result: pauseFix(message: nil)
        case .done, .choosing: stopFix()
        default: break
        }
    }

    func continueFix() {
        guard fix == .paused else { return }
        fixMessage = nil
        runFixCue()
    }

    func pauseFix(message: String?) {
        guard isFixing, fix != .done, fix != .choosing, fix != .patching else { return }
        fixToken += 1
        if transport == .recording, fixAttemptURL != nil { discardFixAttempt() }
        stopPlayback()
        fix = .paused
        fixMessage = message
    }

    /// Stop or Esc: leaves the loop; nothing is saved.
    func stopFix() {
        guard isFixing else { return }
        fixToken += 1
        if transport == .recording, fixAttemptURL != nil { discardFixAttempt() }
        if fix != .done { stopPlayback() }
        cleanUpFix()
        fix = .off
        fixMessage = nil
    }

    private func endFix(message: String, linger: TimeInterval = 4) {
        cleanUpFix()
        fixToken += 1
        let token = fixToken
        fix = .done
        fixMessage = message
        Task {
            try? await Task.sleep(for: .seconds(linger))
            guard token == fixToken, fix == .done else { return }
            fix = .off
            fixMessage = nil
        }
    }

    private func cleanUpFix() {
        for p in fixPasses { try? FileManager.default.removeItem(at: p.url) }
        fixPasses = []
        fixSpoken = nil
        fixSelection = []
    }

    private func discardFixAttempt() {
        audio.stopRecording()
        transport = .idle
        fixRecordingLive = false
        if let url = fixAttemptURL { try? FileManager.default.removeItem(at: url) }
        fixAttemptURL = nil
    }

    /// Lights the stretch's words while it plays.
    private var fixKaraokeTime: TimeInterval? {
        guard fix == .cue, transport == .playingReference, let clip = activeClip, let section = fixSection else { return nil }
        if isScriptProject {
            guard let line = fixSpoken, let i = line.wordIndex(at: audio.playbackTime) else { return nil }
            let w = section.range.lowerBound + i
            return clip.words.indices.contains(w) ? clip.words[w].startTime + 0.01 : nil
        }
        return section.start + audio.playbackTime
    }

    // MARK: - Mac voice pitch (script projects)

    /// Renders the line with the Mac voice (silently) to get the pitch the
    /// script projects' pitch views compare you with.
    private func loadVoiceReferenceIfNeeded() {
        guard isScriptProject, let clip = activeClip, clip.hasScript else { return }
        let text = clip.words.map(\.word).joined(separator: " ")
        let id = clip.id
        guard voiceReferences[id]?.text != text, !voiceLoads.contains(id) else { return }
        voiceLoads.insert(id)
        let speed = Float(scriptPace(for: clip) / 180).clamped(0.6, 1.3)
        Task {
            defer { voiceLoads.remove(id) }
            guard let line = await voiceSpeaker.render(text, speed: speed) else { return }
            let pitch = await Task.detached(priority: .utility) {
                PitchTrackerService.contour(samples: (try? AudioSampleLoader.mono16k(buffer: line.buffer)) ?? [])
            }.value
            voiceReferences[id] = VoiceReference(text: text, pitch: pitch, words: line.timedWords, duration: line.duration)
        }
    }

    // MARK: - Export

    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var exportJobCancel: (@Sendable () -> Void)?

    /// Stops the export in progress; nothing half-written is left behind.
    func stopExport() {
        exportJobCancel?()
        exportTask?.cancel()
        if myVoiceBatch != nil { stopMakingAllInMyVoice() }
    }

    func exportMaster() {
        guard let s = session else { return }
        export(clips: s.clips, fileStem: "\(s.name)_master_\(Self.timestamp())", label: "Full master")
    }

    /// One chapter's phrases as `01_Chapter_Name.wav`, with its own markers.
    func exportChapter(_ chapter: Chapter) {
        guard let s = session else { return }
        let wanted = Set(chapter.clipIndices)
        export(clips: s.clips.filter { wanted.contains($0.index) }, fileStem: chapter.fileStem, label: chapter.title ?? "Chapter \(chapter.index + 1)")
    }

    /// Every chapter as its own WAV (and markers), then the full master.
    func exportAllChapters() {
        guard let s = session, !isExporting else { return }
        let jobs = s.chapters.map { ch -> (clips: [PhraseClip], stem: String, label: String) in
            let wanted = Set(ch.clipIndices)
            return (s.clips.filter { wanted.contains($0.index) }, ch.fileStem, ch.title ?? "Chapter \(ch.index + 1)")
        } + [(clips: s.clips, stem: "\(s.name)_master_\(Self.timestamp())", label: "Full master")]
        let inMyVoice = exportInMyVoice
        stopAll()
        isExporting = true
        exportProgress = 0
        let folder = s.exportsDirectory
        let options = exportOptions
        let formats = markerFormats, resolve = resolveSettings
        exportTask = Task {
            defer { isExporting = false; exportJobCancel = nil }
            var jobs = jobs
            if inMyVoice {
                // Every phrase in your voice first (once), then each file from those.
                guard let all = await myVoiceExportClips(s.clips) else { return }
                let byIndex = Dictionary(uniqueKeysWithValues: all.map { ($0.index, $0) })
                jobs = jobs.map { job in (job.clips.compactMap { byIndex[$0.index] }, job.stem + "_myvoice", job.label + " · in my voice") }
            }
            var written = 0
            for (n, job) in jobs.enumerated() where job.clips.contains(where: { $0.selectedTakeURL != nil }) {
                do {
                    let run = AudioExportService().exportMaster(clips: job.clips, to: folder.appending(path: "\(job.stem).wav"), options: options)
                    exportJobCancel = run.cancel
                    if Task.isCancelled { run.cancel() }
                    for await p in run.progress { exportProgress = (Double(n) + p) / Double(jobs.count) }
                    let summary = try await run.value
                    let markers = (try? MarkerExportService.write(formats, for: summary, resolve: resolve)) ?? []
                    lastExport = ExportResult(summary: summary, markerFiles: markers, label: "\(written + 1) files · \(job.label)")
                    written += 1
                } catch {
                    if !(error is CancellationError || Task.isCancelled) {
                        alertMessage = "\(job.label): \(error.localizedDescription)"
                    }
                    return
                }
            }
            if written == 0 { alertMessage = StudioAudioError.nothingToExport.localizedDescription }
            else if var r = lastExport { r.label = "\(written) files (chapters + master)"; lastExport = r }
        }
    }

    private func export(clips: [PhraseClip], fileStem: String, label: String) {
        guard let s = session, !isExporting else { return }
        stopAll()
        let inMyVoice = exportInMyVoice
        let url = s.exportsDirectory.appending(path: "\(fileStem)\(inMyVoice ? "_myvoice" : "").wav")
        let label = inMyVoice ? label + " · in my voice" : label
        isExporting = true
        exportProgress = 0
        let options = exportOptions
        let formats = markerFormats, resolve = resolveSettings
        exportTask = Task {
            defer { isExporting = false; exportJobCancel = nil }
            var clips = clips
            if inMyVoice {
                guard let mine = await myVoiceExportClips(clips) else { return }
                clips = mine
            }
            do {
                let job = AudioExportService().exportMaster(clips: clips, to: url, options: options)
                exportJobCancel = job.cancel
                if Task.isCancelled { job.cancel() }
                for await p in job.progress { exportProgress = p }
                let summary = try await job.value
                let markers = (try? MarkerExportService.write(formats, for: summary, resolve: resolve)) ?? []
                lastExport = ExportResult(summary: summary, markerFiles: markers, label: label)
            } catch {
                if !(error is CancellationError || Task.isCancelled) { alertMessage = error.localizedDescription }
            }
        }
    }

    /// Writes the chosen marker / subtitle files for the last export now.
    func writeMarkersForLastExport(_ formats: Set<MarkerExportService.Format>) {
        guard var result = lastExport, !formats.isEmpty else { return }
        do {
            let urls = try MarkerExportService.write(formats, for: result.summary, resolve: resolveSettings)
            result.markerFiles = Array(Set(result.markerFiles + urls)).sorted { $0.lastPathComponent < $1.lastPathComponent }
            lastExport = result
        } catch {
            alertMessage = "Couldn't write the files: \(error.localizedDescription)"
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return formatter.string(from: .now)
    }

    #if os(macOS)
    func revealLastExport() {
        guard let url = lastExport?.summary.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealProjectFolder() {
        guard let url = session?.outputDirectoryURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    #endif
}

private extension Float {
    func clamped(_ lo: Float, _ hi: Float) -> Float { Swift.min(hi, Swift.max(lo, self)) }
}

// MARK: - Song projects (Milestone 6)

extension StudioViewModel {
    /// Creates a song project: the stems are copied in, the vocal is cut
    /// into phrases at its breaths, and pasted lyrics are laid over them.
    /// A song project from a full song (singer and music together): the song
    /// is separated into a vocal stem and a backing track first.
    func createSongProject(name: String, fullSong: URL, lyrics: String) {
        createSongProject(name: name, vocal: nil, backing: nil, fullSong: fullSong, lyrics: lyrics)
    }

    func createSongProject(name rawName: String, vocal: URL?, backing: URL?, fullSong: URL? = nil, lyrics: String) {
        guard !isSlicing, let source = fullSong ?? vocal else { return }
        if fullSong != nil, !songSplitterInstalled {
            alertMessage = "Set up the song splitter first (in the New Song window or Settings)."
            return
        }
        stopAll()
        stopGeneratingScripts()
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (trimmed.isEmpty ? source.deletingPathExtension().lastPathComponent : trimmed).replacingOccurrences(of: "/", with: "-")
        let directory: URL
        do {
            directory = try Self.newProjectDirectory(named: name)
        } catch {
            alertMessage = "Couldn't create the project folder: \(error.localizedDescription)"
            return
        }
        isShowingNewSong = false
        isSlicing = true
        sliceProgress = 0
        sliceTask = Task {
            defer { isSlicing = false; splitProgress = nil }
            let work = FileManager.default.temporaryDirectory.appending(path: "song-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: work) }
            do {
                var vocal = vocal, backing = backing
                if let fullSong {
                    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                    let v = work.appending(path: "vocal.wav"), b = work.appending(path: "backing.wav")
                    splitProgress = 0
                    let split = SongSplitter.split(song: fullSong, vocal: v, backing: b, script: Self.bundledScript("stems", "separate.py"))
                    try await withTaskCancellationHandler {
                        for await p in split.progress { splitProgress = p }
                        try await split.value
                    } onCancel: { split.cancel() }
                    splitProgress = nil
                    vocal = v
                    backing = b
                }
                guard let vocal else { return }
                let job = SongProjectBuilder.make(name: name, directory: directory, vocal: vocal, backing: backing, lyrics: lyrics)
                for await p in job.progress { sliceProgress = p }
                let newSession = try await job.value
                songHeard = [:]
                session = newSession
                coachingNotes = [:]
                activeIndex = 0
                activeClipChanged()
                lastExport = nil
                lastSongExport = nil
                UserDefaults.standard.set(directory.path, forKey: Keys.lastProject)
                noteRecentProject(directory.path)
                generateScripts()
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: directory)
            } catch StudioAudioError.noSpeechFound {
                try? FileManager.default.removeItem(at: directory)
                alertMessage = fullSong != nil
                    ? "No singer was found in this song after separating it. If it's an instrumental, there's nothing to sing along to; a song project needs a singer."
                    : "No singing was found in the vocal track. Choose the track with the singer alone on it."
            } catch {
                try? FileManager.default.removeItem(at: directory)
                alertMessage = error.localizedDescription
            }
        }
    }

    /// Lays the pasted lyrics over the phrases using the words the
    /// recogniser caught as anchors. Runs once, after every phrase was heard.
    fileprivate func matchLyricsToHeardWords() {
        guard var s = session, let info = s.song, !info.lyricsMatched, !info.lyricWords.isEmpty,
              s.clips.allSatisfy(\.isTranscribed) else { return }
        let phrases = s.clips.map { clip in
            LyricsAligner.Phrase(
                duration: clip.duration,
                sungDuration: PitchAnalysis.voicedSpan(clip.referencePitch).map { $0.upperBound - $0.lowerBound } ?? clip.duration,
                heard: songHeard[clip.id] ?? []
            )
        }
        guard phrases.contains(where: { !$0.heard.isEmpty }) else { return }
        let laid = LyricsAligner.assign(lyrics: info.lyricWords, to: phrases)
        // Phrases you've already sung (or corrected) keep their words.
        for i in s.clips.indices where s.clips[i].userTakes.isEmpty {
            s.clips[i].words = laid[i]
            s.clips[i].transcriptText = laid[i].map(\.word).joined(separator: " ")
        }
        s.song?.lyricsMatched = true
        session = s
        persist()
    }

    // MARK: Listening

    /// R in a song: the phrase with the singer and the backing, in your key.
    fileprivate func playSongPhrase() {
        guard let info = song, let clip = activeClip else { return }
        do {
            try audio.play(stems: stems(info, vocal: info.referenceLevel), from: clip.startTime, to: clip.endTime, semitones: info.keyShift)
            transport = .playingReference
        } catch {
            alertMessage = "Couldn't play the phrase: \(error.localizedDescription)"
        }
    }

    /// Your take over the backing, from where it began in the song.
    /// False when the take has no place in the song (then it plays alone).
    fileprivate func playSungTake(_ takeIndex: Int, of clip: PhraseClip) -> Bool {
        guard let info = song, let backing = info.backingURL,
              let start = clip.takeSongStarts[clip.userTakes[takeIndex].lastPathComponent] else { return false }
        let take = clip.userTakes[takeIndex]
        let from = max(0, start)
        let length = duration(of: take) ?? (clip.duration + Self.songCountIn + 1)
        do {
            // The backing in the key you sang in; your voice as recorded.
            let key = clip.singingEvaluations[take.lastPathComponent]?.keyShift ?? info.keyShift
            try audio.play(
                stems: [.init(url: take, volume: 1, start: start, semitones: 0), .init(url: backing, volume: info.backingLevel, semitones: key)],
                from: from, to: start + length
            )
            takePlayFrom = from
            transport = .playingTake(takeIndex)
            return true
        } catch {
            return false
        }
    }

    /// The vocal first (it sets the length), then the backing.
    private func stems(_ info: SongInfo, vocal level: Float) -> [AudioEngineManager.Stem] {
        var out = [AudioEngineManager.Stem(url: info.vocalURL, volume: level)]
        if let b = info.backingURL { out.append(.init(url: b, volume: info.backingLevel)) }
        return out
    }

    // MARK: Recording over the backing

    /// Space in a song: the backing (and a quiet guide) starts a little
    /// before the phrase and you sing along; the take stops itself just
    /// after the phrase ends.
    fileprivate func startSongRecording() {
        guard let s = session, let info = s.song, let clip = activeClip else { return }
        stopPlayback()
        let url = Self.nextTakeURL(for: clip, in: s.takesDirectory)
        let clipIndex = activeIndex
        transport = .recording
        liveSongStart = nil
        liveSongPlayFrom = nil
        Task {
            do {
                try await audio.startRecording(to: url, keepPlayback: true, singing: true)
                guard transport == .recording, activeIndex == clipIndex else {
                    audio.stopRecording()
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                pendingTake = (url, clipIndex)
                let from = max(0, clip.startTime - Self.songCountIn)
                let to = clip.endTime + 0.6
                let clock = audio.recordingClock
                try audio.play(stems: stems(info, vocal: recordingGuideLevel(info)), from: from, to: to, semitones: info.keyShift)
                // What you sing at song time t lands in the take at
                // t − from + clock + the delays out to your ears and back in.
                liveSongPlayFrom = from
                liveSongStart = from - clock - audio.stemStartDelay - audio.outputLatency - audio.inputLatency
                try? await Task.sleep(for: .seconds(3))
                if transport == .recording, pendingTake?.url == url, audio.recordedDuration == 0 {
                    discardRecording()
                    audio.stopPlayback()
                    alertMessage = "No sound is coming from the microphone\(micName). Check it in Shadow Studio ▸ Settings."
                }
            } catch {
                if transport == .recording {
                    audio.stopRecording()
                    try? FileManager.default.removeItem(at: url)
                    pendingTake = nil
                    transport = .idle
                }
                alertMessage = error.localizedDescription
            }
        }
    }

    /// Scores a sung take on pitch (cents) and timing against the singer.
    fileprivate func evaluateSungTake(url: URL, clipIndex: Int) {
        guard let sessionID = session?.id, clips.indices.contains(clipIndex) else { return }
        let name = url.lastPathComponent
        let clip = clips[clipIndex]
        evaluatingTakes.insert(name)
        Task {
            defer { evaluatingTakes.remove(name) }
            do {
                async let userJob = PitchTrackerService.contour(of: url, singing: true)
                var reference = clip.referencePitch
                if reference.isEmpty, let ref = clip.referenceClipURL {
                    reference = try await PitchTrackerService.contour(of: ref, singing: true)
                }
                let user = try await userJob
                guard var s = session, s.id == sessionID, s.clips.indices.contains(clipIndex),
                      s.clips[clipIndex].id == clip.id, s.clips[clipIndex].userTakes.contains(url) else { return }
                let offset = s.clips[clipIndex].takeSongStarts[name].map { $0 - clip.startTime }
                let result = SingingScorer.score(reference: reference, user: user, userOffset: offset, keyShift: s.song?.keyShift ?? 0)
                s.clips[clipIndex].singingEvaluations[name] = result
                s.clips[clipIndex].takePitchMap[name] = user
                if s.clips[clipIndex].referencePitch.isEmpty { s.clips[clipIndex].referencePitch = reference }
                session = s
                persist()
                lastTakeResult = (clipIndex, result.overall)
            } catch {
                scriptError = "Couldn't check the take: \(error.localizedDescription)"
            }
        }
    }

    /// The sung score of the take on screen.
    var displayedSingingEvaluation: SingingEvaluation? {
        guard let name = displayedTakeName else { return nil }
        return activeClip?.singingEvaluations[name]
    }

    /// Phrase time (seconds from the clip start) of a take's first sample.
    func songOffset(of take: URL, in clip: PhraseClip) -> TimeInterval? {
        clip.takeSongStarts[take.lastPathComponent].map { $0 - clip.startTime }
    }

    /// While recording a song: phrase time of the take's first sample.
    var liveSongOffset: TimeInterval? {
        guard let start = liveSongStart, let clip = activeClip else { return nil }
        return start - clip.startTime
    }

    // MARK: Key and levels

    func setKeyShift(_ semitones: Int) {
        let k = min(SongInfo.keyShiftRange.upperBound, max(SongInfo.keyShiftRange.lowerBound, semitones))
        guard var s = session, s.song != nil, s.song?.keyShift != k else { return }
        if transport == .playingReference { stopPlayback() }
        s.song?.keyShift = k
        session = s
        persist()
    }

    func setSongLevel(guide: Float? = nil, backing: Float? = nil, reference: Float? = nil) {
        guard var s = session, var info = s.song else { return }
        if let guide { info.guideLevel = guide }
        if let backing { info.backingLevel = backing }
        if let reference { info.referenceLevel = reference }
        s.song = info
        session = s
        // Heard straight away while playing.
        if audio.isPlaying {
            audio.setStemVolumes([transport == .recording ? recordingGuideLevel(info) : info.referenceLevel, info.backingLevel])
        }
    }

    /// Saves the levels once a slider is let go.
    func saveSongLevels() { persist() }

    /// Chosen takes that were scored in a different key from the current one.
    var takesScoredInOtherKey: Int {
        guard let k = song?.keyShift else { return 0 }
        return clips.reduce(0) { n, c in
            n + (c.selectedTakeURL.flatMap { c.singingEvaluations[$0.lastPathComponent] }.map { $0.keyShift != k ? 1 : 0 } ?? 0)
        }
    }

    // MARK: Export

    /// Writes your vocal alone (on the song's timeline) and your vocal
    /// over the backing, in the key you sang in.
    func exportSong() {
        guard let s = session, let info = s.song, !isExporting else { return }
        stopAll()
        let placements: [SongMixer.Placement] = s.clips.compactMap { clip in
            guard let take = clip.selectedTakeURL, let start = clip.takeSongStarts[take.lastPathComponent] else { return nil }
            return .init(url: take, songStart: start, keep: max(0, clip.startTime - 0.15) ... clip.endTime + 0.4)
        }
        guard !placements.isEmpty else {
            alertMessage = "No sung takes to export yet. Record a phrase over the backing first."
            return
        }
        let stamp = Self.timestamp()
        let vocalOut = s.exportsDirectory.appending(path: "\(s.name)_vocal_\(stamp).wav")
        let mixOut = info.backingURL == nil ? nil : s.exportsDirectory.appending(path: "\(s.name)_mix_\(stamp).wav")
        let duration = Self.songDuration(info)
        isExporting = true
        exportProgress = 0
        Task {
            defer { isExporting = false }
            do {
                try FileManager.default.createDirectory(at: s.exportsDirectory, withIntermediateDirectories: true)
                let result = try await Task.detached(priority: .userInitiated) {
                    try SongMixer.render(
                        placements: placements, songDuration: duration,
                        backing: info.backingURL, backingLevel: info.backingLevel, keyShift: info.keyShift,
                        vocalOut: vocalOut, mixOut: mixOut
                    )
                }.value
                exportProgress = 1
                lastSongExport = result
            } catch {
                alertMessage = "Couldn't export the song: \(error.localizedDescription)"
            }
        }
    }

    /// Phrases with a sung take that can go into the export.
    var songExportableCount: Int {
        clips.filter { c in c.selectedTakeURL.map { c.takeSongStarts[$0.lastPathComponent] != nil } ?? false }.count
    }

    private static func songDuration(_ info: SongInfo) -> TimeInterval {
        func length(_ url: URL?) -> TimeInterval {
            guard let url, let f = try? AVAudioFile(forReading: url) else { return 0 }
            return Double(f.length) / f.processingFormat.sampleRate
        }
        return max(length(info.vocalURL), length(info.backingURL))
    }

    #if os(macOS)
    func revealSongExport() {
        guard let r = lastSongExport else { return }
        NSWorkspace.shared.activateFileViewerSelecting([r.mixURL, r.vocalURL].compactMap { $0 })
    }
    #endif
}

// MARK: - Reference in my voice (Milestone 7)

extension StudioViewModel {
    /// "My voice" applies to every project: recordings and songs convert the
    /// reference; scripts convert the Mac voice's reading of each line.
    var myVoiceApplies: Bool { session != nil }

    /// The key the converted phrase is made in (songs follow your key change).
    private var myVoiceSemitones: Int { isSongProject ? (song?.keyShift ?? 0) : 0 }

    /// The converted phrase, if it's been made for the current sample and key.
    func myVoiceURL(for clip: PhraseClip) -> URL? {
        guard let s = session, let sample = myVoiceSample else { return nil }
        let url = MyVoice.Store(project: s).convertedURL(phrase: clip.index, sample: sample, semitones: myVoiceSemitones)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func myVoiceProjectChanged() {
        myVoiceJobs.values.forEach { $0.cancel() }
        myVoiceJobs = [:]
        myVoiceConverting = []
        myVoicePlayWhenReady = nil
        myVoiceError = nil
        myVoiceShortBy = nil
        myVoiceBatchTask?.cancel()
        myVoiceBatchTask = nil
        myVoiceBatch = nil
        myVoiceSample = session == nil ? nil : (usesRecordedVoice ? recordedVoiceSample : session.flatMap { MyVoice.Store(project: $0).loadSample() })
    }

    /// Your recording is the voice in use (chosen, and made).
    var usesRecordedVoice: Bool { myVoiceSource == .recorded && recordedVoiceSample != nil }

    /// The voice file the converter copies.
    var myVoiceVoiceURL: URL? {
        if usesRecordedVoice { return MyVoice.recordedStore.sampleURL }
        return session.map { MyVoice.Store(project: $0).sampleURL }
    }

    /// Makes (or remakes, with `force`) your voice sample from your best takes.
    /// Returns false when there isn't enough of your voice yet.
    @discardableResult
    func buildMyVoiceSample(force: Bool = false) async -> Bool {
        guard let s = session else { return false }
        if usesRecordedVoice, let recorded = recordedVoiceSample {
            myVoiceShortBy = nil
            myVoiceSample = recorded
            return true
        }
        if myVoiceSample != nil, !force { return true }
        let store = MyVoice.Store(project: s)
        let candidates = MyVoice.candidates(from: s.clips)
        isBuildingMyVoiceSample = true
        defer { isBuildingMyVoiceSample = false }
        let sampleURL = store.sampleURL
        let built: MyVoice.Sample?
        do {
            built = try await Task.detached { try MyVoice.buildSample(from: candidates, to: sampleURL) }.value
        } catch {
            myVoiceError = "Couldn't make your voice sample: \(error.localizedDescription)"
            return false
        }
        guard session?.outputDirectoryURL == s.outputDirectoryURL else { return false }
        guard let sample = built else {
            let have = candidates.reduce(0.0) { $0 + (duration(of: $1.url) ?? 0) }
            myVoiceShortBy = max(0.5, MyVoice.minimumSeconds - have)
            return false
        }
        myVoiceShortBy = nil
        if sample.id != myVoiceSample?.id {
            try? store.save(sample)
            store.removeConverted(except: sample)
            myVoiceJobs.values.forEach { $0.cancel() }
            myVoiceJobs = [:]
        }
        myVoiceSample = sample
        return true
    }

    /// R with "My voice" on: play the converted phrase, converting it first if needed.
    func playMyVoiceReference() {
        guard let clip = activeClip else { return }
        if myVoicePlayWhenReady == clip.index { myVoicePlayWhenReady = nil; return }
        guard myVoiceInstalled else {
            alertMessage = "“My voice” needs the voice converter. Set it up in Settings ▸ My Voice (a one-time download of about 4 GB)."
            return
        }
        myVoiceError = nil
        if let url = myVoiceURL(for: clip) { playConverted(url, clip: clip); return }
        myVoicePlayWhenReady = clip.index
        Task {
            guard await buildMyVoiceSample() else { myVoicePlayWhenReady = nil; return }
            if let url = await convertForMyVoice(clip), myVoicePlayWhenReady == clip.index, activeClip?.index == clip.index {
                myVoicePlayWhenReady = nil
                if transport == .idle { playConverted(url, clip: clip) }
            } else if myVoicePlayWhenReady == clip.index {
                myVoicePlayWhenReady = nil
            }
            prefetchMyVoice(after: clip.index)
        }
    }

    /// Hands-free and Fix cues with "My voice" on: plays the phrase in your
    /// voice, waiting (with a message) while it's made. `play` gets nil when
    /// it can't be made (too few takes, or the conversion failed): play the
    /// original then. False when "My voice" isn't in use (nothing was done).
    func cueInMyVoice(
        _ clip: PhraseClip,
        message: @escaping @MainActor (String?) -> Void,
        stillWanted: @escaping @MainActor () -> Bool,
        play: @escaping @MainActor (URL?) -> Void
    ) -> Bool {
        guard useMyVoice, myVoiceApplies, myVoiceInstalled, clip.referenceClipURL != nil else { return false }
        if let url = myVoiceURL(for: clip) {
            play(url)
            prefetchMyVoice(after: clip.index)
            return true
        }
        // Rough wait: this Mac's last conversion speed, else a base M1's.
        let rate = myVoiceLastTiming.map { $0.seconds / max(0.5, $0.length) } ?? 4.5
        message("Making phrase \(clip.index + 1) in your voice… (about \(max(5, Int((clip.duration * rate).rounded()))) s)")
        Task {
            let url = await buildMyVoiceSample() ? await convertForMyVoice(clip) : nil
            guard stillWanted() else { return }
            message(nil)
            play(url)
            prefetchMyVoice(after: clip.index)
        }
        return true
    }

    /// Makes the next two phrases ready while you work on this one
    /// (the helper does one at a time, in order).
    private func prefetchMyVoice(after index: Int) {
        let next = clips.filter { $0.index == index + 1 || $0.index == index + 2 }.filter { myVoiceURL(for: $0) == nil }
        for clip in next.sorted(by: { $0.index < $1.index }) {
            Task { _ = await convertForMyVoice(clip) }
        }
    }

    /// Converts one phrase (once; concurrent asks share the job).
    func convertForMyVoice(_ clip: PhraseClip) async -> URL? {
        guard let s = session, let sample = myVoiceSample, let source = clip.referenceClipURL else { return nil }
        let semitones = myVoiceSemitones
        let out = MyVoice.Store(project: s).convertedURL(phrase: clip.index, sample: sample, semitones: semitones)
        return await convertMyVoice(source: source, out: out, mode: isSongProject ? .singing : .speech, semitones: semitones, index: clip.index, length: clip.duration)
    }

    /// Runs one conversion through the helper (shared when asked twice).
    private func convertMyVoice(source: URL, out: URL, mode: MyVoice.Mode, semitones: Int, index: Int, length: Double) async -> URL? {
        guard session != nil else { return nil }
        if FileManager.default.fileExists(atPath: out.path) { return out }
        if let job = myVoiceJobs[out.path] { return await job.value }
        guard let voice = myVoiceVoiceURL else { return nil }
        let server = Self.myVoiceResource("server.py")
        let job = Task<URL?, Never> { [weak self] in
            await MainActor.run { _ = self?.myVoiceConverting.insert(index) }
            defer { Task { @MainActor in self?.myVoiceConverting.remove(index) } }
            do {
                let seconds = try await MyVoiceHelper.shared.convert(
                    source: source, voice: voice, out: out, mode: mode, semitones: semitones, steps: mode.steps, server: server
                )
                await MainActor.run { self?.myVoiceLastTiming = (seconds, length) }
                return out
            } catch {
                await MainActor.run { self?.myVoiceError = error.localizedDescription }
                return nil
            }
        }
        myVoiceJobs[out.path] = job
        let url = await job.value
        myVoiceJobs[out.path] = nil
        return url
    }

    /// Identifies a Mac-voice reading: its text, and its length (which
    /// changes with the voice and the pace).
    private func myVoiceLineKey(_ line: LineSpeaker.SpokenLine) -> String {
        MyVoice.sampleID(for: [line.text, String(line.buffer.frameLength), String(Int(line.buffer.format.sampleRate))])
    }

    /// A script line already made in your voice.
    func myVoiceLineURL(_ line: LineSpeaker.SpokenLine) -> URL? {
        guard let s = session, let sample = myVoiceSample else { return nil }
        let url = MyVoice.Store(project: s).convertedURL(lineKey: myVoiceLineKey(line), sample: sample)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The Mac voice's reading of a line, in your voice (made once). Nil when
    /// there isn't enough of your voice yet or the conversion failed.
    func myVoiceLine(_ line: LineSpeaker.SpokenLine, index: Int) async -> URL? {
        guard myVoiceInstalled, await buildMyVoiceSample(), let s = session, let sample = myVoiceSample else { return nil }
        let key = myVoiceLineKey(line)
        let out = MyVoice.Store(project: s).convertedURL(lineKey: key, sample: sample)
        if FileManager.default.fileExists(atPath: out.path) { return out }
        let source = FileManager.default.temporaryDirectory.appending(path: "ShadowStudioMyVoice/line_\(key).wav")
        do {
            try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try MyVoice.writeBuffer(line.buffer, to: source)
        } catch {
            myVoiceError = "Couldn't prepare the line: \(error.localizedDescription)"
            return nil
        }
        let length = Double(line.buffer.frameLength) / line.buffer.format.sampleRate
        return await convertMyVoice(source: source, out: out, mode: .speech, semitones: 0, index: index, length: length)
    }

    /// Script projects: reads and converts the next two lines ahead.
    private func prefetchMyVoiceLines(after index: Int) {
        let next = clips.filter { $0.index == index + 1 || $0.index == index + 2 }.sorted { $0.index < $1.index }
        for clip in next where !clip.transcriptText.isEmpty {
            Task {
                guard let line = await renderScriptLine(clip), useMyVoice else { return }
                _ = await myVoiceLine(line, index: clip.index)
            }
        }
    }

    /// The Mac voice's reading of a script line, exactly as R plays it (so
    /// lines made ahead or by "make all" are the ones R finds).
    func renderScriptLine(_ clip: PhraseClip) async -> LineSpeaker.SpokenLine? {
        guard !clip.transcriptText.isEmpty else { return nil }
        let words = clip.words.map(\.word).joined(separator: " ")
        // Match the karaoke pace roughly: the voice's normal rate is ≈ 180 WPM.
        let speed = Float(scriptPace(for: clip) / 180).clamped(0.6, 1.3)
        return await speaker.render(words, speed: speed)
    }

    // MARK: Make all in my voice

    /// Makes every phrase (or script line) of the project in your voice, in
    /// order, in the background. Ones already made are skipped quickly.
    func makeAllInMyVoice() {
        guard myVoiceBatchTask == nil else { return }
        let list = clips
        myVoiceBatchTask = Task { await makeInMyVoice(list) }
    }

    func stopMakingAllInMyVoice() {
        myVoiceBatchTask?.cancel()
        myVoiceBatchTask = nil
        myVoiceBatch = nil
    }

    /// Makes these phrases in your voice, one by one. Returns phrase index →
    /// file for the ones made, or nil when it couldn't start or was stopped.
    private func makeInMyVoice(_ list: [PhraseClip]) async -> [Int: URL]? {
        defer { myVoiceBatchTask = nil }
        guard myVoiceInstalled else {
            alertMessage = "“My voice” needs the voice converter. Set it up in Settings ▸ My Voice."
            return nil
        }
        guard await buildMyVoiceSample() else {
            alertMessage = "There isn't enough of your voice yet. Record your voice in Settings ▸ My Voice (about 25 seconds of reading), or record about \(Int((myVoiceShortBy ?? MyVoice.minimumSeconds).rounded(.up))) s more of takes in this project."
            return nil
        }
        let script = isScriptProject
        let todo = list.filter { script ? !$0.transcriptText.isEmpty : $0.referenceClipURL != nil }.sorted { $0.index < $1.index }
        let length: (PhraseClip) -> Double = { [unowned self] c in script ? estimatedDuration(of: c) : c.duration }
        func secondsLeft(after i: Int) -> Double {
            let rate = myVoiceLastTiming.map { $0.seconds / max(0.5, $0.length) } ?? 4.5
            return todo[(i + 1)...].filter { script || myVoiceURL(for: $0) == nil }.reduce(0) { $0 + length($1) * rate }
        }
        myVoiceBatch = (0, todo.count, 0, todo.isEmpty ? nil : secondsLeft(after: -1))
        var made: [Int: URL] = [:]
        var lastError: String?
        for (i, clip) in todo.enumerated() {
            if Task.isCancelled { break }
            var url: URL?
            if script {
                if let line = await renderScriptLine(clip) { url = await myVoiceLine(line, index: clip.index) }
            } else {
                url = myVoiceURL(for: clip)
                if url == nil { url = await convertForMyVoice(clip) }
            }
            if Task.isCancelled { break }
            if let url { made[clip.index] = url } else { lastError = myVoiceError }
            myVoiceBatch = (i + 1, todo.count, (myVoiceBatch?.failed ?? 0) + (url == nil ? 1 : 0), secondsLeft(after: i))
        }
        let failed = myVoiceBatch?.failed ?? 0
        myVoiceBatch = nil
        if Task.isCancelled { return nil }
        if failed > 0 {
            alertMessage = "\(failed) of \(todo.count) \(script ? "lines" : "phrases") couldn't be made in your voice\(lastError.map { ": \($0)" } ?? ".")"
        }
        return made
    }

    /// The phrases for an export in your voice: each phrase's "take" is the
    /// one made in your voice (made first when missing).
    func myVoiceExportClips(_ list: [PhraseClip]) async -> [PhraseClip]? {
        let task = Task { await makeInMyVoice(list) }
        myVoiceBatchTask = task
        guard let made = await task.value else { return nil }
        return list.map { clip in
            var c = clip
            if let url = made[clip.index] {
                c.userTakes = [url]
                c.selectedTakeIndex = 0
            } else {
                c.userTakes = []
                c.selectedTakeIndex = nil
            }
            return c
        }
    }

    // MARK: Recording your voice sample

    /// Starts recording you reading, for the voice sample every project can use.
    func startVoiceSampleRecording() {
        guard !isRecordingVoiceSample else { return }
        discardPendingVoiceRecording()
        stopAll()
        let store = MyVoice.recordedStore
        do {
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        } catch {
            voiceSampleMessage = ("Couldn't make the folder: \(error.localizedDescription)", false)
            return
        }
        let url = store.directory.appending(path: "recording-\(Self.timestamp()).wav")
        voiceSampleURL = url
        voiceSampleMessage = nil
        isRecordingVoiceSample = true
        Task {
            do {
                try await audio.startRecording(to: url)
            } catch {
                isRecordingVoiceSample = false
                voiceSampleMessage = ("The microphone didn't start: \(error.localizedDescription)", false)
                return
            }
            guard isRecordingVoiceSample else { audio.stopRecording(); return }
            voiceSampleAutoStop = Task {
                try? await Task.sleep(for: .seconds(40))
                if !Task.isCancelled, isRecordingVoiceSample { finishVoiceSampleRecording() }
            }
        }
    }

    /// Stops recording. A recording with enough voice is held for you to
    /// play back and then use (`useVoiceSampleRecording`) or record again;
    /// until then the voice in use doesn't change.
    func finishVoiceSampleRecording() {
        guard isRecordingVoiceSample, let url = voiceSampleURL else { return }
        voiceSampleAutoStop?.cancel()
        audio.stopRecording()
        isRecordingVoiceSample = false
        voiceSampleURL = nil
        Task {
            let seconds = await Task.detached { MyVoice.voiceSeconds(in: url) }.value ?? 0
            guard seconds >= MyVoice.minimumSeconds else {
                try? FileManager.default.removeItem(at: url)
                voiceSampleMessage = ("Only \(Int(seconds.rounded())) s of your voice was heard. Read the whole passage and try again.", false)
                return
            }
            pendingVoiceRecording = url
            voiceSampleMessage = ("Recorded. Play it back, then use it or record again.", true)
        }
    }

    /// Makes the held recording the voice every project uses.
    func useVoiceSampleRecording() {
        guard let url = pendingVoiceRecording else { return }
        stopAll()
        let store = MyVoice.recordedStore
        Task {
            let sample = await Task.detached { try? MyVoice.buildRecordedSample(from: url, store: store) }.value
            guard let sample else {
                voiceSampleMessage = ("Couldn't use that recording. Try recording again.", false)
                return
            }
            pendingVoiceRecording = nil
            // Keep only this recording.
            let files = (try? FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)) ?? []
            for f in files where f.lastPathComponent.hasPrefix("recording-") && f != url { try? FileManager.default.removeItem(at: f) }
            recordedVoiceSample = sample
            voiceSampleMessage = ("Using this recording. Every project can use it now.", true)
            if myVoiceSource == .recorded {
                if let s = session { MyVoice.Store(project: s).removeConverted(except: sample) }
                myVoiceProjectChanged()
            }
        }
    }

    /// Throws away a recording that wasn't used; the voice in use stays.
    func discardPendingVoiceRecording() {
        guard let url = pendingVoiceRecording else { return }
        if audio.isPlaying { stopAll() }
        try? FileManager.default.removeItem(at: url)
        pendingVoiceRecording = nil
    }

    func cancelVoiceSampleRecording() {
        guard isRecordingVoiceSample else { return }
        voiceSampleAutoStop?.cancel()
        audio.stopRecording()
        isRecordingVoiceSample = false
        if let url = voiceSampleURL { try? FileManager.default.removeItem(at: url) }
        voiceSampleURL = nil
    }

    /// Plays the recording waiting to be used, else the voice sample in use.
    func playVoiceSample() {
        guard let url = pendingVoiceRecording ?? myVoiceVoiceURL, FileManager.default.fileExists(atPath: url.path) else { return }
        stopAll()
        try? audio.play(url: url)
    }

    func deleteRecordedVoiceSample() {
        try? FileManager.default.removeItem(at: MyVoice.recordedStore.directory)
        recordedVoiceSample = nil
        voiceSampleMessage = nil
        myVoiceProjectChanged()
    }

    func playConverted(_ url: URL, clip: PhraseClip) {
        do {
            if isSongProject, let info = song {
                // Already in your key; the backing is transposed to match.
                var stems: [AudioEngineManager.Stem] = [.init(url: url, volume: info.referenceLevel, start: clip.startTime, semitones: 0)]
                if let b = info.backingURL { stems.append(.init(url: b, volume: info.backingLevel, semitones: info.keyShift)) }
                try audio.play(stems: stems, from: clip.startTime, to: clip.endTime)
            } else {
                try audio.play(url: url, speed: speed)
            }
            transport = .playingReference
        } catch {
            alertMessage = "Couldn't play the phrase in your voice: \(error.localizedDescription)"
        }
    }

    /// Settings ▸ My Voice ▸ Set Up.
    func setUpMyVoice() {
        guard myVoiceSetupStep == nil else { return }
        myVoiceSetupError = nil
        myVoiceSetupStep = (0, 5, "Starting")
        let stream = MyVoiceInstaller.install(setupScript: Self.myVoiceResource("setup.sh"), server: Self.myVoiceResource("server.py"))
        Task {
            for await event in stream {
                switch event {
                case let .step(n, total, text): myVoiceSetupStep = (n, total, text)
                case .finished:
                    myVoiceSetupStep = nil
                    myVoiceInstalled = true
                    refreshMyVoiceDiskSize()
                case let .failed(why):
                    myVoiceSetupStep = nil
                    myVoiceSetupError = why
                    myVoiceInstalled = MyVoiceHelper.isInstalled
                }
            }
        }
    }

    /// Settings ▸ My Voice ▸ Remove: deletes the converter (your converted phrases stay in the projects).
    func removeMyVoice() {
        Task {
            await MyVoiceHelper.shared.stop()
            do { try MyVoiceInstaller.remove() } catch { alertMessage = "Couldn't remove the voice converter: \(error.localizedDescription)" }
            myVoiceInstalled = MyVoiceHelper.isInstalled
            myVoiceDiskSize = nil
        }
    }

    func refreshMyVoiceDiskSize() {
        Task {
            let size = await Task.detached { MyVoiceHelper.installedSize() }.value
            myVoiceDiskSize = size
        }
    }

    /// Bundled with the app (Contents/Resources/myvoice); the source tree when run from Xcode or `swift run`.
    static func myVoiceResource(_ name: String) -> URL { bundledScript("myvoice", name) }

    /// A helper script bundled with the app (Contents/Resources/<folder>);
    /// the source tree's scripts/<folder> when run from Xcode or `swift run`.
    static func bundledScript(_ folder: String, _ name: String) -> URL {
        if let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: folder) { return url }
        #if DEBUG
        // Only in debug builds, so a released app doesn't carry the build machine's folder path.
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "scripts/\(folder)/\(name)")
        #else
        return Bundle.main.bundleURL.appending(path: "Contents/Resources/\(folder)/\(name)")
        #endif
    }

    // MARK: Song splitter

    /// Downloads and sets up the song splitter (Demucs), with progress.
    func setUpSongSplitter() {
        guard songSplitterSetupStep == nil else { return }
        songSplitterSetupError = nil
        songSplitterSetupStep = (0, 4, "Starting")
        let stream = SongSplitter.install(setupScript: Self.bundledScript("stems", "setup.sh"), script: Self.bundledScript("stems", "separate.py"))
        Task {
            for await event in stream {
                switch event {
                case let .step(n, total, text): songSplitterSetupStep = (n, total, text)
                case .finished:
                    songSplitterSetupStep = nil
                    songSplitterInstalled = true
                    refreshSongSplitterDiskSize()
                case let .failed(why):
                    songSplitterSetupStep = nil
                    songSplitterSetupError = why
                    songSplitterInstalled = SongSplitter.isInstalled
                }
            }
        }
    }

    func removeSongSplitter() {
        do { try SongSplitter.remove() } catch { alertMessage = "Couldn't remove the song splitter: \(error.localizedDescription)" }
        songSplitterInstalled = SongSplitter.isInstalled
        songSplitterDiskSize = nil
    }

    func refreshSongSplitterDiskSize() {
        Task {
            let size = await Task.detached { SongSplitter.installedSize() }.value
            songSplitterDiskSize = size
        }
    }
}
