import Foundation

/// Turns a pasted narration script into practice phrases: `#` headings become
/// chapters, `[tags]` set each line's delivery style, sentences are split at
/// `.` `!` `?` and long ones again at `,` `;` `:` or dashes.
public enum StyleProfileService {
    /// Speaking pace the stored word timings assume. The karaoke sweep scales
    /// from this to the WPM you choose.
    public static let baselineWPM: Double = 145
    /// Sentences longer than this are split at natural pauses (~10 s at 145 WPM).
    public static let maxWordsPerPhrase = 28

    public struct Sentence: Hashable, Sendable {
        public var text: String
        public var style: DeliveryStyle
        public var chapterIndex: Int
        public var chapterTitle: String
        /// The style came from a tag in the script (not the default).
        public var hasExplicitStyle = false
        public var wordCount: Int { text.split(whereSeparator: \.isWhitespace).count }
    }

    public struct ParsedScript: Sendable {
        public var sentences: [Sentence]
        public var chapterTitles: [String]
        /// True when the script had `#` headings.
        public var hasHeadings: Bool
        /// Bracketed words that aren't one of the five styles (removed from the text).
        public var unknownTags: [String]
        public var wordCount: Int { sentences.reduce(0) { $0 + $1.wordCount } }
        public static let empty = ParsedScript(sentences: [], chapterTitles: [], hasHeadings: false, unknownTags: [])
        /// Estimated narration length at `wpm`.
        public func estimatedDuration(wpm: Double = StyleProfileService.baselineWPM) -> TimeInterval {
            Double(wordCount) / wpm * 60
        }
    }

    // MARK: - Parsing

