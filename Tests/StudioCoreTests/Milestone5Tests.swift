import AVFoundation
import Foundation
import Testing
@testable import StudioCore

/// A contour sampled every 10 ms; `hz(t)` returns 0 for silence.
private func contour(_ seconds: Double, start: Double = 0, _ hz: (Double) -> Double) -> [PitchPoint] {
    stride(from: start, to: start + seconds, by: 0.01).map { t in
        let f = hz(t - start)
        return PitchPoint(time: t, frequencyHz: Float(f), confidence: f > 0 ? 0.9 : 0)
    }
}

/// `hz` moved by `semitones`.
private func transpose(_ points: [PitchPoint], _ semitones: Float) -> [PitchPoint] {
    points.map { PitchPoint(time: $0.time, frequencyHz: $0.frequencyHz * powf(2, semitones / 12), confidence: $0.confidence) }
}

private func words(_ text: String, spacing: Double = 0.4) -> [TimedWord] {
    text.split(separator: " ").enumerated().map { i, w in
        TimedWord(word: String(w), startTime: Double(i) * spacing, endTime: Double(i) * spacing + spacing * 0.8, confidence: 1)
    }
}

@Suite("Milestone 5: pitch views")
struct PitchViewTests {
    @Test func notesSplitAtGapsAndJumps() {
        // 150 Hz for 0.3 s, silence, then 200 Hz for 0.3 s.
        let points = contour(0.9) { t in t < 0.3 ? 150 : t < 0.5 ? 0 : t < 0.8 ? 200 : 0 }
        let notes = PitchAnalysis.notes(points, median: 150)
        #expect(notes.count == 2)
        #expect(abs(notes[0].semitones) < 0.1)
        #expect(abs(notes[1].semitones - 12 * log2(200 / 150)) < 0.1)
    }

    @Test func longGlidesBecomeSeveralBars() {
        let points = contour(1.2) { t in 120 * pow(2, t / 1.2) }
        #expect(PitchAnalysis.notes(points).count >= 3)
    }

    @Test func wordDirections() {
        let rising = contour(0.3) { t in 120 * pow(2, t / 0.3 * 4 / 12) }   // +4 st
        let falling = contour(0.3) { t in 180 * pow(2, -t / 0.3 * 4 / 12) }  // −4 st
        let flat = contour(0.3) { _ in 150 }
        func dir(_ p: [PitchPoint]) -> PitchAnalysis.Direction? {
            PitchAnalysis.direction(PitchAnalysis.semitoneSeries(p), in: 0 ... 0.3)
        }
        #expect(dir(rising) == .rising)
        #expect(dir(falling) == .falling)
        #expect(dir(flat) == .flat)
        #expect(PitchAnalysis.direction([], in: 0 ... 1) == nil)
        #expect(PitchAnalysis.Direction.rising.arrow == "↗")
    }

    @Test func timeMapLinesUpVoicedSpans() {
        let ref = contour(1.0, start: 0.2) { _ in 150 }
        // The user starts 0.5 s later and takes 1.5× as long.
        let user = contour(1.5, start: 0.7) { _ in 110 }
        let map = PitchAnalysis.timeMap(reference: ref, user: user)
        #expect(abs(map.user(0.2) - 0.7) < 0.02)
        #expect(abs(map.user(ref.last!.time) - user.last!.time) < 0.02)
        #expect(abs(map.reference(map.user(0.6)) - 0.6) < 1e-9)
        let live = PitchAnalysis.liveTimeMap(reference: ref, user: user)
        #expect(abs(live.user(0.7) - 1.2) < 0.02)  // same speed, starts lined up
    }

    @Test func wordTimeMapFollowsEachWord() {
        let ref = words("one two three", spacing: 0.5)  // starts 0, 0.5, 1.0; last ends 1.4
        // The user dawdles on "one", then hurries.
        let timings: [WordTiming?] = [.init(start: 0.2, end: 1.0), .init(start: 1.1, end: 1.3), .init(start: 1.4, end: 1.6)]
        let m = PitchAnalysis.wordTimeMap(referenceWords: ref, userTimings: timings)!
        #expect(abs(m.user(0) - 0.2) < 1e-9 && abs(m.user(0.5) - 1.1) < 1e-9 && abs(m.user(1.0) - 1.4) < 1e-9)
        #expect(abs(m.user(0.25) - 0.65) < 1e-9)
        #expect(abs(m.reference(m.user(0.8)) - 0.8) < 1e-9)
        // Only one word heard: not enough to line up.
        #expect(PitchAnalysis.wordTimeMap(referenceWords: ref, userTimings: [nil, .init(start: 1, end: 1.1), nil]) == nil)
    }

