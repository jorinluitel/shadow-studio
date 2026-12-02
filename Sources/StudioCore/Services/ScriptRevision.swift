import Foundation

/// Applies an edited script to a script project without losing work:
/// sentences that didn't change keep their takes, scores and style; a
/// sentence that was only reworded keeps its takes (re-scored against the
/// new words); new sentences start empty; removed ones are reported so their
/// takes can be moved to the Trash.
public enum ScriptRevision {
    public struct Result: Sendable {
        public var clips: [PhraseClip]
        public var unchanged: Int
        /// Reworded sentences that kept their takes.
        public var reworded: Int
        public var added: Int
        /// Old phrases with no place in the new script.
        public var removed: [PhraseClip]
        public var removedTakeCount: Int { removed.reduce(0) { $0 + $1.userTakes.count } }
        public var hasChanges: Bool { reworded > 0 || added > 0 || !removed.isEmpty || styleChanges > 0 || moved > 0 }
        /// Kept sentences whose style tag changed.
        public var styleChanges: Int
        /// Kept sentences that moved to another chapter.
        public var moved: Int
    }

    /// Reworded sentences must share at least this share of their words.
    public static let rewordSimilarity = 0.5

    public static func apply(_ parsed: StyleProfileService.ParsedScript, to old: [PhraseClip]) -> Result {
        var fresh = StyleProfileService.makeClips(from: parsed)
        let oldKeys = old.map { key($0.transcriptText) }
        let newKeys = parsed.sentences.map { key($0.text) }
        let pairs = alignment(oldKeys, newKeys)

        var oldForNew = [Int?](repeating: nil, count: fresh.count)
        var reworded = Set<Int>()
        // Matched pairs, plus rewordings inside the gaps between them.
        var prev = (o: -1, n: -1)
        for pair in pairs + [(old.count, fresh.count)] {
            var candidates = Array((prev.o + 1)..<pair.0)
            for n in (prev.n + 1)..<pair.1 {
                if let k = candidates.firstIndex(where: { similarity(oldKeys[$0], newKeys[n]) >= rewordSimilarity }) {
                    oldForNew[n] = candidates[k]
                    reworded.insert(n)
                    candidates.removeFirst(k + 1)  // keep the order
                }
            }
            if pair.0 < old.count { oldForNew[pair.1] = pair.0 }
            prev = (pair.0, pair.1)
        }

        var styleChanges = 0, moved = 0
        for n in fresh.indices {
            guard let o = oldForNew[n] else { continue }
            let template = fresh[n]
            var clip = old[o]
            clip.index = template.index
            clip.startTime = template.startTime
            clip.endTime = template.endTime
            if clip.chapterIndex != template.chapterIndex || clip.chapterTitle != template.chapterTitle { moved += 1 }
            clip.chapterIndex = template.chapterIndex
            clip.chapterTitle = template.chapterTitle
            // A tag in the script wins; otherwise keep the style picked in the app (keys 1–5).
            if parsed.sentences[n].hasExplicitStyle, clip.deliveryStyle != template.deliveryStyle {
                clip.deliveryStyle = template.deliveryStyle
                styleChanges += 1
            }
            if reworded.contains(n) || clip.transcriptText != template.transcriptText {
                clip.words = template.words
                clip.transcriptText = template.transcriptText
                clip.rescoreTakes()
            }
            clip.isTranscribed = true
            fresh[n] = clip
        }
        let used = Set(oldForNew.compactMap { $0 })
        return Result(
            clips: fresh,
            unchanged: pairs.count,
            reworded: reworded.count,
            added: oldForNew.filter { $0 == nil }.count,
            removed: old.indices.filter { !used.contains($0) }.map { old[$0] },
            styleChanges: styleChanges,
            moved: moved
        )
    }

    /// Lowercased words without punctuation, so "Hello," matches "hello".
    static func key(_ text: String) -> String {
        text.lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : " " }
            .reduce(into: "") { $0.append($1) }
            .split(separator: " ").joined(separator: " ")
    }

    /// Share of words two sentences have in common (0…1).
    static func similarity(_ a: String, _ b: String) -> Double {
        let wa = a.split(separator: " "), wb = b.split(separator: " ")
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        var counts: [Substring: Int] = [:]
        for w in wa { counts[w, default: 0] += 1 }
        var common = 0
        for w in wb where (counts[w] ?? 0) > 0 { counts[w]! -= 1; common += 1 }
        return Double(common) / Double(max(wa.count, wb.count))
    }

    /// Longest run of identical sentences in order (old index, new index).
    /// Shared starts and ends are matched first, so typical edits stay cheap.
    static func alignment(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        let midA = Array(a[head..<(a.count - tail)]), midB = Array(b[head..<(b.count - tail)])
        var middle: [(Int, Int)]
        if midA.count * midB.count <= 4_000_000 {
            middle = lcs(midA, midB)
        } else {
            // Very large rewrite: match each sentence to its next unused twin in order.
            middle = []
            var positions: [String: [Int]] = [:]
            for (j, s) in midB.enumerated() { positions[s, default: []].append(j) }
            var lastJ = -1
            for (i, s) in midA.enumerated() {
                if let j = positions[s]?.first(where: { $0 > lastJ }) { middle.append((i, j)); lastJ = j }
            }
        }
        return (0..<head).map { ($0, $0) }
            + middle.map { ($0.0 + head, $0.1 + head) }
            + (0..<tail).map { (a.count - tail + $0, b.count - tail + $0) }
    }

    private static func lcs(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        let n = a.count, m = b.count
        guard n > 0, m > 0 else { return [] }
        var table = [Int32](repeating: 0, count: (n + 1) * (m + 1))
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i * (m + 1) + j] = a[i] == b[j]
                    ? table[(i + 1) * (m + 1) + j + 1] + 1
                    : max(table[(i + 1) * (m + 1) + j], table[i * (m + 1) + j + 1])
            }
        }
        var out: [(Int, Int)] = []
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] { out.append((i, j)); i += 1; j += 1 }
            else if table[(i + 1) * (m + 1) + j] >= table[i * (m + 1) + j + 1] { i += 1 }
            else { j += 1 }
        }
        return out
    }
}