    public static func parse(_ script: String, maxWords: Int = maxWordsPerPhrase) -> ParsedScript {
        var sentences: [Sentence] = []
        var titles: [String] = []
        var hasHeadings = false
        var unknown: [String] = []
        var chapterIndex = 0
        var chapterTitle = "Chapter 1"
        var paragraph: [String] = []
        var pendingStyle: DeliveryStyle?

        func flushParagraph() {
            let text = paragraph.joined(separator: " ")
            paragraph.removeAll()
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            for range in sentenceRanges(in: text) {
                let raw = String(text[range])
                let (clean, style, unknownHere) = stripTags(raw)
                unknown += unknownHere
                if clean.isEmpty {
                    // A tag on its own applies to the next sentence.
                    if let style { pendingStyle = style }
                    continue
                }
                if titles.count <= chapterIndex { titles.append(chapterTitle) }
                let finalStyle = style ?? pendingStyle ?? .normal
                let explicit = style != nil || pendingStyle != nil
                pendingStyle = nil
                for piece in splitLong(clean, maxWords: maxWords) {
                    sentences.append(Sentence(text: piece, style: finalStyle, chapterIndex: chapterIndex, chapterTitle: chapterTitle, hasExplicitStyle: explicit))
                }
            }
        }

        for rawLine in script.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let title = heading(in: line) {
                flushParagraph()
                // The first heading names chapter 0 unless text came before it.
                if hasHeadings || !sentences.isEmpty { chapterIndex = titles.count }
                hasHeadings = true
                chapterTitle = title
                pendingStyle = nil
                continue
            }
            if line.isEmpty { flushParagraph() } else { paragraph.append(line) }
        }
        flushParagraph()
        var seen = Set<String>()
        let uniqueUnknown = unknown.filter { seen.insert($0.lowercased()).inserted }
        return ParsedScript(sentences: sentences, chapterTitles: titles, hasHeadings: hasHeadings, unknownTags: uniqueUnknown)
    }

    /// `# Title` / `## Title` (up to six #) → "Title".
    static func heading(in line: String) -> String? {
        guard line.hasPrefix("#") else { return nil }
        let hashes = line.prefix { $0 == "#" }
        guard hashes.count <= 6 else { return nil }
        let rest = line.dropFirst(hashes.count)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    /// `[word]` — built per call because Regex isn't Sendable.
    private static var tagPattern: Regex<(Substring, Substring)> { /\[\s*([A-Za-z][A-Za-z-]{0,20})\s*\]/ }

    /// Removes `[word]` tags; returns the cleaned text, the last style tag found, and unknown tags.
    static func stripTags(_ text: String) -> (String, DeliveryStyle?, [String]) {
        var style: DeliveryStyle?
        var unknown: [String] = []
        for match in text.matches(of: tagPattern) {
            let word = String(match.output.1)
            if let s = DeliveryStyle(tag: word) { style = s } else { unknown.append("[\(word)]") }
        }
        let cleaned = text.replacing(tagPattern, with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (cleaned, style, unknown)
    }

    // MARK: - Sentences

    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "jr", "sr", "vs", "etc", "prof", "mt", "lt", "sgt", "capt", "col", "gen",
        "e.g", "i.e", "approx", "dept", "fig", "no", "vol",
    ]
    private static let closers: Set<Character> = ["\"", "”", "’", "'", ")", "]", "»"]

    /// Sentence ranges in `text` (trimmed of surrounding spaces).
    public static func sentenceRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start = text.startIndex
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            guard ch == "." || ch == "!" || ch == "?" || ch == "…" else { i = text.index(after: i); continue }
            // Swallow runs like "?!" or "..." and closing quotes.
            var end = text.index(after: i)
            while end < text.endIndex, ".!?…".contains(text[end]) { end = text.index(after: end) }
            let punct = text[i..<end]
            while end < text.endIndex, closers.contains(text[end]) { end = text.index(after: end) }
            let atEnd = end == text.endIndex
            guard atEnd || text[end].isWhitespace else { i = end; continue }
            var isBoundary = true
            if punct == "." {
                let word = text[start..<i].split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
                let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"“‘'([")).lowercased()
                if abbreviations.contains(bare) { isBoundary = false }
                if bare.count == 1, bare.first?.isLetter == true { isBoundary = false }  // initials: "J. K."
            }
            // A lowercase word next means the sentence goes on: "p.m. on", "approx. two",
            // and dialogue like "Run!" she shouted.
            if !atEnd, let next = text[end...].first(where: { !$0.isWhitespace }), next.isLowercase { isBoundary = false }
            if isBoundary {
                if let r = trimmed(text, start..<end) { ranges.append(r) }
                start = end
            }
            i = end
        }
        if let r = trimmed(text, start..<text.endIndex) { ranges.append(r) }
        return ranges
    }

    private static func trimmed(_ text: String, _ range: Range<String.Index>) -> Range<String.Index>? {
        var lo = range.lowerBound, hi = range.upperBound
        while lo < hi, text[lo].isWhitespace { lo = text.index(after: lo) }
        while hi > lo, text[text.index(before: hi)].isWhitespace { hi = text.index(before: hi) }
        return lo < hi ? lo..<hi : nil
    }

    /// Splits a sentence over `maxWords` at the `,` `;` `:` or dash nearest
    /// its middle (then at "and"/"but"…, then at the middle), until every
    /// piece fits.
    public static func splitLong(_ sentence: String, maxWords: Int = maxWordsPerPhrase) -> [String] {
        let words = sentence.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > maxWords else { return [sentence] }
        let middle = Double(words.count) / 2
        func nearest(_ candidates: [Int]) -> Int? {
            candidates.filter { $0 > 0 && $0 < words.count }.min { abs(Double($0) - middle) < abs(Double($1) - middle) }
        }
        let pauses = words.indices.dropFirst().filter { i in
            let prev = words[i - 1]
            return prev.hasSuffix(",") || prev.hasSuffix(";") || prev.hasSuffix(":") || prev.hasSuffix("—")
                || prev.hasSuffix("–") || words[i] == "—" || words[i] == "–" || words[i].hasPrefix("—")
        }
        let conjunctions: Set<String> = ["and", "but", "so", "because", "while", "when", "then", "or", "until", "as"]
        let joins = words.indices.dropFirst().filter { conjunctions.contains(words[$0].lowercased()) }
        let cut = nearest(pauses) ?? nearest(joins) ?? words.count / 2
        let left = words[..<cut].joined(separator: " ")
        let right = words[cut...].joined(separator: " ")
        return splitLong(left, maxWords: maxWords) + splitLong(right, maxWords: maxWords)
    }

    // MARK: - Word timing

    /// Estimated word timings for a line read at `wpm`: longer words (more
    /// syllables) get more time, and commas/full stops add a short pause.
    public static func estimatedWords(for text: String, wpm: Double = baselineWPM) -> [TimedWord] {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }
        let total = Double(tokens.count) / wpm * 60
        let weights = tokens.map { token -> (speak: Double, pause: Double) in
            let pause: Double = token.last.map { ",;:—–".contains($0) ? 0.6 : ".!?…".contains($0) ? 1.0 : 0 } ?? 0
            return (Double(syllables(in: token)), pause)
        }
        let unit = total / weights.reduce(0) { $0 + $1.speak + $1.pause }
        var t = 0.0
        var out: [TimedWord] = []
        for (token, w) in zip(tokens, weights) {
            let start = t
            t += w.speak * unit
            out.append(TimedWord(word: token, startTime: start, endTime: t, confidence: 1))
            t += w.pause * unit
        }
        return out
    }

    /// Rough syllable count: vowel groups, at least one.
    static func syllables(in word: String) -> Int {
        let letters = word.lowercased().filter(\.isLetter)
        if letters.isEmpty { return max(1, word.filter(\.isNumber).count) }
        var count = 0
        var previousVowel = false
        for ch in letters {
            let vowel = "aeiouy".contains(ch)
            if vowel && !previousVowel { count += 1 }
            previousVowel = vowel
        }
        if letters.hasSuffix("e"), count > 1, !letters.hasSuffix("le") { count -= 1 }
        return max(1, count)
    }

    // MARK: - Project

    /// Practice phrases for a parsed script. Times are estimates at the baseline pace.
    /// Without `#` headings the phrases get no chapter, so no chapter headers or exports.
    public static func makeClips(from parsed: ParsedScript) -> [PhraseClip] {
        var t = 0.0
        return parsed.sentences.enumerated().map { i, s in
            let words = estimatedWords(for: s.text)
            let duration = words.last?.endTime ?? 0.5
            defer { t += duration + 0.35 }
            return PhraseClip(
                index: i, startTime: t, endTime: t + duration,
                isTranscribed: true, words: words, transcriptText: s.text,
                chapterTitle: parsed.hasHeadings ? s.chapterTitle : nil, chapterIndex: s.chapterIndex, deliveryStyle: s.style
            )
        }
    }

    // MARK: - Auto-suggest

    public struct AutoTagRules: Hashable, Sendable {
        /// `[whisper]` for whispered, murmured, softly, quietly, "barely a sound"…
        public var whisper = true
        /// `[dramatic]` for `!` and shouted, yelled, roared, screamed…
        public var dramatic = true
        /// `[fast]` for sprinted, bolted, suddenly, rushed, heartbeat…
        public var fast = true
        /// `[slow]` for `...`, `—` and shadows, silence, slowly, waited…
        public var slow = true
        public init() {}
    }

    static let whisperCues = ["whispered", "whispering", "whispers", "whisper", "murmured", "murmuring", "murmur",
                              "softly", "quietly", "barely a sound", "under her breath", "under his breath",
                              "under their breath", "hushed", "breathed"]
    static let dramaticCues = ["shouted", "shouting", "yelled", "yelling", "roared", "screamed", "screaming",
                               "bellowed", "shrieked", "cried out", "howled"]
    static let fastCues = ["sprinted", "bolted", "suddenly", "rushed", "dashed", "raced", "lunged", "heartbeat",
                           "in an instant", "hurried", "scrambled", "darted"]
    static let slowCues = ["shadows", "shadow", "silence", "silent", "slowly", "waited", "darkness", "hesitated",
                           "lingered", "stillness"]

    /// The style the rules suggest for one sentence, or nil.
    public static func suggestStyle(for sentence: String, rules: AutoTagRules = .init()) -> DeliveryStyle? {
        let lower = sentence.lowercased()
        func has(_ cues: [String]) -> Bool { cues.contains { containsWord($0, in: lower) } }
        if rules.whisper, has(whisperCues) { return .whisper }
        if rules.dramatic, sentence.contains("!") || has(dramaticCues) { return .dramatic }
        if rules.fast, has(fastCues) { return .fast }
        if rules.slow, sentence.contains("...") || sentence.contains("…") || sentence.contains("—") || has(slowCues) { return .slow }
        return nil
    }

    private static func containsWord(_ phrase: String, in text: String) -> Bool {
        var search = text.startIndex..<text.endIndex
        while let r = text.range(of: phrase, range: search) {
            let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
            let after = r.upperBound == text.endIndex ? nil : text[r.upperBound]
            if !(before?.isLetter ?? false), !(after?.isLetter ?? false) { return true }
            search = r.upperBound..<text.endIndex
        }
        return false
    }

    /// Inserts suggested `[tags]` in front of sentences that have none. Headings
    /// and already-tagged sentences are left alone. Returns the new text and
    /// how many tags were added.
    public static func autoSuggestEmotionTags(for script: String, rules: AutoTagRules = .init()) -> (text: String, added: Int) {
        var added = 0
        var pendingTag = false  // a tag alone on the previous line covers this sentence
        let lines = script.components(separatedBy: "\n").map { line -> String in
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if heading(in: trimmedLine) != nil || trimmedLine.isEmpty { pendingTag = false; return line }
            var result = line
            let ranges = sentenceRanges(in: line)
            var insertions: [(String.Index, DeliveryStyle)] = []
            for (n, range) in ranges.enumerated() {
                let sentence = String(line[range])
                let (clean, existing, _) = stripTags(sentence)
                if clean.isEmpty { pendingTag = existing != nil; continue }
                defer { pendingTag = false }
                if existing != nil || (n == 0 && pendingTag) { continue }
                if let style = suggestStyle(for: clean, rules: rules), style != .normal {
                    insertions.append((range.lowerBound, style))
                }
            }
            for (index, style) in insertions.reversed() {
                let offset = line.distance(from: line.startIndex, to: index)
                let target = result.index(result.startIndex, offsetBy: offset)
                result.insert(contentsOf: style.tag + " ", at: target)
                added += 1
            }
            return result
        }
        return (lines.joined(separator: "\n"), added)
    }
}