    @Test func octaveSlipsAreFolded() {
        #expect(PitchAnalysis.foldOctave(11.5) == -0.5)
        #expect(PitchAnalysis.foldOctave(-12) == 0)
        #expect(PitchAnalysis.foldOctave(3) == 3)
        // The tracker jumps an octave on part of the take: still a match.
        let ref = contour(1.0) { _ in 150 }
        var user = contour(1.0) { _ in 110 }
        for i in 40 ..< 50 { user[i].frequencyHz *= 2 }
        let diff = PitchAnalysis.difference(reference: ref, user: user, map: .identity)
        #expect(diff.allSatisfy { abs($0.value) < 0.5 })
        // And the contour itself is mended.
        #expect(PitchAnalysis.semitoneSeries(user).allSatisfy { abs($0.value) < 0.5 })
    }

    @Test func differenceIgnoresTheSpeakersKey() {
        let ref = contour(1.0) { t in 150 * pow(2, sin(t * 6) * 3 / 12) }
        // A voice an octave lower saying it the same way: no difference.
        let user = transpose(ref, -12)
        let diff = PitchAnalysis.difference(reference: ref, user: user, map: .identity)
        #expect(!diff.isEmpty)
        #expect(diff.allSatisfy { abs($0.value) < 0.2 })
        let summary = PitchAnalysis.summary(of: diff)
        #expect(summary?.inBand == 1)
        // Flat delivery against a lively reference: out of the band at the peaks.
        let flat = contour(1.0) { _ in 100 }
        let off = PitchAnalysis.summary(of: PitchAnalysis.difference(reference: ref, user: flat, map: .identity))!
        #expect(off.inBand < 1)
    }

    @Test func shapeIsRangeNormalised() {
        let ref = contour(1.0) { t in 200 * pow(2, t * 6 / 12) }
        let deep = transpose(ref, -9)
        let a = PitchAnalysis.normalized(ref), b = PitchAnalysis.normalized(deep)
        #expect(a.count == b.count)
        #expect(zip(a, b).allSatisfy { abs($0.value - $1.value) < 0.01 })
        #expect(a.first!.value < 0.2 && a.last!.value > 0.8)
    }

    @Test func shapeSimilarity() {
        let ref = contour(0.6) { t in 150 * pow(2, t / 0.6 * 5 / 12) }
        let same = transpose(contour(0.9, start: 0.3) { t in 150 * pow(2, t / 0.9 * 5 / 12) }, -7)  // slower, deeper, same rise
        let opposite = contour(0.6) { t in 150 * pow(2, -t / 0.6 * 5 / 12) }
        #expect((PitchAnalysis.shapeSimilarity(reference: ref, user: same) ?? 0) > 0.9)
        #expect((PitchAnalysis.shapeSimilarity(reference: ref, user: opposite) ?? 1) < 0.5)
        #expect(PitchAnalysis.shapeSimilarity(reference: ref, user: []) == nil)
    }
}

@Suite("Milestone 5: fix loop")
struct FixLoopTests {
    @Test func wrongWordsAreMissedAndClose() {
        var e = PronunciationEvaluator.evaluate(expected: ["the", "quiet", "harbour", "slept"], heard: ["the", "quite", "slept"])
        #expect(FixLoop.wrongWords(in: e) == [1, 2])
        e.scores = e.scores.map { _ in WordScore(status: .matched, heard: nil) }
        #expect(FixLoop.wrongWords(in: e).isEmpty)
        #expect(FixLoop.wrongWords(in: nil).isEmpty)
    }

