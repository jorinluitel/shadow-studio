import Accelerate
import AVFoundation
import Foundation

/// A take loaded for editing: plain Float samples per channel, so every edit
/// is a pure function from one version to the next (cheap undo: keep the
/// versions). Takes are seconds long, so this is a few MB at most.
public struct EditableAudio: Sendable, Equatable {
    public var channels: [[Float]]
    public var sampleRate: Double
    /// Where the first sample sits relative to the recording's first sample
    /// (seconds). Cutting from the front moves it later; song takes use it to
    /// stay in place on the song's timeline.
    public var timelineStart: TimeInterval = 0

    public init(channels: [[Float]], sampleRate: Double, timelineStart: TimeInterval = 0) {
        self.channels = channels
        self.sampleRate = sampleRate
        self.timelineStart = timelineStart
    }

    public var frameCount: Int { channels.first?.count ?? 0 }
    public var duration: TimeInterval { Double(frameCount) / sampleRate }

    public func frame(at time: TimeInterval) -> Int { min(frameCount, max(0, Int((time * sampleRate).rounded()))) }
    public func frames(_ range: ClosedRange<TimeInterval>) -> Range<Int> { frame(at: range.lowerBound) ..< frame(at: range.upperBound) }

    // MARK: File I/O

    public static func load(_ url: URL) throws -> EditableAudio {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw StudioAudioError.emptyAudio(url)
        }
        try file.read(into: buffer)
        return try EditableAudio(buffer: buffer)
    }

    init(buffer: AVAudioPCMBuffer) throws {
        guard let data = buffer.floatChannelData else { throw StudioAudioError.formatConversionFailed("take format") }
        let n = Int(buffer.frameLength)
        channels = (0 ..< Int(buffer.format.channelCount)).map { Array(UnsafeBufferPointer(start: data[$0], count: n)) }
        sampleRate = buffer.format.sampleRate
    }

    /// Writes a 24-bit WAV (atomically: a half-written take never replaces a good one).
    public func write(to url: URL, bitDepth: Int = 24) throws {
        let tmp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).editing.wav")
        do {
            let file = try StudioAudioFormat.createWAV(at: tmp, sampleRate: sampleRate, channels: AVAudioChannelCount(channels.count), bitDepth: bitDepth)
            if let b = buffer() { try file.write(from: b) }
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    public func buffer() -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: AVAudioChannelCount(max(1, channels.count)), interleaved: false),
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, frameCount))) else { return nil }
        b.frameLength = AVAudioFrameCount(frameCount)
        for (c, ch) in channels.enumerated() {
            ch.withUnsafeBufferPointer { b.floatChannelData![c].update(from: $0.baseAddress!, count: ch.count) }
        }
        return b
    }

    /// Peak per bucket across channels, for drawing.
    public func peaks(in range: Range<Int>? = nil, buckets: Int) -> [Float] {
        let r = (range ?? 0 ..< frameCount).clamped(to: 0 ..< frameCount)
        guard buckets > 0, !r.isEmpty else { return [] }
        let per = Double(r.count) / Double(buckets)
        return (0 ..< buckets).map { i in
            let lo = r.lowerBound + Int(Double(i) * per)
            let hi = min(r.upperBound, max(lo + 1, r.lowerBound + Int(Double(i + 1) * per)))
            var m: Float = 0
            for ch in channels {
                ch.withUnsafeBufferPointer { p in
                    var v: Float = 0
                    vDSP_maxmgv(p.baseAddress! + lo, 1, &v, vDSP_Length(hi - lo))
                    m = max(m, v)
                }
            }
            return m
        }
    }

    // MARK: Edits (each returns a new version)

    /// Joins are cross-faded over this long so cuts don't click.
    static let joinFade: TimeInterval = 0.005

    private func clamped(_ r: Range<Int>) -> Range<Int> { r.clamped(to: 0 ..< frameCount) }

    /// Removes `range`, cross-fading the join.
    public func deleting(_ range: Range<Int>) -> EditableAudio {
        let r = clamped(range)
        guard !r.isEmpty else { return self }
        if r.lowerBound == 0 { return trimmed(to: r.upperBound ..< frameCount) }
        if r.upperBound == frameCount { return trimmed(to: 0 ..< r.lowerBound) }
        return replacing(r, with: channels.map { _ in [] })
    }

    /// Keeps only `range`.
    public func trimmed(to range: Range<Int>) -> EditableAudio {
        let r = clamped(range)
        guard !r.isEmpty else { return self }
        var out = self
        out.channels = channels.map { Array($0[r]) }
        out.timelineStart += Double(r.lowerBound) / sampleRate
        return out
    }

    /// Sets `range` to silence, with short ramps either side so it doesn't click.
    public func silencing(_ range: Range<Int>) -> EditableAudio {
        let r = clamped(range)
        guard !r.isEmpty else { return self }
        let ramp = min(r.count / 2, Int(Self.joinFade * sampleRate))
        var out = self
        for c in out.channels.indices {
            for i in r {
                let k = i - r.lowerBound
                let tail = r.upperBound - 1 - i
                let g: Float = k < ramp ? Float(ramp - k) / Float(ramp) : tail < ramp ? Float(ramp - tail) / Float(ramp) : 0
                out.channels[c][i] *= g
            }
        }
        return out
    }

    /// Fades in (0 → 1) or out (1 → 0) across `range`, on an equal-power curve.
    public func fading(_ range: Range<Int>, in fadeIn: Bool) -> EditableAudio {
        let r = clamped(range)
        guard r.count > 1 else { return self }
        var out = self
        let n = Float(r.count - 1)
        for c in out.channels.indices {
            for i in r {
                let x = Float(i - r.lowerBound) / n
                let g = sinf((fadeIn ? x : 1 - x) * .pi / 2)
                out.channels[c][i] *= g
            }
        }
        return out
    }

    /// Changes the volume of `range` by `dB`, ramping in and out of it.
    public func changingVolume(_ range: Range<Int>, by dB: Double) -> EditableAudio {
        let r = clamped(range)
        guard !r.isEmpty, dB != 0 else { return self }
        let target = Float(pow(10, dB / 20))
        let ramp = (r.count == frameCount) ? 0 : min(r.count / 2, Int(Self.joinFade * sampleRate))
        var out = self
        for c in out.channels.indices {
            for i in r {
                let k = i - r.lowerBound, tail = r.upperBound - 1 - i
                let t: Float = ramp == 0 ? 1 : min(1, Float(min(k, tail)) / Float(ramp))
                out.channels[c][i] *= 1 + (target - 1) * t
            }
        }
        return out
    }

    /// The loudest sample, for warning before a raise clips.
    public func peak(in range: Range<Int>? = nil) -> Float {
        let r = clamped(range ?? 0 ..< frameCount)
        guard !r.isEmpty else { return 0 }
        return peaks(in: r, buckets: 1).first ?? 0
    }

    /// Stretches or squeezes `range` to `frames` long without changing its
    /// pitch (Apple's time-pitch unit, highest quality), cross-fading both joins.
    public func stretching(_ range: Range<Int>, toFrames target: Int) throws -> EditableAudio {
        let r = clamped(range)
        guard r.count > 1, target > 1, target != r.count else { return self }
        let piece = trimmed(to: r)
        // Each join's cross-fade overlaps `joinFade`; render that much extra so
        // the result is exactly `target` frames longer than what's around it.
        let fade = Int(Self.joinFade * sampleRate)
        let extra = min(fade, r.lowerBound) + min(fade, frameCount - r.upperBound)
        let stretched = try TimeStretcher.stretch(piece, toFrames: target + extra)
        return replacing(r, with: stretched.channels)
    }

    /// Replaces `range` with `insert`, cross-fading each join over `joinFade`.
    func replacing(_ range: Range<Int>, with insert: [[Float]]) -> EditableAudio {
        var out = self
        let fade = Int(Self.joinFade * sampleRate)
        for c in channels.indices {
            var before = Array(channels[c][..<range.lowerBound])
            var middle = insert[c]
            var after = Array(channels[c][range.upperBound...])
            // Join 1: the end of `before` into the start of `middle` (or `after`).
            func crossfade(_ a: inout [Float], _ b: inout [Float]) {
                let n = min(fade, a.count, b.count)
                guard n > 1 else { return }
                for k in 0 ..< n {
                    let x = Float(k + 1) / Float(n + 1)
                    let ai = a.count - n + k
                    a[ai] = a[ai] * cosf(x * .pi / 2) + b[k] * sinf(x * .pi / 2)
                }
                b.removeFirst(n)
            }
            if middle.isEmpty {
                crossfade(&before, &after)
            } else {
                crossfade(&before, &middle)
                crossfade(&middle, &after)
            }
            out.channels[c] = before + middle + after
        }
        return out
    }

    /// Stretches the voice (first sound to last) to `seconds`, pitch unchanged;
    /// the quiet before and after stays as it is. Nil if there's no voice.
    public func matchingVoiceLength(_ seconds: TimeInterval) throws -> EditableAudio? {
        guard let v = voicedRange() else { return nil }
        return try stretching(v, toFrames: max(2, Int((seconds * sampleRate).rounded())))
    }

    // MARK: Voice

    /// From the first sound to the last (40 dB below the loudest 10 ms), or nil if silent.
    public func voicedRange() -> Range<Int>? {
        let w = max(1, Int(sampleRate * 0.01))
        guard frameCount >= w else { return nil }
        var levels = [Float](repeating: 0, count: frameCount / w)
        for ch in channels {
            ch.withUnsafeBufferPointer { p in
                for j in levels.indices {
                    var ms: Float = 0
                    vDSP_measqv(p.baseAddress! + j * w, 1, &ms, vDSP_Length(w))
                    levels[j] = max(levels[j], ms)
                }
            }
        }
        let peakDB = 10 * log10(max(levels.max() ?? 0, 1e-12))
        guard peakDB > -60 else { return nil }
        let gate = powf(10, max(-65, peakDB - 40) / 10)
        guard let first = levels.firstIndex(where: { $0 > gate }), let last = levels.lastIndex(where: { $0 > gate }) else { return nil }
        return first * w ..< min(frameCount, (last + 1) * w)
    }
}

