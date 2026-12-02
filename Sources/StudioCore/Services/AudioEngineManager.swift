import AVFoundation
import Accelerate
import Foundation
import Observation

/// Playback (with pitch-preserving speed control) and microphone recording.
///
/// Two engines keep the paths independent: the playback engine never touches
/// the input node, so the mic (and its privacy indicator) is only open while a
/// take is being recorded, and differing input/output sample rates can't
/// clash.
@MainActor
@Observable
public final class AudioEngineManager {
    public enum PlaybackSpeed: Float, CaseIterable, Identifiable, Codable, Sendable {
        case slow = 0.75
        case medium = 0.9
        case normal = 1.0
        public var id: Float { rawValue }
        public var label: String {
            switch self {
            case .slow: "0.75×"
            case .medium: "0.9×"
            case .normal: "1.0×"
            }
        }
    }

    // MARK: Observable state

    /// Smoothed microphone level, 0…1 (−60 dBFS … 0 dBFS).
    public private(set) var inputLevel: Float = 0
    /// Peak-hold for the meter, 0…1.
    public private(set) var inputPeak: Float = 0
    public private(set) var isPlaying = false
    public private(set) var isRecording = false
    /// 0…1 position of the current playback.
    public private(set) var playbackProgress: Double = 0
    /// Position of the current playback in the file's own seconds (so it
    /// lines up with word timings at any speed).
    public private(set) var playbackTime: TimeInterval = 0
    /// Pitch of the take being recorded, 10 ms apart, seconds from take start.
    public private(set) var livePitch: [PitchPoint] = []
    /// Seconds recorded so far in the current take.
    public private(set) var recordedDuration: TimeInterval = 0
    /// Called on the main actor when a playback reaches its end naturally.
    public var onPlaybackFinished: (() -> Void)?
    /// Raw level of each recorded buffer (dBFS) and the take time, on the main actor.
    public var onInputLevel: ((Float, TimeInterval) -> Void)?

    #if os(macOS)
    /// Microphone to record from (device UID); nil = the system default.
    public var inputDeviceUID: String?
    /// Speakers / headphones to play through (device UID); nil = the system default.
    public var outputDeviceUID: String? {
        didSet { if outputDeviceUID != oldValue { applyOutputDevice() } }
    }
    #endif

    // MARK: Playback graph

    private let playbackEngine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private var connectedFormat: AVAudioFormat?
    /// Song projects: the stems play side by side through their own mixer
    /// and transposer.
    private var stemPlayers: [AVAudioPlayerNode] = []
    /// Each stem has its own transposer, so a take can play untouched over
    /// a transposed backing.
    private var stemPitches: [AVAudioUnitTimePitch] = []
    private var stemFormats: [AVAudioFormat?] = []
    private var playbackToken = 0
    private var progressTask: Task<Void, Never>?
    /// The node whose clock the next progress run follows (default: `player`).
    private var progressNode: AVAudioPlayerNode?

    // MARK: Recording

    private var recordEngine: AVAudioEngine?
    private var sink: RecordingSink?
    #if os(macOS)
    private var capture: CaptureRecorder?
    #endif

