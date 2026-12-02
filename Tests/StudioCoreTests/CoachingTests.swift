import Foundation
import Testing
@testable import StudioCore

@Suite("Delivery coaching")
struct CoachingTests {
    /// Silence, then a tone of `seconds` at `amplitude`, then silence (16 kHz).
    func take(lead: Double = 0.5, seconds: Double, tail: Double = 0.7, amplitude: Float) -> [Float] {
        let sr = 16_000.0
        var s = [Float](repeating: 0, count: Int(lead * sr))
        s += (0..<Int(seconds * sr)).map { amplitude * sinf(2 * .pi * 180 * Float($0) / Float(sr)) }
        s += [Float](repeating: 0, count: Int(tail * sr))
        return s
    }

    @Test("WPM ignores silence at both ends; loud and quiet takes differ in dB")
    func measure() throws {
        let loud = try #require(DeliveryCoach.measure(samples: take(seconds: 4, amplitude: 0.3), wordCount: 10))
        #expect(abs(loud.speechDuration - 4) < 0.05)
        #expect(abs(loud.wordsPerMinute - 150) < 3)
        let quiet = try #require(DeliveryCoach.measure(samples: take(seconds: 4, amplitude: 0.03), wordCount: 10))
        #expect(abs((loud.loudnessDB - quiet.loudnessDB) - 20) < 0.5)
        #expect(DeliveryCoach.measure(samples: [Float](repeating: 0, count: 32_000), wordCount: 10) == nil)
    }

    func clip(_ i: Int, style: DeliveryStyle, wpm: Double, db: Double, accuracy: Double = 95) -> PhraseClip {
        var e = TakeEvaluation(scores: [], heardText: "", accuracy: accuracy, scriptText: "")
        e.wordsPerMinute = wpm
        e.loudnessDB = db
        e.style = style
        return PhraseClip(index: i, startTime: 0, endTime: 1, takeEvaluations: ["take_\(i).wav": e], deliveryStyle: style)
    }

    @Test("Baseline removes style multipliers, skips poor takes and the take being judged")
    func baseline() {
        let clips = [
            clip(0, style: .normal, wpm: 150, db: -20),
            clip(1, style: .fast, wpm: 187.5, db: -18),  // 150 at normal pace
            clip(2, style: .slow, wpm: 120, db: -22),    // 150
            clip(3, style: .normal, wpm: 300, db: -10, accuracy: 30),  // mostly wrong: ignored
            clip(4, style: .whisper, wpm: 127.5, db: -40),  // pace counts, loudness doesn't
        ]
        let b = DeliveryCoach.baseline(from: clips, excludingTake: "take_4.wav")
        #expect(b.takeCount == 3)
        #expect(abs((b.paceWPM ?? 0) - 150) < 0.01)
        #expect(b.loudnessDB == -20)
        #expect(b.isReady)
    }

    @Test("Notes: learning, too fast for [slow], too loud for [whisper], on target")
    func notes() {
        let ready = DeliveryCoach.Baseline(paceWPM: 150, loudnessDB: -20, takeCount: 5)
        let learning = DeliveryCoach.Baseline(paceWPM: 150, loudnessDB: -20, takeCount: 1)
        #expect(DeliveryCoach.note(wordsPerMinute: 150, loudnessDB: -20, style: .slow, baseline: learning)?.kind == .info)
        #expect(DeliveryCoach.note(wordsPerMinute: nil, loudnessDB: nil, style: .slow, baseline: ready) == nil)

        let slowTooFast = DeliveryCoach.note(wordsPerMinute: 150, loudnessDB: -20, style: .slow, baseline: ready)
        #expect(slowTooFast?.kind == .adjust)
        #expect(slowTooFast?.text.contains("Too fast for [slow]") == true)

        let loudWhisper = DeliveryCoach.note(wordsPerMinute: 125, loudnessDB: -19, style: .whisper, baseline: ready)
        #expect(loudWhisper?.kind == .adjust)
        #expect(loudWhisper?.text.contains("too loud for [whisper]") == true || loudWhisper?.text.contains("Too loud for [whisper]") == true)

        #expect(DeliveryCoach.note(wordsPerMinute: 125, loudnessDB: -30, style: .whisper, baseline: ready)?.kind == .onTarget)
        #expect(DeliveryCoach.note(wordsPerMinute: 120, loudnessDB: -20, style: .slow, baseline: ready)?.kind == .onTarget)
        #expect(DeliveryCoach.note(wordsPerMinute: 150, loudnessDB: -20, style: .fast, baseline: ready)?.kind == .adjust)
        #expect(DeliveryCoach.note(wordsPerMinute: 160, loudnessDB: -20, style: .normal, baseline: ready)?.kind == .onTarget)
    }

    @Test("Older evaluations without pace still decode")
    func oldEvaluationDecodes() throws {
        let json = #"{"scores":[],"heardText":"hi","accuracy":90,"scriptText":"hi"}"#
        let e = try JSONDecoder().decode(TakeEvaluation.self, from: Data(json.utf8))
        #expect(e.wordsPerMinute == nil && e.style == nil)
    }
}
