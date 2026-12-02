import AVFoundation
import Foundation
import Testing
@testable import StudioCore

/// A voiced-speech-like tone: fundamental plus decaying harmonics.
private func tone(_ hz: (Double) -> Double, seconds: Double, sampleRate: Double = 16_000, harmonics: Int = 6, amp: Float = 0.3) -> [Float] {
    let n = Int(seconds * sampleRate)
    var phase = 0.0
    var out = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / sampleRate
        phase += 2 * .pi * hz(t) / sampleRate
        var v = 0.0
        for h in 1...harmonics { v += sin(Double(h) * phase) / Double(h) }
        out[i] = amp * Float(v) / 1.5
    }
    return out
}

@Suite("PitchTracker")
struct PitchTests {
    @Test("Steady tones are tracked within 1%", arguments: [80.0, 120.0, 220.0, 440.0])
    func steady(hz: Double) {
        let pts = PitchTrackerService.contour(samples: tone({ _ in hz }, seconds: 1))
        let voiced = pts.filter(\.isVoiced)
        #expect(Double(voiced.count) > Double(pts.count) * 0.9)
        let med = Double(PitchTrackerService.medianHz(pts) ?? 0)
        #expect(abs(med - hz) / hz < 0.01, "got \(med) Hz for \(hz) Hz")
        // No octave errors anywhere.
        #expect(voiced.allSatisfy { abs(Double($0.frequencyHz) - hz) / hz < 0.03 })
    }

    @Test("Frames are 10 ms apart")
    func hop() {
        let pts = PitchTrackerService.contour(samples: tone({ _ in 150 }, seconds: 0.5))
        #expect(pts.count > 10)
        for (a, b) in zip(pts, pts.dropFirst()) { #expect(abs((b.time - a.time) - 0.01) < 1e-9) }
    }

    @Test("Silence and noise are unvoiced")
    func unvoiced() {
        let silent = [Float](repeating: 0, count: 16_000)
        #expect(PitchTrackerService.contour(samples: silent).allSatisfy { !$0.isVoiced })
        var rng = SystemRandomNumberGenerator()
        let noise = (0..<16_000).map { _ in Float.random(in: -0.3...0.3, using: &rng) }
        let pts = PitchTrackerService.contour(samples: noise)
        #expect(Double(pts.filter(\.isVoiced).count) < Double(pts.count) * 0.05)
    }

    @Test("A rising glide is followed")
    func glide() {
        // 100 Hz → 200 Hz over 1 s.
        let pts = PitchTrackerService.contour(samples: tone({ 100 + 100 * $0 }, seconds: 1))
        let voiced = pts.filter(\.isVoiced)
        #expect(voiced.count > 80)
        for p in voiced {
            let expected = 100 + 100 * p.time
            #expect(abs(Double(p.frequencyHz) - expected) / expected < 0.03, "t=\(p.time) got \(p.frequencyHz)")
        }
    }

    @Test("Pauses between syllables come out unvoiced")
    func gaps() {
        var s = tone({ _ in 180 }, seconds: 0.4)
        s += [Float](repeating: 0, count: 3_200)  // 0.2 s pause
        s += tone({ _ in 180 }, seconds: 0.4)
        let pts = PitchTrackerService.contour(samples: s)
        let mid = pts.filter { $0.time > 0.45 && $0.time < 0.55 }
        #expect(!mid.isEmpty && mid.allSatisfy { !$0.isVoiced })
    }

    @Test("Live tracker at 48 kHz, fed in small chunks, matches the tone")
    func live() {
        let samples = tone({ _ in 200 }, seconds: 1, sampleRate: 48_000)
        let box = PointBox()
        let live = LivePitchTracker(sampleRate: 48_000) { box.add($0) }
        samples.withUnsafeBufferPointer { buf in
            var i = 0
            while i < buf.count {
                let n = min(1024, buf.count - i)
                live.append(UnsafeBufferPointer(rebasing: buf[i..<(i + n)]))
                i += n
            }
        }
        let pts = box.points
        #expect(pts.count > 90)
        for (a, b) in zip(pts, pts.dropFirst()) { #expect(abs((b.time - a.time) - 0.01) < 1e-6) }
        let voiced = pts.filter(\.isVoiced)
        #expect(voiced.count > 90)
        #expect(voiced.allSatisfy { abs($0.frequencyHz - 200) < 3 })
    }

    @Test("Semitone conversion")
    func semitones() {
        #expect(PitchTrackerService.semitones(440, relativeTo: 220) == 12)
        #expect(PitchTrackerService.semitones(0, relativeTo: 220) == nil)
    }

    @Test("Reads a WAV file at any rate into the same contour")
    func file() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pitch-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "t.wav")
        let s = tone({ _ in 140 }, seconds: 1, sampleRate: 44_100)
        do {
            let f = try StudioAudioFormat.createWAV(at: url, sampleRate: 44_100, channels: 1, bitDepth: 24)
            let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(s.count))!
            buf.frameLength = AVAudioFrameCount(s.count)
            for i in 0..<s.count { buf.floatChannelData![0][i] = s[i] }
            try f.write(from: buf)
        }  // file closed here
        let loaded = try AudioSampleLoader.mono16k(url)
        #expect(abs(loaded.count - 16_000) < 200, "loaded \(loaded.count) samples")
        let pts = try await PitchTrackerService.contour(of: url)
        let med = PitchTrackerService.medianHz(pts) ?? 0
        #expect(abs(med - 140) < 1.5)
    }
}

private final class PointBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _points: [PitchPoint] = []
    func add(_ p: [PitchPoint]) { lock.lock(); _points += p; lock.unlock() }
    var points: [PitchPoint] { lock.lock(); defer { lock.unlock() }; return _points }
}
