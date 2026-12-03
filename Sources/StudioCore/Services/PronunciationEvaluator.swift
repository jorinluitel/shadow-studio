import Foundation

/// Lines up what the recogniser heard in a take with the phrase script and
/// marks each script word matched, close or missed.
///
/// Alignment is a weighted edit distance over words (substitution cost =
/// 1 − similarity), so one dropped or extra word doesn't shift every word
/// after it.
public enum PronunciationEvaluator {
    /// Scores a take. `expected` is the phrase script; `heard` is the take's transcript.
    public static func evaluate(expected: [String], heard: [String], scriptText: String? = nil) -> TakeEvaluation {
        let scores = align(expected: expected, heard: heard)
        let points = scores.reduce(0.0) { sum, s in
            switch s.status {
            case .matched: sum + 1
            case .close: sum + 0.5
            case .missed: sum
            }
        }
        let accuracy = expected.isEmpty ? 0 : 100 * points / Double(expected.count)
        return TakeEvaluation(
            scores: scores,
            heardText: heard.joined(separator: " "),
            accuracy: accuracy,
            scriptText: scriptText ?? expected.joined(separator: " ")
        )
    }

    /// One score per expected word.
    public static func align(expected: [String], heard rawHeard: [String]) -> [WordScore] {
        let e = expected.map(normalize)
        let heard = joinCompounds(rawHeard, expected: e)
        let h = heard.map(normalize)
        let n = e.count, m = h.count
        guard n > 0 else { return [] }
        guard m > 0 else { return expected.map { _ in WordScore(status: .missed, heard: nil) } }

        let pairs = pairIndices(e, h)
        var scores = [WordScore](repeating: WordScore(status: .missed, heard: nil), count: n)
        for (i, j) in pairs.enumerated() {
            if let j { scores[i] = WordScore(status: classify(e[i], h[j]), heard: heard[j]) }
        }
        return scores
    }

    /// For each expected word, the index of the heard word it lines up with
    /// (nil when skipped). Heard words aren't joined into compounds, so the
    /// indices point into `heard` as given (for word timings).
    public static func matchIndices(expected: [String], heard: [String]) -> [Int?] {
        pairIndices(expected.map(normalize), heard.map(normalize))
    }