/// Changes length without changing pitch: AVAudioUnitTimePitch rendered offline.
enum TimeStretcher {
    static func stretch(_ audio: EditableAudio, toFrames target: Int) throws -> EditableAudio {
        guard let input = audio.buffer() else { throw StudioAudioError.formatConversionFailed("stretch input") }
        let format = input.format
        let rate = Float(audio.frameCount) / Float(target)  // > 1 shortens
        guard rate >= 1.0 / 32, rate <= 32 else { throw StudioAudioError.formatConversionFailed("stretch beyond 32×") }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let unit = AVAudioUnitTimePitch()
        unit.rate = rate
        unit.overlap = 32  // highest quality
        engine.attach(player)
        engine.attach(unit)
        engine.connect(player, to: unit, format: format)
        engine.connect(unit, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer { engine.stop() }

        // The unit lags its input; pad the end with silence and drop the lag from the front.
        let latency = Int((unit.auAudioUnit.latency * format.sampleRate).rounded())
        let padFrames = AVAudioFrameCount(8192 + Int(Float(latency) * rate))
        player.scheduleBuffer(input, completionHandler: nil)
        if let pad = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: padFrames) {
            pad.frameLength = padFrames
            player.scheduleBuffer(pad, completionHandler: nil)
        }
        player.play()

        let want = latency + target
        var out = audio.channels.map { _ in [Float]() }
        guard let chunk = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else {
            throw StudioAudioError.formatConversionFailed("stretch output")
        }
        while out[0].count < want {
            let n = AVAudioFrameCount(min(4096, want - out[0].count))
            let status = try engine.renderOffline(n, to: chunk)
            guard status == .success else { break }
            for c in out.indices {
                out[c].append(contentsOf: UnsafeBufferPointer(start: chunk.floatChannelData![c], count: Int(chunk.frameLength)))
            }
        }
        player.stop()
        let channels = out.map { ch -> [Float] in
            var x = Array(ch.dropFirst(latency).prefix(target))
            if x.count < target { x += [Float](repeating: 0, count: target - x.count) }
            return x
        }
        return EditableAudio(channels: channels, sampleRate: audio.sampleRate, timelineStart: audio.timelineStart)
    }
}