    @Test func sectionsAddContextAndSplitDistantWords() {
        let w = words("one two three four five six seven eight nine ten")
        let sections = FixLoop.sections(targets: [3, 2, 8], words: w)
        #expect(sections.count == 2)
        #expect(sections[0].range == 1 ... 3)
        #expect(sections[0].targets == [2, 3])
        #expect(sections[0].relativeTargets == [1, 2])
        #expect(sections[1].range == 7 ... 8)
        #expect(abs(sections[0].start - (0.4 - 0.05)) < 1e-9)
        #expect(abs(sections[0].end - (1.2 + 0.32 + 0.15)) < 1e-9)
        // The first word has no word before it.
        #expect(FixLoop.sections(targets: [0], words: w)[0].range == 0 ... 0)
        // Words close together share one stretch.
        #expect(FixLoop.sections(targets: [2, 5], words: w).count == 1)
        #expect(FixLoop.sections(targets: [], words: w).isEmpty)
    }

    @Test func checkIsLenientOnShortFragments() {
        // "quiet" heard as "quite" is close: passes in a 2-word fragment…
        let short = FixLoop.check(sectionWords: ["the", "quiet"], targets: [1], heard: ["the", "quite"], referencePitch: nil, attemptPitch: [])
        #expect(short.passed)
        // …but not in a long one.
        let long = FixLoop.check(
            sectionWords: ["and", "then", "the", "quiet", "harbour"], targets: [3, 4], heard: ["and", "then", "the", "quite", "harbour"],
            referencePitch: nil, attemptPitch: []
        )
        #expect(!long.passed)
        // The context word may be wrong; the target may not.
        let context = FixLoop.check(sectionWords: ["the", "harbour"], targets: [1], heard: ["a", "harbour"], referencePitch: nil, attemptPitch: [])
        #expect(context.passed)
        let missed = FixLoop.check(sectionWords: ["the", "harbour"], targets: [1], heard: ["the"], referencePitch: nil, attemptPitch: [])
        #expect(!missed.passed)
    }

    @Test func britishSpellingsMatchTheRecognisersUSSpelling() {
        for (gb, us) in [("harbour", "harbor"), ("colours", "colors"), ("centre", "center"), ("realised", "realized"),
                         ("analyse", "analyze"), ("travelled", "traveled"), ("catalogue", "catalog"), ("favourite", "favorite"), ("defence", "defense")] {
            #expect(PronunciationEvaluator.classify(gb, us) == .matched, "\(gb) / \(us)")
        }
        // Real slips still count.
        #expect(PronunciationEvaluator.classify("slept", "slipped") != .matched)
        #expect(PronunciationEvaluator.classify("hour", "or") != .matched)
    }

    @Test func checkFailsWhenThePitchMovesTheOtherWay() {
        let rise = contour(0.6) { t in 150 * pow(2, t / 0.6 * 5 / 12) }
        let fall = contour(0.6) { t in 150 * pow(2, -t / 0.6 * 5 / 12) }
        let bad = FixLoop.check(sectionWords: ["really"], targets: [0], heard: ["really"], referencePitch: rise, attemptPitch: fall)
        #expect(bad.wordsPassed && !bad.pitchPassed && !bad.passed)
        let good = FixLoop.check(sectionWords: ["really"], targets: [0], heard: ["really"], referencePitch: rise, attemptPitch: transpose(rise, -5))
        #expect(good.passed)
        // Too little voice to judge doesn't fail the round.
        let unknown = FixLoop.check(sectionWords: ["really"], targets: [0], heard: ["really"], referencePitch: rise, attemptPitch: [])
        #expect(unknown.pitchSimilarity == nil && unknown.passed)
    }

    @Test func sliceShiftsToZero() {
        let p = contour(1.0) { _ in 150 }
        let s = FixLoop.slice(p, from: 0.5, to: 0.7)
        #expect(abs(s.first!.time) < 0.011)
        #expect(s.count >= 20 && s.count <= 21)
    }

    @Test func wordTimingsFollowTheAlignment() {
        let heard = [
            TimedWord(word: "the", startTime: 0.1, endTime: 0.2, confidence: 1),
            TimedWord(word: "um", startTime: 0.25, endTime: 0.4, confidence: 1),
            TimedWord(word: "harbour", startTime: 0.5, endTime: 0.9, confidence: 1),
        ]
        let t = FixLoop.wordTimings(expected: ["the", "quiet", "harbour"], heard: heard)
        #expect(t.count == 3)
        #expect(t[0] == WordTiming(start: 0.1, end: 0.2))
        #expect(t[2] == WordTiming(start: 0.5, end: 0.9))
        #expect(PronunciationEvaluator.matchIndices(expected: ["a", "b"], heard: []) == [nil, nil])
    }

