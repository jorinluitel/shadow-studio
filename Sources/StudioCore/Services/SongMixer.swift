import AVFoundation
import Accelerate
import Foundation

/// Puts your sung phrases back on the song's timeline: your vocal alone, and
/// your vocal over the backing (transposed when you changed the key).
public enum SongMixer {
    public static let sampleRate: Double = 48_000

    /// One take placed in the song.
    public struct Placement: Sendable {
        public var url: URL
        /// Song time of the take's first sample.
        public var songStart: TimeInterval
        /// The part of the song to take from it (the phrase, with a little air).
        public var keep: ClosedRange<TimeInterval>
        public init(url: URL, songStart: TimeInterval, keep: ClosedRange<TimeInterval>) {
            self.url = url
            self.songStart = songStart
            self.keep = keep
        }
    }

    public struct Result: Sendable {
        public var vocalURL: URL
        public var mixURL: URL?
        public var duration: TimeInterval
        public var phraseCount: Int
    }

    /// Writes `vocalOut` (mono) and, with a backing, `mixOut` (stereo), 48 kHz 24-bit.
    public static func render(
        placements: [Placement], songDuration: TimeInterval,
        backing: URL?, backingLevel: Float, keyShift: Int,
        vocalOut: URL, mixOut: URL?
    ) throws -> Result {
        guard !placements.isEmpty else { throw StudioAudioError.nothingToExport }
        let vocal = try vocalTrack(placements, songDuration: songDuration)
        try write(channels: [vocal], to: vocalOut)
        var mixURL: URL?
        if let backing, let mixOut {
            var (l, r) = try loadStereo(backing, semitones: keyShift)
            let n = max(vocal.count, l.count)
            l += [Float](repeating: 0, count: n - l.count)
            r += [Float](repeating: 0, count: n - r.count)
            var v = vocal + [Float](repeating: 0, count: n - vocal.count)
            var g = backingLevel
            vDSP_vsmul(l, 1, &g, &l, 1, vDSP_Length(n))
            vDSP_vsmul(r, 1, &g, &r, 1, vDSP_Length(n))
            vDSP_vadd(l, 1, v, 1, &l, 1, vDSP_Length(n))
            vDSP_vadd(r, 1, v, 1, &r, 1, vDSP_Length(n))
            v = []
            // Keep it from clipping.
            var peak: Float = 0
            var pl: Float = 0, pr: Float = 0
            vDSP_maxmgv(l, 1, &pl, vDSP_Length(n))
            vDSP_maxmgv(r, 1, &pr, vDSP_Length(n))
            peak = max(pl, pr)
            if peak > 0.97 {
                var s = 0.97 / peak
                vDSP_vsmul(l, 1, &s, &l, 1, vDSP_Length(n))
                vDSP_vsmul(r, 1, &s, &r, 1, vDSP_Length(n))
            }
            try write(channels: [l, r], to: mixOut)
            mixURL = mixOut
        }
        return Result(vocalURL: vocalOut, mixURL: mixURL, duration: Double(vocal.count) / sampleRate, phraseCount: placements.count)
    }

    /// Your phrases on a silent track as long as the song.
    static func vocalTrack(_ placements: [Placement], songDuration: TimeInterval, fade: TimeInterval = 0.02) throws -> [Float] {
        let rate = sampleRate
        let end = max(songDuration, placements.map(\.keep.upperBound).max() ?? 0)
        var out = [Float](repeating: 0, count: Int(end * rate) + 1)
        for p in placements {
            let (take, _) = try TakePatcher.loadMono(p.url, sampleRate: rate)
            let songFrom = max(p.keep.lowerBound, p.songStart, 0)
            let songTo = min(p.keep.upperBound, p.songStart + Double(take.count) / rate, end)
            guard songTo > songFrom else { continue }
            let src0 = Int(((songFrom - p.songStart) * rate).rounded())
            let dst0 = Int((songFrom * rate).rounded())
            let n = min(Int(((songTo - songFrom) * rate).rounded()), take.count - src0, out.count - dst0)
            guard n > 0, src0 >= 0 else { continue }
            let f = min(Int(fade * rate), n / 2)
            for k in 0 ..< n {
                var g: Float = 1
                if k < f { g = Float(k) / Float(f) } else if k >= n - f { g = Float(n - 1 - k) / Float(f) }
                out[dst0 + k] += take[src0 + k] * g
            }
        }
        return out
    }

    /// A file as 48 kHz stereo, transposed by `semitones` (tempo kept).
    static func loadStereo(_ url: URL, semitones: Int) throws -> ([Float], [Float]) {
        let file = try AVAudioFile(forReading: url)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let expected = Int(Double(file.length) * sampleRate / file.processingFormat.sampleRate)
        guard expected > 0 else { throw StudioAudioError.emptyAudio(url) }

        // Render through the engine offline: player → transposer → mixer.
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        pitch.pitch = Float(semitones * 100)
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
        if semitones != 0 {
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: pitch, format: file.processingFormat)
            engine.connect(pitch, to: engine.mainMixerNode, format: file.processingFormat)
        }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer { engine.stop() }
        player.scheduleFile(file, at: nil)
        player.play()
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else {
            throw StudioAudioError.formatConversionFailed("render buffer")
        }
        var l: [Float] = [], r: [Float] = []
        l.reserveCapacity(expected)
        r.reserveCapacity(expected)
        while l.count < expected {
            let frames = AVAudioFrameCount(min(4096, expected - l.count))
            let status = try engine.renderOffline(frames, to: buffer)
            guard status == .success, let ch = buffer.floatChannelData else { break }
            let n = Int(buffer.frameLength)
            l.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: n))
            r.append(contentsOf: UnsafeBufferPointer(start: ch[buffer.format.channelCount > 1 ? 1 : 0], count: n))
        }
        return (l, r)
    }

    static func write(channels: [[Float]], to url: URL) throws {
        let n = channels.map(\.count).min() ?? 0
        let file = try StudioAudioFormat.createWAV(at: url, sampleRate: sampleRate, channels: AVAudioChannelCount(channels.count), bitDepth: 24)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(channels.count), interleaved: false) else {
            throw StudioAudioError.formatConversionFailed("output format")
        }
        let chunk = 65_536
        var i = 0
        while i < n {
            let m = min(chunk, n - i)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(m)) else {
                throw StudioAudioError.formatConversionFailed("buffer allocation")
            }
            buffer.frameLength = AVAudioFrameCount(m)
            for (c, samples) in channels.enumerated() {
                samples.withUnsafeBufferPointer { buffer.floatChannelData![c].update(from: $0.baseAddress! + i, count: m) }
            }
            try file.write(from: buffer)
            i += m
        }
    }
}