/// Undo/redo over whole versions of a take. The first version is what was
/// opened; `original` (the take as recorded) is kept on disk separately.
public struct EditHistory: Sendable {
    public private(set) var versions: [EditableAudio]
    public private(set) var names: [String]
    public private(set) var position: Int

    public init(_ start: EditableAudio) {
        versions = [start]
        names = [""]
        position = 0
    }

    public var current: EditableAudio { versions[position] }
    public var canUndo: Bool { position > 0 }
    public var canRedo: Bool { position < versions.count - 1 }
    public var undoName: String? { canUndo ? names[position] : nil }
    public var redoName: String? { canRedo ? names[position + 1] : nil }
    public var isEdited: Bool { position > 0 }

    public mutating func apply(_ name: String, _ next: EditableAudio) {
        guard next != current else { return }
        versions.removeSubrange((position + 1)...)
        names.removeSubrange((position + 1)...)
        versions.append(next)
        names.append(name)
        position += 1
    }

    public mutating func undo() { if canUndo { position -= 1 } }
    public mutating func redo() { if canRedo { position += 1 } }
}

/// Where a take's untouched recording is kept once it has been edited:
/// `<project>/takes/originals/<take name>`, plus a small JSON note of where
/// a song take sat on the song's timeline.
public enum TakeOriginals {
    public static func url(for take: URL) -> URL {
        take.deletingLastPathComponent().appending(path: "originals", directoryHint: .isDirectory).appending(path: take.lastPathComponent)
    }