    @Test func oldEvaluationsDecodeWithoutTimings() throws {
        let e = PronunciationEvaluator.evaluate(expected: ["hi"], heard: ["hi"])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(e)) as! [String: Any]
        json.removeValue(forKey: "wordTimings")
        let decoded = try JSONDecoder().decode(TakeEvaluation.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.wordTimings == nil)
        #expect(decoded.accuracy == 100)
    }

    @Test func patchScorePenalisesLeftoverScraps() {
        let script = ["the", "quiet", "harbour", "slept"]
        #expect(FixLoop.patchScore(expected: script, heard: ["the", "quiet", "harbor", "slept"]) == 100)
        #expect(FixLoop.patchScore(expected: script, heard: ["quiet", "harbor", "slept"]) == 75)
        #expect(FixLoop.patchScore(expected: script, heard: ["the", "quiet", "harbor", "dilly", "slept"]) == 90)
        #expect(TakePatcher.shift(0.05 ... 0.2, by: -0.1) == 0 ... 0.1)
        #expect(TakePatcher.candidateShifts.first! == (0, 0))
    }

    @Test func afterPassDefaultsToPracticeOnly() {
        #expect(FixLoop.AfterPass.allCases.first == .practiceOnly)
        #expect(FixLoop.AfterPass(rawValue: "patchTake") == .patchTake)
    }
}

@Suite("Milestone 5: patching a take")
struct TakePatcherTests {
    static let rate = 16_000.0

    static func tone(_ seconds: Double, hz: Float, amplitude: Float) -> [Float] {
        (0 ..< Int(seconds * rate)).map { amplitude * sinf(2 * .pi * hz * Float($0) / Float(rate)) }
    }