    public init() {
        playbackEngine.attach(player)
        playbackEngine.attach(timePitch)
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: playbackEngine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleConfigurationChange() }
        }
    }

    // MARK: - Permissions

    public static func microphonePermission() async -> Bool {
        #if os(macOS)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
        #else
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .undetermined: return await AVAudioApplication.requestRecordPermission()
        default: return false
        }
        #endif
    }

    // MARK: - Playback

    /// Plays `url` from the start. `speed` changes tempo without changing pitch.
    public func play(url: URL, speed: PlaybackSpeed = .normal) throws {
        let file = try AVAudioFile(forReading: url)
        try start(format: file.processingFormat, speed: speed, totalFrames: file.length) { token in
            self.player.scheduleFile(
                file, at: nil, completionCallbackType: .dataPlayedBack,
                completionHandler: Self.makeCompletion(manager: self, token: token)
            )
        }
    }

    /// Plays part of a file (`from`…`to` seconds); `playbackTime` counts from `from`.
    public func play(url: URL, from startTime: TimeInterval, to endTime: TimeInterval, speed: PlaybackSpeed = .normal) throws {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        let first = min(file.length, AVAudioFramePosition(max(0, startTime) * rate))
        let count = AVAudioFrameCount(max(0, min(Double(file.length - first), (endTime - startTime) * rate)))
        guard count > 0 else { throw StudioAudioError.emptyAudio(url) }
        try start(format: file.processingFormat, speed: speed, totalFrames: AVAudioFramePosition(count)) { token in
            self.player.scheduleSegment(
                file, startingFrame: first, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack,
                completionHandler: Self.makeCompletion(manager: self, token: token)
            )
        }
    }

    /// Plays audio already in memory (the Mac voice reading a line).
    public func play(buffer: AVAudioPCMBuffer, speed: PlaybackSpeed = .normal) throws {
        try start(format: buffer.format, speed: speed, totalFrames: AVAudioFramePosition(buffer.frameLength)) { token in
            self.player.scheduleBuffer(
                buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack,
                completionHandler: Self.makeCompletion(manager: self, token: token)
            )
        }
    }

    private func start(
        format: AVAudioFormat, speed: PlaybackSpeed, totalFrames: AVAudioFramePosition, schedule: (Int) -> Void
    ) throws {
        stopPlayback()
        #if os(iOS)
        try configureSession()
        #endif
        if connectedFormat != format {
            let wasRunning = playbackEngine.isRunning
            if wasRunning { playbackEngine.stop() }
            // The time-pitch unit can't resample, so its input and output must
            // share the file's format; the main mixer converts to the device rate.
            playbackEngine.disconnectNodeOutput(player)
            playbackEngine.disconnectNodeOutput(timePitch)
            playbackEngine.connect(player, to: timePitch, format: format)
            playbackEngine.connect(timePitch, to: playbackEngine.mainMixerNode, format: format)
            connectedFormat = format
        }
        timePitch.rate = speed.rawValue
        timePitch.pitch = 0
        if !playbackEngine.isRunning {
            playbackEngine.prepare()
            try playbackEngine.start()
        }
        playbackToken += 1
        let token = playbackToken
        schedule(token)
        player.play()
        isPlaying = true
        playbackProgress = 0
        playbackTime = 0
        startProgressUpdates(token: token, totalFrames: totalFrames, sampleRate: format.sampleRate)
    }

    /// One file in a stem playback.
    public struct Stem: Sendable {
        public var url: URL
        public var volume: Float
        /// Song time of the file's first sample (0 for stems; where a take began).
        public var start: TimeInterval
        /// Transpose this stem (nil: the playback's `semitones`).
        public var semitones: Int?
        public init(url: URL, volume: Float, start: TimeInterval = 0, semitones: Int? = nil) {
            self.url = url
            self.volume = volume
            self.start = start
            self.semitones = semitones
        }
    }

    /// Plays several files together (a song's vocal and backing) from
    /// `startTime` to `endTime` seconds, transposed by `semitones`.
    /// `playbackTime` counts from `startTime`; the first stem sets the length.
    public func play(stems: [Stem], from startTime: TimeInterval, to endTime: TimeInterval, semitones: Int = 0) throws {
        guard !stems.isEmpty else { return }
        stopPlayback()
        #if os(iOS)
        try configureSession()
        #endif
        let files = try stems.map { try AVAudioFile(forReading: $0.url) }
        while stemPlayers.count < files.count {
            let node = AVAudioPlayerNode()
            let pitch = AVAudioUnitTimePitch()
            playbackEngine.attach(node)
            playbackEngine.attach(pitch)
            stemPlayers.append(node)
            stemPitches.append(pitch)
            stemFormats.append(nil)
        }
        let wasRunning = playbackEngine.isRunning
        var rewired = false
        func rewire() {
            if !rewired, wasRunning { playbackEngine.stop() }
            rewired = true
        }
        for (i, file) in files.enumerated() where stemFormats[i] != file.processingFormat {
            rewire()
            // The transposer can't resample: it runs at the file's format and
            // the main mixer converts.
            playbackEngine.disconnectNodeOutput(stemPlayers[i])
            playbackEngine.disconnectNodeOutput(stemPitches[i])
            playbackEngine.connect(stemPlayers[i], to: stemPitches[i], format: file.processingFormat)
            playbackEngine.connect(stemPitches[i], to: playbackEngine.mainMixerNode, format: file.processingFormat)
            stemFormats[i] = file.processingFormat
        }
        for (i, stem) in stems.enumerated() {
            stemPitches[i].pitch = Float((stem.semitones ?? semitones) * 100)
            stemPitches[i].rate = 1
        }
        if !playbackEngine.isRunning {
            playbackEngine.prepare()
            try playbackEngine.start()
        }
        playbackToken += 1
        let token = playbackToken
        var lead: (frames: AVAudioFramePosition, rate: Double) = (0, 48_000)
        for (i, file) in files.enumerated() {
            let rate = file.processingFormat.sampleRate
            let first = min(file.length, AVAudioFramePosition(max(0, startTime - stems[i].start) * rate))
            let count = AVAudioFrameCount(max(0, min(Double(file.length - first), (endTime - startTime) * rate)))
            let node = stemPlayers[i]
            node.volume = stems[i].volume
            if i == 0 { lead = (AVAudioFramePosition(count), rate) }
            guard count > 0 else {
                if i == 0 { throw StudioAudioError.emptyAudio(stems[i].url) }
                continue
            }
            node.scheduleSegment(
                file, startingFrame: first, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack,
                completionHandler: i == 0 ? Self.makeCompletion(manager: self, token: token) : nil
            )
        }
        // Start together.
        stemStartDelay = files.count > 1 ? 0.03 : 0
        let startAt = files.count > 1 ? AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: stemStartDelay)) : nil
        for node in stemPlayers.prefix(files.count) { node.play(at: startAt) }
        isPlaying = true
        playbackProgress = 0
        playbackTime = 0
        progressNode = stemPlayers[0]
        startProgressUpdates(token: token, totalFrames: lead.frames, sampleRate: lead.rate)
    }

    /// How long after `play(stems:)` returns the stems actually start.
    public private(set) var stemStartDelay: TimeInterval = 0

    /// Changes the stems' levels while they play.
    public func setStemVolumes(_ volumes: [Float]) {
        for (node, v) in zip(stemPlayers, volumes) { node.volume = v }
    }

    /// Delay from scheduling a sound to hearing it (seconds).
    public var outputLatency: TimeInterval {
        let l = playbackEngine.outputNode.presentationLatency
        return l.isFinite && l >= 0 && l < 0.5 ? l : 0
    }

    /// Delay from the microphone to the take file (seconds, best guess).
    public var inputLatency: TimeInterval {
        if let l = recordEngine?.inputNode.presentationLatency, l.isFinite, l >= 0, l < 0.5 { return l + 0.01 }
        return 0.015
    }

    /// Seconds written to the take right now (read straight from the writer).
    public var recordingClock: TimeInterval { sink?.seconds ?? 0 }

    #if os(macOS)
    /// Sends playback to the chosen output (or back to the default).
    private func applyOutputDevice() {
        stopPlayback()
        if playbackEngine.isRunning { playbackEngine.stop() }
        let id = AudioDeviceService.device(uid: outputDeviceUID)?.id ?? AudioDeviceService.defaultDevice(input: false)
        if let id, let unit = playbackEngine.outputNode.audioUnit {
            AudioDeviceService.setDevice(id, on: unit)
        }
        connectedFormat = nil
        stemFormats = stemFormats.map { _ in nil }
    }
    #endif

    /// Changes the speed of the playback in progress (and future ones).
    public func setSpeed(_ speed: PlaybackSpeed) {
        timePitch.rate = speed.rawValue
    }

    public func stopPlayback() {
        guard isPlaying || player.isPlaying || stemPlayers.contains(where: \.isPlaying) else { return }
        playbackToken += 1  // ignore the completion fired by stop()
        player.stop()
        for node in stemPlayers { node.stop() }
        finishPlayback(natural: false)
    }

    nonisolated private static func makeCompletion(manager: AudioEngineManager, token: Int) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { [weak manager] _ in
            Task { @MainActor in manager?.playbackDidFinish(token: token) }
        }
    }

    private func playbackDidFinish(token: Int) {
        guard token == playbackToken else { return }
        finishPlayback(natural: true)
    }

    private func finishPlayback(natural: Bool) {
        progressTask?.cancel()
        progressTask = nil
        isPlaying = false
        playbackProgress = natural ? 1 : 0
        playbackTime = 0
        if natural { onPlaybackFinished?() }
    }

    private func startProgressUpdates(token: Int, totalFrames: AVAudioFramePosition, sampleRate: Double) {
        progressTask?.cancel()
        let node = progressNode ?? player
        progressNode = nil
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, token == self.playbackToken else { return }
                if let nodeTime = node.lastRenderTime,
                   let playerTime = node.playerTime(forNodeTime: nodeTime),
                   totalFrames > 0 {
                    let frame = min(Double(totalFrames), max(0, Double(playerTime.sampleTime)))
                    self.playbackProgress = frame / Double(totalFrames)
                    self.playbackTime = frame / sampleRate
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    private func handleConfigurationChange() {
        // Output device changed (e.g. headphones plugged in). The engine has
        // stopped itself; drop the current playback and rebuild on next play.
        if isPlaying {
            playbackToken += 1
            player.stop()
            for node in stemPlayers { node.stop() }
            finishPlayback(natural: false)
        }
        connectedFormat = nil
        stemFormats = stemFormats.map { _ in nil }
    }

    // MARK: - Recording

    /// Starts recording the microphone to `url` as a 48 kHz mono `.wav`.
    /// `keepPlayback` lets a playback run on (singing over the backing);
    /// `singing` widens the live pitch range.
    public func startRecording(to url: URL, bitDepth: Int = 24, keepPlayback: Bool = false, singing: Bool = false) async throws {
        guard !isRecording else { return }
        guard await Self.microphonePermission() else { throw StudioAudioError.microphonePermissionDenied }
        if !keepPlayback { stopPlayback() }
        #if os(iOS)
        try configureSession()
        #endif

        #if os(macOS)
        // A chosen microphone (connected): record through a capture session.
        if let device = AudioDeviceService.device(uid: inputDeviceUID) {
            let format = StudioAudioFormat.studioMono48k
            let file = try StudioAudioFormat.createWAV(at: url, sampleRate: format.sampleRate, channels: 1, bitDepth: bitDepth)
            let pitch = LivePitchTracker(sampleRate: format.sampleRate, singing: singing, onPoints: Self.makePitchHandler(manager: self))
            let sink = try RecordingSink(file: file, inputFormat: format, outputFormat: format, pitch: pitch)
            let write = Self.makeWriter(sink: sink, onLevel: Self.makeLevelHandler(manager: self))
            do {
                let capture = try CaptureRecorder(deviceUID: device.uid, format: format, onBuffer: write)
                capture.start()
                self.capture = capture
            } catch {
                sink.close()
                try? FileManager.default.removeItem(at: url)
                throw error
            }
            self.sink = sink
            beginTake()
            return
        }
        #endif
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw StudioAudioError.noInputDevice
        }
        let outFormat = StudioAudioFormat.studioMono48k
        let file = try StudioAudioFormat.createWAV(at: url, sampleRate: outFormat.sampleRate, channels: 1, bitDepth: bitDepth)
        let pitch = LivePitchTracker(sampleRate: outFormat.sampleRate, singing: singing, onPoints: Self.makePitchHandler(manager: self))
        let sink = try RecordingSink(file: file, inputFormat: inputFormat, outputFormat: outFormat, pitch: pitch)

        input.installTap(
            onBus: 0, bufferSize: 1024, format: inputFormat,
            block: Self.makeTap(sink: sink, onLevel: Self.makeLevelHandler(manager: self))
        )
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            sink.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        self.recordEngine = engine
        self.sink = sink
        beginTake()
    }

    private func beginTake() {
        inputLevel = 0
        inputPeak = 0
        recordedDuration = 0
        livePitch = []
        isRecording = true
    }

    /// Stops recording and returns the take's duration in seconds.
    @discardableResult
    public func stopRecording() -> TimeInterval {
        guard isRecording, let sink else { return 0 }
        #if os(macOS)
        capture?.stop()
        capture = nil
        #endif
        if let engine = recordEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        let duration = sink.close()
        recordEngine = nil
        self.sink = nil
        isRecording = false
        inputLevel = 0
        inputPeak = 0
        recordedDuration = duration
        return duration
    }

    nonisolated private static func makeLevelHandler(manager: AudioEngineManager) -> @Sendable (Float, TimeInterval) -> Void {
        { [weak manager] db, seconds in
            Task { @MainActor in manager?.updateMeter(db: db, seconds: seconds) }
        }
    }

    nonisolated private static func makePitchHandler(manager: AudioEngineManager) -> @Sendable ([PitchPoint]) -> Void {
        { [weak manager] points in
            Task { @MainActor in
                guard let manager, manager.isRecording else { return }
                manager.livePitch.append(contentsOf: points)
            }
        }
    }

    nonisolated private static func makeTap(
        sink: RecordingSink,
        onLevel: @escaping @Sendable (Float, TimeInterval) -> Void
    ) -> AVAudioNodeTapBlock {
        let write = makeWriter(sink: sink, onLevel: onLevel)
        return { buffer, _ in write(buffer) }
    }

    nonisolated private static func makeWriter(
        sink: RecordingSink,
        onLevel: @escaping @Sendable (Float, TimeInterval) -> Void
    ) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { buffer in
            let seconds = sink.write(buffer)
            onLevel(StudioAudioFormat.rmsDB(buffer), seconds)
        }
    }

    private func updateMeter(db: Float, seconds: TimeInterval) {
        guard isRecording else { return }
        let level = min(max((db + 60) / 60, 0), 1)
        // Fast attack, slow release.
        inputLevel = level > inputLevel ? level : inputLevel * 0.8 + level * 0.2
        inputPeak = max(level, inputPeak - 0.015)
        recordedDuration = seconds
        onInputLevel?(db, seconds)
    }

    #if os(iOS)
    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setPreferredSampleRate(48_000)
        try session.setActive(true)
    }
    #endif
}

