import Foundation

/// Lays pasted lyrics over a song's phrases.
///
/// Speech recognition is weak on singing, but what it does catch is enough
/// to anchor the lyrics: each lyric word that lines up with a heard word
/// goes to that word's phrase (with its timing); the words in between are
/// shared out by phrase length. Without anything heard, the lyrics are
/// spread over the phrases by how long each one is sung.
public enum LyricsAligner {
    /// One phrase as the aligner sees it.
    public struct Phrase: Sendable {
        /// Seconds of the phrase (its clip length).
        public var duration: TimeInterval
        /// Seconds of the phrase that are sung (voiced), for spreading.
        public var sungDuration: TimeInterval
        /// What the recogniser heard, timed in the clip.
        public var heard: [TimedWord]
        public init(duration: TimeInterval, sungDuration: TimeInterval? = nil, heard: [TimedWord] = []) {
            self.duration = duration
            self.sungDuration = sungDuration ?? duration
            self.heard = heard
        }
    }

    /// Lyrics as words: section labels ("[Chorus]", "(x2)") and blank lines dropped.
    public static func words(in lyrics: String) -> [String] {
        var out: [String] = []
        for line in lyrics.split(whereSeparator: \.isNewline) {
            var text = String(line)
            for (open, close) in [("[", "]"), ("(", ")"), ("{", "}")] {
                while let a = text.range(of: open), let b = text.range(of: close, range: a.upperBound ..< text.endIndex) {
                    text.removeSubrange(a.lowerBound ..< b.upperBound)
                }
            }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            // "Chorus:", "Verse 2:" on their own line.
            if trimmed.hasSuffix(":"), trimmed.split(separator: " ").count <= 3 { continue }
            out += trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        return out
    }

    /// The lyric words for each phrase, with timings inside the phrase.
    public static func assign(lyrics: [String], to phrases: [Phrase]) -> [[TimedWord]] {
        guard !phrases.isEmpty else { return [] }
        guard !lyrics.isEmpty else { return phrases.map { _ in [] } }

        // Every heard word, in order, with its phrase.
        var heard: [(phrase: Int, word: TimedWord)] = []
        for (i, p) in phrases.enumerated() { heard += p.heard.map { (i, $0) } }
        let pairs = heard.isEmpty ? Array(repeating: nil, count: lyrics.count)
            : PronunciationEvaluator.matchIndices(expected: lyrics, heard: heard.map(\.word.word))

        // Phrase of each lyric word: from its match, or shared out between
        // the matched words either side by sung length.
        var phraseOf = pairs.map { $0.map { heard[$0].phrase } }
        // Matches must run forward; drop any that go backwards.
        var last = -1
        for i in phraseOf.indices {
            if let p = phraseOf[i] {
                if p < last { phraseOf[i] = nil } else { last = p }
            }
        }
        var i = 0
        while i < lyrics.count {
            guard phraseOf[i] == nil else { i += 1; continue }
            var j = i
            while j < lyrics.count, phraseOf[j] == nil { j += 1 }
            let lo = i > 0 ? phraseOf[i - 1]! : 0
            let hi = j < lyrics.count ? phraseOf[j]! : phrases.count - 1
            let span = Array(lo ... max(lo, hi))
            // Time free for these words: after the anchor before them, before
            // the anchor after them, whole phrases in between.
            let before = i > 0 ? pairs[i - 1].map { heard[$0].word } : nil
            let after = j < lyrics.count ? pairs[j].map { heard[$0].word } : nil
            let weights = span.map { n -> Double in
                var w = phrases[n].sungDuration
                if n == lo, let b = before, heard.isEmpty == false { w = max(0, phrases[n].duration - b.endTime) * w / max(0.01, phrases[n].duration) }
                if n == hi, let a = after, n != lo || before == nil { w = a.startTime * phrases[n].sungDuration / max(0.01, phrases[n].duration) }
                return max(0.2, w)
            }
            let total = weights.reduce(0, +)
            // Each gap word lands where its share of the stretch falls.
            for k in i ..< j {
                let position = (Double(k - i) + 0.5) / Double(j - i) * total
                var acc = 0.0
                var chosen = span.last!
                for (n, w) in weights.enumerated() {
                    acc += w
                    if position <= acc { chosen = span[n]; break }
                }
                phraseOf[k] = chosen
            }
            i = j
        }

        // Timings inside each phrase.
        var out: [[TimedWord]] = phrases.map { _ in [] }
        for (n, phrase) in phrases.enumerated() {
            let idx = lyrics.indices.filter { phraseOf[$0] == n }
            guard !idx.isEmpty else { continue }
            let anchors: [Int: TimedWord] = Dictionary(uniqueKeysWithValues: idx.compactMap { k in
                pairs[k].flatMap { heard[$0].phrase == n ? (k, heard[$0].word) : nil }
            })
            out[n] = timed(words: idx.map { lyrics[$0] }, anchors: idx.map { anchors[$0] }, duration: phrase.duration)
        }
        return out
    }

    /// Times for one phrase's words: anchored words keep the recogniser's
    /// times, the rest are spread by length between their neighbours.
    static func timed(words: [String], anchors: [TimedWord?], duration: TimeInterval) -> [TimedWord] {
        let lead = min(0.15, duration * 0.05)
        let end = max(lead + 0.1, duration - min(0.3, duration * 0.08))
        var out: [TimedWord] = []
        var i = 0
        while i < words.count {
            if let a = anchors[i] {
                let start = max(out.last?.endTime ?? 0, a.startTime)
                out.append(TimedWord(word: words[i], startTime: start, endTime: max(start + 0.05, a.endTime), confidence: a.confidence))
                i += 1
                continue
            }
            var j = i
            while j < words.count, anchors[j] == nil { j += 1 }
            let from = out.last?.endTime ?? lead
            let to = j < words.count ? max(from + 0.1 * Double(j - i), anchors[j]!.startTime) : max(from + 0.1 * Double(j - i), end)
            let weights = words[i ..< j].map { Double(max(1, $0.count)) }
            let total = weights.reduce(0, +)
            var t = from
            for (k, w) in weights.enumerated() {
                let d = (to - from) * w / total
                out.append(TimedWord(word: words[i + k], startTime: t, endTime: t + d, confidence: 0))
                t += d
            }
            i = j
        }
        return out
    }
}