    static func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * rate)) }

    @Test func cutWindowsSitInThePauses() {
        let timings: [WordTiming?] = [.init(start: 0, end: 0.9), .init(start: 1.3, end: 2.0), .init(start: 2.3, end: 3.0)]
        let w = TakePatcher.cutWindows(timings: timings, range: 1 ... 1, takeDuration: 3.2)!
        #expect(w.cutIn.lowerBound == 0.9 && abs(w.cutIn.upperBound - 1.32) < 1e-9)
        #expect(abs(w.cutOut.lowerBound - 1.98) < 1e-9 && w.cutOut.upperBound == 2.3)
        // The last word: look up to 0.4 s after it.
        let end = TakePatcher.cutWindows(timings: timings, range: 2 ... 2, takeDuration: 3.2)!
        #expect(end.cutOut.upperBound == 3.2)
        // A word that wasn't heard can't be cut around.
        #expect(TakePatcher.cutWindows(timings: [nil, .init(start: 1, end: 2)], range: 0 ... 1, takeDuration: 3) == nil)
    }

    @Test func timingsAreStretchedToTheSpeech() {
        // The recogniser says 2.52…4.56 s; the audio's speech runs 2.53…4.78 s.
        let t: [WordTiming?] = [.init(start: 2.52, end: 2.6), nil, .init(start: 4.24, end: 4.56)]
        let fitted = TakePatcher.fitTimings(t, toSpeech: 2.53 ... 4.78)
        #expect(abs(fitted[0]!.start - 2.53) < 1e-9 && abs(fitted[2]!.end - 4.78) < 1e-9)
        #expect(fitted[1] == nil)
        #expect(abs(fitted[2]!.start - (2.53 + (4.24 - 2.52) * 2.25 / 2.04)) < 1e-9)
        // Nonsense spans are left alone.
        #expect(TakePatcher.fitTimings(t, toSpeech: 0 ... 9) == t)
    }

    @Test func speechSpanOfAFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "M5-span-\(UUID().uuidString.prefix(6)).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let samples = Self.silence(0.5) + Self.tone(1.0, hz: 200, amplitude: 0.3) + Self.silence(0.7)
        do {  // the file is finished when it goes out of scope
            let file = try StudioAudioFormat.createWAV(at: url, sampleRate: Self.rate, channels: 1)
            let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false)!
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))!
            buf.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            try file.write(from: buf)
        }
        let span = try #require(try TakePatcher.speechSpan(of: url))
        #expect(abs(span.lowerBound - 0.5) < 0.02 && abs(span.upperBound - 1.5) < 0.02)
    }

    @Test func spliceReplacesTheMiddleAndMatchesLoudness() {
        let a = Self.tone(0.9, hz: 200, amplitude: 0.3), b = Self.tone(0.7, hz: 300, amplitude: 0.3), c = Self.tone(0.7, hz: 200, amplitude: 0.3)
        let original = a + Self.silence(0.4) + b + Self.silence(0.3) + c
        // The new attempt: quieter (−12 dB) with silence around it.
        let insert = Self.silence(0.5) + Self.tone(0.5, hz: 250, amplitude: 0.075) + Self.silence(0.5)
        let r = TakePatcher.splice(
            original: original, insert: insert, sampleRate: Self.rate,
            cutInWindow: 0.9 ... 1.32, cutOutWindow: 1.98 ... 2.3, crossfade: 0.02
        )
        // Cut in the silences, not in the tones.
        #expect(r.cutIn > 0.9 && r.cutIn < 1.3)
        #expect(r.cutOut > 2.0 && r.cutOut < 2.3)
        // Loudness brought up to the take's.
        #expect(r.gainDB > 9 && r.gainDB <= 12)
        // The start of A and the end of C are untouched.
        #expect(Array(r.samples.prefix(Int(0.85 * Self.rate))) == Array(original.prefix(Int(0.85 * Self.rate))))
        #expect(Array(r.samples.suffix(Int(0.6 * Self.rate))) == Array(original.suffix(Int(0.6 * Self.rate))))
        // Length: head + trimmed insert (0.5 s + 2 × 0.06 s) + tail, less the two blends.
        let expected = r.cutIn + 0.62 + (Double(original.count) / Self.rate - r.cutOut) - 0.04
        #expect(abs(Double(r.samples.count) / Self.rate - expected) < 0.03)
        #expect(r.samples.allSatisfy { abs($0) <= 1 })
    }

    @Test func patchWritesANewFileAndKeepsTheOriginal() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "M5-patch-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ samples: [Float], _ name: String, rate: Double) throws -> URL {
            let url = dir.appending(path: name)
            let file = try StudioAudioFormat.createWAV(at: url, sampleRate: rate, channels: 1)
            let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))!
            buf.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            try file.write(from: buf)
            return url
        }
        let original = try write(Self.tone(0.9, hz: 200, amplitude: 0.3) + Self.silence(0.4) + Self.tone(0.7, hz: 300, amplitude: 0.3) + Self.silence(0.4), "take01.wav", rate: Self.rate)
        // The attempt was recorded at another rate: it's converted.
        let insert = try write([Float](repeating: 0, count: 4_800) + (0 ..< 24_000).map { 0.2 * sinf(2 * .pi * 250 * Float($0) / 48_000) } + [Float](repeating: 0, count: 4_800), "attempt.wav", rate: 48_000)
        let before = try Data(contentsOf: original)
        let out = dir.appending(path: "take02.wav")
        let r = try TakePatcher.patch(original: original, cutInWindow: 0.9 ... 1.32, cutOutWindow: 1.98 ... 2.4, insert: insert, output: out)
        #expect(FileManager.default.fileExists(atPath: out.path))
        #expect(try Data(contentsOf: original) == before)
        #expect(abs((StudioAudioFormat.duration(of: out) ?? 0) - r.duration) < 0.01)
        #expect(r.duration > 1.4 && r.duration < 2.0)
    }
}

@Suite("Milestone 5: Mac voice word timings")
struct SpokenLineTests {
    @Test func timedWordsUseMarkersAndFillGaps() {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 22_050, channels: 1, interleaved: false)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 22_050)!
        buf.frameLength = 22_050
        let text = "the quiet harbour slept"
        // Markers for "the" (0.0), "harbour" (0.5) and "slept" (0.8); none for "quiet".
        let line = LineSpeaker.SpokenLine(buffer: buf, text: text, words: [
            (0.0, NSRange(location: 0, length: 3)), (0.5, NSRange(location: 10, length: 7)), (0.8, NSRange(location: 18, length: 5)),
        ])
        let w = line.timedWords
        #expect(w.map(\.word) == ["the", "quiet", "harbour", "slept"])
        #expect(w[0].startTime == 0 && abs(w[1].startTime - 0.25) < 1e-9 && w[2].startTime == 0.5)
        #expect(abs(w[3].endTime - 1.0) < 1e-6)
        #expect(abs(line.duration - 1.0) < 1e-9)
    }
}
