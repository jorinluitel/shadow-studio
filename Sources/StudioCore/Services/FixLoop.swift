import Foundation

/// The fix loop: replay a short stretch with the words you got wrong, you
/// repeat it, and only those words are checked, round after round, until
/// they're clear and the pitch moves the same way.
public enum FixLoop {
    /// What happens once every stretch passes.
    public enum AfterPass: String, CaseIterable, Codable, Identifiable, Sendable {
        /// Just practice: nothing is saved.
        case practiceOnly
        /// Record the whole phrase again straight away.
        case recordWholePhrase
        /// Join the passing attempt into your take as a new take.
        case patchTake
        /// Choose each time.
        case ask

        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .practiceOnly: "Practice only"
            case .recordWholePhrase: "Record the whole phrase"
            case .patchTake: "Patch into my take"
            case .ask: "Ask me each time"
            }
        }
    }

    /// One stretch of the script to loop.
    public struct Section: Hashable, Sendable {
        /// Script word indices played and checked (the words to fix plus the
        /// context word before them).
        public var range: ClosedRange<Int>
        /// The words being fixed (script indices).
        public var targets: [Int]
        /// Where the stretch sits in the reference phrase (seconds).
        public var start: TimeInterval
        public var end: TimeInterval

        public var duration: TimeInterval { max(0, end - start) }
        /// Target positions inside the section (0 = its first word).
        public var relativeTargets: [Int] { targets.map { $0 - range.lowerBound } }
    }

    /// Words worth fixing in a take: missed or only close.
    public static func wrongWords(in evaluation: TakeEvaluation?) -> [Int] {
        guard let evaluation else { return [] }
        return evaluation.scores.indices.filter { evaluation.scores[$0].status != .matched }
    }

    /// Groups the words to fix into stretches, each starting `context` words
    /// earlier. Words up to `joinGap` apart share a stretch.
    public static func sections(
        targets: [Int], words: [TimedWord], context: Int = 1, joinGap: Int = 3, phraseDuration: TimeInterval? = nil
    ) -> [Section] {
        let wanted = Array(Set(targets.filter { words.indices.contains($0) })).sorted()
        guard !wanted.isEmpty else { return [] }
        var clusters: [[Int]] = [[wanted[0]]]
        for t in wanted.dropFirst() {
            if t - clusters[clusters.count - 1].last! <= joinGap { clusters[clusters.count - 1].append(t) } else { clusters.append([t]) }
        }
        let end = phraseDuration ?? (words.last?.endTime ?? 0) + 0.3
        return clusters.map { c in
            let lo = max(0, c.first! - context), hi = c.last!
            return Section(
                range: lo ... hi, targets: c,
                start: max(0, words[lo].startTime - 0.05),
                end: min(end, words[hi].endTime + 0.15)
            )
        }
    }

    /// The result of one attempt.
    public struct Verdict: Hashable, Sendable {
        /// One score per word in the section.
        public var scores: [WordScore]
        /// Every word being fixed passed (the context word doesn't count).
        public var wordsPassed: Bool
        /// 0…1 rise-and-fall likeness, nil when it couldn't be measured.
        public var pitchSimilarity: Double?
        public var pitchPassed: Bool
        public var passed: Bool { wordsPassed && pitchPassed }
    }

    /// Fragments this short are checked leniently: "close" counts as a pass.
    public static let shortFragmentWords = 4
    /// Pitch passes at this likeness (≈ 2.4 semitones apart on average) or better.
    public static let pitchPassSimilarity = 0.4

    /// Checks an attempt at a section: only its own words, leniently.
    public static func check(
        sectionWords: [String], targets: [Int], heard: [String],
        referencePitch: [PitchPoint]?, attemptPitch: [PitchPoint]
    ) -> Verdict {
        let scores = PronunciationEvaluator.align(expected: sectionWords, heard: heard)
        let lenient = sectionWords.count <= shortFragmentWords
        let wordsPassed = targets.allSatisfy { i in
            guard scores.indices.contains(i) else { return true }
            switch scores[i].status {
            case .matched: return true
            case .close: return lenient
            case .missed: return false
            }
        }
        let similarity = referencePitch.flatMap { PitchAnalysis.shapeSimilarity(reference: $0, user: attemptPitch) }
        // Too little voice to judge: don't fail the round over it.
        let pitchPassed = similarity.map { $0 >= pitchPassSimilarity } ?? true
        return Verdict(scores: scores, wordsPassed: wordsPassed, pitchSimilarity: similarity, pitchPassed: pitchPassed)
    }

    /// The part of a contour inside `start…end`, shifted to start at 0.
    public static func slice(_ points: [PitchPoint], from start: TimeInterval, to end: TimeInterval) -> [PitchPoint] {
        points.filter { $0.time >= start && $0.time <= end }.map {
            PitchPoint(time: $0.time - start, frequencyHz: $0.frequencyHz, confidence: $0.confidence)
        }
    }

    /// How well a patched take reads the whole phrase: accuracy, less 10
    /// for every extra word heard (a scrap of the old take left at a join).
    public static func patchScore(expected: [String], heard: [String]) -> Double {
        let e = PronunciationEvaluator.evaluate(expected: expected, heard: heard)
        let used = e.scores.filter { $0.heard != nil }.count
        return e.accuracy - 10 * Double(max(0, heard.count - used))
    }

    /// Where each script word was heard, from the recogniser's timed words.
    public static func wordTimings(expected: [String], heard: [TimedWord]) -> [WordTiming?] {
        let pairs = PronunciationEvaluator.matchIndices(expected: expected, heard: heard.map(\.word))
        return pairs.map { j in j.map { WordTiming(start: heard[$0].startTime, end: heard[$0].endTime) } }
    }
}