/// Receives mic buffers on the audio tap thread, converts them to the
/// studio format and writes them to disk. All access is serialised by a lock.
final class RecordingSink: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private let converter: AVAudioConverter?
    private let outputFormat: AVAudioFormat
    private var framesWritten: AVAudioFramePosition = 0
    private let pitch: LivePitchTracker?

    init(file: AVAudioFile, inputFormat: AVAudioFormat, outputFormat: AVAudioFormat, pitch: LivePitchTracker? = nil) throws {
        self.file = file
        self.pitch = pitch
        self.outputFormat = outputFormat
        if inputFormat.sampleRate == outputFormat.sampleRate,
           inputFormat.channelCount == outputFormat.channelCount,
           inputFormat.commonFormat == outputFormat.commonFormat,
           !inputFormat.isInterleaved {
            converter = nil
        } else {
            guard let c = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                throw StudioAudioError.formatConversionFailed("\(inputFormat) → \(outputFormat)")
            }
            c.downmix = true
            converter = c
        }
    }

    /// Writes one buffer; returns total seconds written so far.
    func write(_ buffer: AVAudioPCMBuffer) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        guard let file else { return Double(framesWritten) / outputFormat.sampleRate }
        do {
            if let converter {
                let ratio = outputFormat.sampleRate / buffer.format.sampleRate
                let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
                if let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) {
                    let feeder = OneShotFeeder(buffer, endOfStream: false)
                    var error: NSError?
                    _ = converter.convert(to: out, error: &error) { _, status in feeder.next(status) }
                    if out.frameLength > 0 {
                        try file.write(from: out)
                        framesWritten += AVAudioFramePosition(out.frameLength)
                        feedPitch(out)
                    }
                }
            } else {
                try file.write(from: buffer)
                framesWritten += AVAudioFramePosition(buffer.frameLength)
                feedPitch(buffer)
            }
        } catch {
            // A failed write drops this buffer; recording continues.
        }
        return Double(framesWritten) / outputFormat.sampleRate
    }

    /// Seconds written so far.
    var seconds: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return Double(framesWritten) / outputFormat.sampleRate
    }

    private func feedPitch(_ buffer: AVAudioPCMBuffer) {
        guard let pitch, let ch = buffer.floatChannelData else { return }
        pitch.append(UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)))
    }

    /// Closes the file (finalising the WAV header); returns its duration.
    @discardableResult
    func close() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        file = nil
        return Double(framesWritten) / outputFormat.sampleRate
    }
}
