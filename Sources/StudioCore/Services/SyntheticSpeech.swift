import AVFoundation
import Foundation

/// Generates speech-like test audio (voiced harmonic bursts with syllable
/// envelopes, separated by silences over a low noise floor). Used by the
/// slicer tests and `SlicerCheck`.
public enum SyntheticSpeech {
    public enum Event: Sendable {
        /// A run of syllables lasting `duration` seconds. Short internal
        /// breaths of `breath` seconds are inserted every ~0.6 s.
        case speech(TimeInterval, breath: TimeInterval = 0.12)
        case silence(TimeInterval)
    }

    /// A script that exercises every slicer rule:
    /// - A: a normal 3 s phrase with short in-phrase breaths (must stay whole)
    /// - B + C: a 1 s fragment then a 2.5 s phrase after a 0.6 s pause (must merge)
    /// - D: 14 s with no real pause (must split into two pieces ≤ 10 s)
    /// - E + F: separated by a 0.3 s gap, below the 0.45 s pause (must stay one phrase)
    public static let standardScenario: [Event] = [
        .silence(0.5),
        .speech(3.0),             // A   0.5 – 3.5
        .silence(0.8),
        .speech(1.0),             // B   4.3 – 5.3
        .silence(0.6),
        .speech(2.5),             // C   5.9 – 8.4
        .silence(1.0),
        .speech(14.0, breath: 0.25),  // D   9.4 – 23.4
        .silence(0.7),
        .speech(4.0),             // E  24.1 – 28.1
        .silence(0.3),
        .speech(3.0),             // F  28.4 – 31.4
        .silence(1.0),
    ]

    /// Phrases the slicer should find in `standardScenario` (before padding).
    /// D's split point is not fixed, so it is given as one range.
    public static let standardExpected: [PhraseRange] = [
        PhraseRange(start: 0.5, end: 3.5),
        PhraseRange(start: 4.3, end: 8.4),
        PhraseRange(start: 9.4, end: 23.4),  // → 2 clips
        PhraseRange(start: 24.1, end: 31.4),
    ]

    /// Writes the script to `url`; returns the true speech ranges.
    @discardableResult
    public static func write(
        _ events: [Event],
        to url: URL,
        sampleRate: Double = 44_100,
        channels: AVAudioChannelCount = 1,
        noiseFloorDB: Float = -62,
        seed: UInt64 = 42
    ) throws -> [PhraseRange] {
        let file = try StudioAudioFormat.createWAV(at: url, sampleRate: sampleRate, channels: channels, bitDepth: 16)
        let format = file.processingFormat
        var rng = SplitMix(seed: seed)
        let noiseAmp = pow(10, noiseFloorDB / 20) * 1.7  // uniform noise → RMS ≈ floor
        var t: TimeInterval = 0
        var truth: [PhraseRange] = []
        var phase: Double = 0

        for event in events {
            let duration: TimeInterval
            switch event {
            case .speech(let d, _): duration = d
            case .silence(let d): duration = d
            }
            let frames = AVAudioFrameCount((duration * sampleRate).rounded())
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { continue }
            buffer.frameLength = frames
            let data = buffer.floatChannelData!
            for n in 0..<Int(frames) {
                var s = Float(rng.nextUnit() * 2 - 1) * noiseAmp
                if case .speech(_, let breath) = event {
                    let local = Double(n) / sampleRate
                    // Syllables: 0.6 s cycles, the last `breath` seconds quiet.
                    let cycle = 0.6
                    let inCycle = local.truncatingRemainder(dividingBy: cycle)
                    let voicedLength = cycle - breath
                    if inCycle < voicedLength && local < duration - 0.02 {
                        let env = sin(Double.pi * inCycle / voicedLength)  // syllable swell
                        let f0 = 140 + 25 * sin(2 * Double.pi * 0.7 * (t + local))  // intonation
                        phase += 2 * Double.pi * f0 / sampleRate
                        let voice = 0.5 * sin(phase) + 0.25 * sin(2 * phase) + 0.12 * sin(3 * phase) + 0.06 * sin(5 * phase)
                        s += Float(0.45 * env * voice)
                    }
                }
                for c in 0..<Int(channels) { data[c][n] = s }
            }
            try file.write(from: buffer)
            if case .speech = event { truth.append(PhraseRange(start: t, end: t + duration)) }
            t += duration
        }
        return truth
    }

    private struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    }
}
