import Accelerate
import Foundation

/// Programme loudness (ITU-R BS.1770 / EBU R128) for mono 48 kHz audio:
/// K-weighting, 400 ms blocks every 100 ms, absolute gate at −70 LUFS and a
/// relative gate 10 LU below.
public enum LoudnessMeter {
    /// Mean-square energy of each K-weighted 400 ms block (100 ms apart).
    public static func blockEnergies(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double = 48_000) -> [Double] {
        let n = samples.count
        guard n > 0 else { return [] }
        let weighted = kWeighted(samples, sampleRate: sampleRate)
        let block = Int(sampleRate * 0.4), hop = Int(sampleRate * 0.1)
        // Short clips: one block over everything.
        guard n >= block else {
            var ms: Float = 0
            vDSP_measqv(weighted, 1, &ms, vDSP_Length(n))
            return [Double(ms)]
        }
        var out: [Double] = []
        out.reserveCapacity((n - block) / hop + 1)
        weighted.withUnsafeBufferPointer { w in
            var start = 0
            while start + block <= n {
                var ms: Float = 0
                vDSP_measqv(w.baseAddress! + start, 1, &ms, vDSP_Length(block))
                out.append(Double(ms))
                start += hop
            }
        }
        return out
    }

    /// Gated integrated loudness of the blocks, in LUFS (nil when all silent).
    public static func integratedLoudness(_ energies: [Double]) -> Double? {
        func lufs(_ e: Double) -> Double { -0.691 + 10 * log10(max(e, 1e-20)) }
        let absolute = energies.filter { lufs($0) > -70 }
        guard !absolute.isEmpty else { return nil }
        let relativeGate = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { lufs($0) > relativeGate }
        guard !gated.isEmpty else { return nil }
        return lufs(gated.reduce(0, +) / Double(gated.count))
    }

    /// Loudness of a whole buffer of samples.
    public static func loudness(of samples: [Float], sampleRate: Double = 48_000) -> Double? {
        samples.withUnsafeBufferPointer { integratedLoudness(blockEnergies($0, sampleRate: sampleRate)) }
    }

    /// The two K-weighting filters (high shelf, then high-pass), for any rate.
    static func kWeighted(_ x: UnsafeBufferPointer<Float>, sampleRate fs: Double) -> [Float] {
        // Coefficients derived as in libebur128 so any sample rate works.
        var f0 = 1681.974450955533, g = 3.999843853973347, q = 0.7071752369554196
        var k = tan(.pi * f0 / fs)
        let vh = pow(10, g / 20), vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let shelf = (
            b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
            a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0
        )
        f0 = 38.13547087602444; q = 0.5003270373238773
        k = tan(.pi * f0 / fs)
        a0 = 1 + k / q + k * k
        let highPass = (b0: 1.0, b1: -2.0, b2: 1.0, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        var out = Array(x)
        for stage in [shelf, highPass] {
            var z1 = 0.0, z2 = 0.0
            for i in out.indices {
                let input = Double(out[i])
                let y = stage.b0 * input + z1
                z1 = stage.b1 * input - stage.a1 * y + z2
                z2 = stage.b2 * input - stage.a2 * y
                out[i] = Float(y)
            }
        }
        return out
    }
}

/// Keeps every sample under a ceiling: instant attack, smooth release.
struct PeakLimiter {
    let ceiling: Float
    private let release: Float
    private var envelope: Float = 0

    init(ceilingDB: Double, sampleRate: Double, releaseSeconds: Double = 0.08) {
        ceiling = Float(pow(10, ceilingDB / 20))
        release = Float(exp(-1 / (releaseSeconds * sampleRate)))
    }

    mutating func process(_ p: UnsafeMutablePointer<Float>, count: Int, gain: Float) {
        for i in 0..<count {
            let x = p[i] * gain
            envelope = max(abs(x), envelope * release)
            p[i] = envelope > ceiling ? x * ceiling / envelope : x
        }
    }
}
