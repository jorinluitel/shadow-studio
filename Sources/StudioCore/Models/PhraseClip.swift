import Foundation

/// One practice phrase cut from the reference audio.
public struct PhraseClip: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    /// 0-based position in the session.
    public var index: Int
    /// Start time in the source reference file (seconds).
    public var startTime: TimeInterval
    /// End time in the source reference file (seconds).
    public var endTime: TimeInterval
    /// The phrase's own `.wav` cut from the reference file.
    public var referenceClipURL: URL?
    /// Every take the user recorded for this phrase, oldest first.
    public var userTakes: [URL]
    /// Which take goes into the master export.
    public var selectedTakeIndex: Int?
    public var isCompleted: Bool

    // MARK: Milestone 2 — script, pitch and pronunciation

    /// True once the reference has been through speech recognition (even if
    /// nothing was recognised, e.g. music only).
    public var isTranscribed: Bool
    /// Recognised words of the reference phrase, timed relative to the clip.
    public var words: [TimedWord]
    /// The phrase script (the words joined, or the user's corrected text).
    public var transcriptText: String
    /// Pitch contour of the reference clip. Not saved: it takes ~0.03 s to
    /// recompute and would make session.json tens of MB on long projects.
    public var referencePitch: [PitchPoint]
    /// Pitch contour of each take, keyed by the take's file name. Not saved (see above).
    public var takePitchMap: [String: [PitchPoint]]
    /// Pronunciation check of each take, keyed by the take's file name.
    public var takeEvaluations: [String: TakeEvaluation]

    // MARK: Milestone 3 — chapters and delivery style

    /// The `#` heading this phrase sits under (nil in audio projects).
    public var chapterTitle: String?
    /// 0-based chapter number.
    public var chapterIndex: Int
    /// How the line should be delivered (`[fast]`, `[whisper]`, …).
    public var deliveryStyle: DeliveryStyle

    // MARK: Milestone 6 — singing

    /// Song time (seconds in the stems) of each take's first sample, keyed
    /// by take file name. Known for takes sung over the backing.
    public var takeSongStarts: [String: TimeInterval]
    /// Pitch-and-timing score of each sung take, keyed by take file name.
    public var singingEvaluations: [String: SingingEvaluation]

    public init(
        id: UUID = UUID(),
        index: Int,
        startTime: TimeInterval,
        endTime: TimeInterval,
        referenceClipURL: URL? = nil,
        userTakes: [URL] = [],
        selectedTakeIndex: Int? = nil,
        isCompleted: Bool = false,
        isTranscribed: Bool = false,
        words: [TimedWord] = [],
        transcriptText: String = "",
        referencePitch: [PitchPoint] = [],
        takePitchMap: [String: [PitchPoint]] = [:],
        takeEvaluations: [String: TakeEvaluation] = [:],
        chapterTitle: String? = nil,
        chapterIndex: Int = 0,
        deliveryStyle: DeliveryStyle = .normal
    ) {
        self.id = id
        self.index = index
        self.startTime = startTime
        self.endTime = endTime
        self.referenceClipURL = referenceClipURL
        self.userTakes = userTakes
        self.selectedTakeIndex = selectedTakeIndex
        self.isCompleted = isCompleted
        self.isTranscribed = isTranscribed
        self.words = words
        self.transcriptText = transcriptText
        self.referencePitch = referencePitch
        self.takePitchMap = takePitchMap
        self.takeEvaluations = takeEvaluations
        self.chapterTitle = chapterTitle
        self.chapterIndex = chapterIndex
        self.deliveryStyle = deliveryStyle
        self.takeSongStarts = [:]
        self.singingEvaluations = [:]
    }

    /// Lenient decoding so projects saved before Milestone 2 still open.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        index = try c.decode(Int.self, forKey: .index)
        startTime = try c.decode(TimeInterval.self, forKey: .startTime)
        endTime = try c.decode(TimeInterval.self, forKey: .endTime)
        referenceClipURL = try c.decodeIfPresent(URL.self, forKey: .referenceClipURL)
        userTakes = try c.decodeIfPresent([URL].self, forKey: .userTakes) ?? []
        selectedTakeIndex = try c.decodeIfPresent(Int.self, forKey: .selectedTakeIndex)
        isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        isTranscribed = try c.decodeIfPresent(Bool.self, forKey: .isTranscribed) ?? false
        words = try c.decodeIfPresent([TimedWord].self, forKey: .words) ?? []
        transcriptText = try c.decodeIfPresent(String.self, forKey: .transcriptText) ?? ""
        referencePitch = []
        takePitchMap = [:]
        takeEvaluations = try c.decodeIfPresent([String: TakeEvaluation].self, forKey: .takeEvaluations) ?? [:]
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle)
        chapterIndex = try c.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 0
        deliveryStyle = try c.decodeIfPresent(DeliveryStyle.self, forKey: .deliveryStyle) ?? .normal
        takeSongStarts = try c.decodeIfPresent([String: TimeInterval].self, forKey: .takeSongStarts) ?? [:]
        singingEvaluations = try c.decodeIfPresent([String: SingingEvaluation].self, forKey: .singingEvaluations) ?? [:]
    }

    private enum CodingKeys: String, CodingKey {
        case id, index, startTime, endTime, referenceClipURL, userTakes, selectedTakeIndex, isCompleted
        case isTranscribed, words, transcriptText, takeEvaluations
        case chapterTitle, chapterIndex, deliveryStyle
        case takeSongStarts, singingEvaluations
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(index, forKey: .index)
        try c.encode(startTime, forKey: .startTime)
        try c.encode(endTime, forKey: .endTime)
        try c.encodeIfPresent(referenceClipURL, forKey: .referenceClipURL)
        try c.encode(userTakes, forKey: .userTakes)
        try c.encodeIfPresent(selectedTakeIndex, forKey: .selectedTakeIndex)
        try c.encode(isCompleted, forKey: .isCompleted)
        try c.encode(isTranscribed, forKey: .isTranscribed)
        if !words.isEmpty { try c.encode(words, forKey: .words) }
        if !transcriptText.isEmpty { try c.encode(transcriptText, forKey: .transcriptText) }
        if !takeEvaluations.isEmpty { try c.encode(takeEvaluations, forKey: .takeEvaluations) }
        try c.encodeIfPresent(chapterTitle, forKey: .chapterTitle)
        if chapterIndex != 0 { try c.encode(chapterIndex, forKey: .chapterIndex) }
        if deliveryStyle != .normal { try c.encode(deliveryStyle, forKey: .deliveryStyle) }
        if !takeSongStarts.isEmpty { try c.encode(takeSongStarts, forKey: .takeSongStarts) }
        if !singingEvaluations.isEmpty { try c.encode(singingEvaluations, forKey: .singingEvaluations) }
    }

    /// Word statuses per take (file name → one status per script word).
    public var takeWordScores: [String: [WordMatchStatus]] {
        takeEvaluations.mapValues(\.statuses)
    }

    public var hasScript: Bool { !words.isEmpty }

    /// The pronunciation check for a take, if it was made against the script as it is now.
    public func evaluation(forTake url: URL) -> TakeEvaluation? {
        guard let e = takeEvaluations[url.lastPathComponent], e.scores.count == words.count, !words.isEmpty else { return nil }
        return e
    }

    /// How the phrase stands, judged by the take chosen for export.
    public var status: PhraseStatus {
        guard let take = selectedTakeURL else { return .notRecorded }
        if let sung = singingEvaluations[take.lastPathComponent] { return PhraseStatus(singing: sung.overall) }
        guard hasScript else { return .recorded }
        guard let e = evaluation(forTake: take) else { return .recorded }
        return PhraseStatus(accuracy: e.accuracy)
    }

    /// Replaces the script with corrected text, keeping the timing.
    ///
    /// Words are spread over the old script's time span in proportion to
    /// their length, so the karaoke sweep still follows the speaker. Words
    /// that didn't change keep their exact timing when the word count stays
    /// the same.
    public mutating func applyEditedTranscript(_ text: String) {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        transcriptText = tokens.joined(separator: " ")
        guard !tokens.isEmpty else { words = []; return }
        if tokens.count == words.count {
            for i in words.indices { words[i].word = tokens[i] }
            return
        }
        let start = words.first?.startTime ?? 0
        let end = words.last?.endTime ?? duration
        let span = max(0.01, end - start)
        let weights = tokens.map { Double(max(1, $0.count)) }
        let total = weights.reduce(0, +)
        var t = start
        words = zip(tokens, weights).map { token, w in
            let d = span * w / total
            defer { t += d }
            return TimedWord(word: token, startTime: t, endTime: t + d, confidence: 1)
        }
    }

    public var duration: TimeInterval { max(0, endTime - startTime) }

    /// Scores every take again against the current script, from what the
    /// recogniser heard (no audio is re-read). Pace is rescaled to the new
    /// word count; loudness and style are kept.
    public mutating func rescoreTakes() {
        let script = words.map(\.word)
        for (name, old) in takeEvaluations {
            let heard = old.heardText.split(whereSeparator: \.isWhitespace).map(String.init)
            var fresh = PronunciationEvaluator.evaluate(expected: script, heard: heard, scriptText: transcriptText)
            if let wpm = old.wordsPerMinute, !old.scores.isEmpty {
                fresh.wordsPerMinute = wpm * Double(script.count) / Double(old.scores.count)
            }
            fresh.loudnessDB = old.loudnessDB
            fresh.style = old.style
            takeEvaluations[name] = fresh
        }
    }

    /// The take chosen for export, if any.
    public var selectedTakeURL: URL? {
        guard let i = selectedTakeIndex, userTakes.indices.contains(i) else { return nil }
        return userTakes[i]
    }

    /// Keeps `selectedTakeIndex` and `isCompleted` consistent with `userTakes`.
    public mutating func normalizeTakeSelection() {
        if let i = selectedTakeIndex, !userTakes.indices.contains(i) {
            selectedTakeIndex = userTakes.isEmpty ? nil : userTakes.count - 1
        }
        if selectedTakeIndex == nil, !userTakes.isEmpty {
            selectedTakeIndex = userTakes.count - 1
        }
        isCompleted = selectedTakeURL != nil
    }
}

/// Where a phrase stands in practice.
public enum PhraseStatus: Sendable, Hashable {
    case notRecorded
    /// Recorded but not scored yet (no script, or still checking).
    case recorded
    /// 85% or more of the words clear.
    case good
    /// 60–85%: worth a listen.
    case check
    /// Under 60% (or nothing heard): record it again.
    case retake

    public static let goodThreshold = 85.0
    public static let checkThreshold = 60.0

    public init(accuracy: Double) {
        self = accuracy >= Self.goodThreshold ? .good : accuracy >= Self.checkThreshold ? .check : .retake
    }

    /// Singing is judged a little more gently: 75+ good, 50–75 worth a listen.
    public static let singingGoodThreshold = 75.0
    public static let singingCheckThreshold = 50.0

    public init(singing score: Double) {
        self = score >= Self.singingGoodThreshold ? .good : score >= Self.singingCheckThreshold ? .check : .retake
    }

    public var needsWork: Bool { self == .check || self == .retake }
}