    /// Weighted edit-distance alignment of normalised words.
    static func pairIndices(_ e: [String], _ h: [String]) -> [Int?] {
        let n = e.count, m = h.count
        guard n > 0 else { return [] }
        guard m > 0 else { return Array(repeating: nil, count: n) }
        let gap = 1.0
        var cost = [[Double]](repeating: [Double](repeating: 0, count: m + 1), count: n + 1)
        var move = [[UInt8]](repeating: [UInt8](repeating: 0, count: m + 1), count: n + 1)  // 0 diag, 1 up (skip expected), 2 left (extra heard)
        for i in 1...n { cost[i][0] = Double(i) * gap; move[i][0] = 1 }
        for j in 1...m { cost[0][j] = Double(j) * gap; move[0][j] = 2 }
        for i in 1...n {
            for j in 1...m {
                let diag = cost[i - 1][j - 1] + (1 - similarity(e[i - 1], h[j - 1]))
                let up = cost[i - 1][j] + gap
                let left = cost[i][j - 1] + gap
                if diag <= up, diag <= left { cost[i][j] = diag; move[i][j] = 0 }
                else if up <= left { cost[i][j] = up; move[i][j] = 1 }
                else { cost[i][j] = left; move[i][j] = 2 }
            }
        }
        var pairs = [Int?](repeating: nil, count: n)
        var i = n, j = m
        while i > 0 || j > 0 {
            if i > 0, j > 0, move[i][j] == 0 {
                pairs[i - 1] = j - 1
                i -= 1; j -= 1
            } else if i > 0, j == 0 || move[i][j] == 1 {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs
    }

    /// Matched / close / missed for one aligned pair (both already normalised).
    public static func classify(_ expected: String, _ heard: String) -> WordMatchStatus {
        if expected == heard { return .matched }
        if expected.isEmpty || heard.isEmpty { return .missed }
        // The recogniser writes US spelling: "harbour" said right comes back "harbor".
        if usSpelling(expected) == usSpelling(heard) { return .matched }
        if stem(expected) == stem(heard) { return .close }           // dropped -s / -ed / -ing
        if phoneticKey(expected) == phoneticKey(heard) { return .close }  // sounds alike
        if levenshteinSimilarity(expected, heard) >= 0.6 { return .close } // slight vowel/consonant slip
        return .missed
    }

    /// 0…1 — used for alignment cost.
    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        switch classify(a, b) {
        case .matched: return 1
        case .close: return max(0.6, levenshteinSimilarity(a, b))
        case .missed: return levenshteinSimilarity(a, b) * 0.5
        }
    }

    // MARK: - Normalisation

    /// Lowercase, no punctuation or hyphens, numbers spelt out, curly quotes straightened.
    public static func normalize(_ word: String) -> String {
        var w = word.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
        if let time = spellTime(w) { return time }
        w = w.filter { $0.isLetter || $0.isNumber || $0 == "'" }
        while w.hasPrefix("'") { w.removeFirst() }
        while w.hasSuffix("'") { w.removeLast() }
        if let n = Int(w), let spelt = spell(n) { return spelt }
        return w
    }

    /// British spellings in their US form, so a spelling difference isn't
    /// marked as a pronunciation slip: colour/color, centre/center,
    /// realise/realize, analyse/analyze, travelled/traveled, catalogue/catalog.
    static func usSpelling(_ w: String) -> String {
        var s = w
        let rules: [(String, String)] = [
            ("ogue", "og"), ("ours", "ors"), ("our", "or"), ("ourite", "orite"),
            ("tres", "ters"), ("tre", "ter"),
            ("isation", "ization"), ("ising", "izing"), ("ised", "ized"), ("ises", "izes"), ("ise", "ize"),
            ("ysing", "yzing"), ("ysed", "yzed"), ("yse", "yze"),
            ("elled", "eled"), ("elling", "eling"), ("ence", "ense"),
        ]
        for (gb, us) in rules where s.count > gb.count + 2 {
            // At the end of the word, or before a plural/past ending.
            for tail in ["", "s", "ed", "ing", "ful", "ite", "able"] where s.hasSuffix(gb + tail) {
                s = String(s.dropLast(gb.count + tail.count)) + us + tail
                return s
            }
        }
        return s
    }

    /// Strips common inflections and the possessive.
    static func stem(_ w: String) -> String {
        var s = w
        if s.hasSuffix("'s") { s.removeLast(2) }
        s = s.replacingOccurrences(of: "'", with: "")
        for suffix in ["ing", "ied", "ies", "ed", "es", "s", "d"] where s.count > suffix.count + 2 && s.hasSuffix(suffix) {
            s.removeLast(suffix.count)
            break
        }
        return s
    }

    /// A rough sound-alike key: common spellings of the same sound merged,
    /// vowels after the first letter dropped, repeats collapsed.
    static func phoneticKey(_ w: String) -> String {
        var s = w.replacingOccurrences(of: "'", with: "")
        let rules: [(String, String)] = [
            ("tch", "ch"), ("ph", "f"), ("gh", ""), ("ck", "k"), ("dg", "j"), ("sch", "sk"),
            ("wh", "w"), ("qu", "kw"), ("x", "ks"), ("z", "s"), ("ce", "se"), ("ci", "si"), ("cy", "sy"),
            ("c", "k"), ("q", "k"), ("th", "t"), ("v", "f"),
        ]
        if s.hasPrefix("kn") || s.hasPrefix("gn") || s.hasPrefix("wr") { s.removeFirst() }
        for (a, b) in rules { s = s.replacingOccurrences(of: a, with: b) }
        guard let first = s.first else { return "" }
        var out = String(first)
        for ch in s.dropFirst() where !"aeiouyhw".contains(ch) {
            if out.last != ch { out.append(ch) }
        }
        return out
    }

    /// 1 − edit distance / longer length.
    static func levenshteinSimilarity(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        if x.isEmpty || y.isEmpty { return x.count == y.count ? 1 : 0 }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// Joins two heard words that spell one script word ("every day" →
    /// "everyday"), unless the script itself has them as two words.
    static func joinCompounds(_ heard: [String], expected: [String]) -> [String] {
        let wanted = Set(expected)
        let pairs = Set(zip(expected, expected.dropFirst()).map { $0 + " " + $1 })
        var out: [String] = []
        var j = 0
        while j < heard.count {
            if j + 1 < heard.count {
                let a = normalize(heard[j]), b = normalize(heard[j + 1])
                if wanted.contains(a + b), !pairs.contains(a + " " + b), !wanted.contains(b) {
                    out.append(heard[j] + " " + heard[j + 1])
                    j += 2
                    continue
                }
            }
            out.append(heard[j])
            j += 1
        }
        return out
    }

    // MARK: - Numbers

    private static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                               "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    /// A clock time as it's said, joined: "2:17" → "twoseventeen", "2:05" →
    /// "twoohfive", "2:00" → "twooclock". Also "2.17" (how the recogniser
    /// sometimes writes it). Nil for anything else.
    static func spellTime(_ word: String) -> String? {
        let w = word.trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: ":")))
        let parts = w.split(separator: ":", omittingEmptySubsequences: false)
        let pieces = parts.count == 2 ? parts : w.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 2, (1 ... 2).contains(pieces[0].count), pieces[1].count == 2,
              let h = Int(pieces[0]), let m = Int(pieces[1]), (0 ... 24).contains(h), (0 ... 59).contains(m),
              let hour = spell(h) else { return nil }
        if m == 0 { return hour + "oclock" }
        return hour + (m < 10 ? "oh" : "") + spell(m)!
    }

    /// Spells 0…9999 as one joined word ("21" → "twentyone").
    static func spell(_ n: Int) -> String? {
        guard n >= 0, n < 10_000 else { return nil }
        if n < 20 { return ones[n] }
        if n < 100 { return tens[n / 10] + (n % 10 == 0 ? "" : ones[n % 10]) }
        if n < 1000 { return ones[n / 100] + "hundred" + (n % 100 == 0 ? "" : spell(n % 100)!) }
        return spell(n / 1000)! + "thousand" + (n % 1000 == 0 ? "" : spell(n % 1000)!)
    }
}