    static func noteURL(for take: URL) -> URL { url(for: take).appendingPathExtension("json") }

    private struct Note: Codable { var songStart: TimeInterval? }

    public static func hasOriginal(_ take: URL) -> Bool { FileManager.default.fileExists(atPath: url(for: take).path) }

    /// The kept recording and its note, where they exist (so they can go to
    /// the Trash with the take).
    public static func keptFiles(for take: URL) -> [URL] {
        [url(for: take), noteURL(for: take)].filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Copies the take aside the first time it is edited (later saves keep the first copy).
    public static func keepOriginal(of take: URL, songStart: TimeInterval? = nil) throws {
        let dest = url(for: take)
        guard !FileManager.default.fileExists(atPath: dest.path) else { return }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: take, to: dest)
        try JSONEncoder().encode(Note(songStart: songStart)).write(to: noteURL(for: take), options: .atomic)
    }

    /// The recording's song start, if it was a song take.
    public static func originalSongStart(of take: URL) -> TimeInterval? {
        guard let data = try? Data(contentsOf: noteURL(for: take)) else { return nil }
        return (try? JSONDecoder().decode(Note.self, from: data))?.songStart
    }

    /// Puts the recording back and forgets the edits.
    public static func restore(_ take: URL) throws {
        let src = url(for: take)
        guard FileManager.default.fileExists(atPath: src.path) else { return }
        _ = try FileManager.default.replaceItemAt(take, withItemAt: src)
        try? FileManager.default.removeItem(at: noteURL(for: take))
    }

    /// Deletes the kept recording (when the take itself is deleted).
    public static func remove(_ take: URL) {
        try? FileManager.default.removeItem(at: url(for: take))
        try? FileManager.default.removeItem(at: noteURL(for: take))
    }
}
