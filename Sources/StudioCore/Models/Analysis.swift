import Foundation

/// One recognised word with its timing inside a phrase clip.
public struct TimedWord: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var word: String
    /// Seconds from the start of the phrase clip.
    public var startTime: TimeInterval
    /// Seconds from the start of the phrase clip.
    public var endTime: TimeInterval
    /// Recogniser confidence, 0…1.
    public var confidence: Float

    public init(id: UUID = UUID(), word: String, startTime: TimeInterval, endTime: TimeInterval, confidence: Float) {
        self.id = id
        self.word = word
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
    }
}

/// One pitch estimate. `frequencyHz == 0` means unvoiced (no pitch).
public struct PitchPoint: Codable, Hashable, Sendable {
    /// Seconds from the start of the clip or take.
    public var time: TimeInterval
    public var frequencyHz: Float
    /// 0…1 — how periodic the frame was (1 − YIN aperiodicity).
    public var confidence: Float

    public init(time: TimeInterval, frequencyHz: Float, confidence: Float) {
        self.time = time
        self.frequencyHz = frequencyHz
        self.confidence = confidence
    }

    public var isVoiced: Bool { frequencyHz > 0 }
}

/// How well one expected word was spoken in a take.
public enum WordMatchStatus: String, Codable, Hashable, Sendable {
    case matched, close, missed
}

/// The result of checking one take against the phrase's script.
public struct WordScore: Codable, Hashable, Sendable {
    public var status: WordMatchStatus
    /// What the recogniser heard in its place (`nil` when nothing lined up).
    public var heard: String?

    public init(status: WordMatchStatus, heard: String?) {
        self.status = status
        self.heard = heard
    }
}

public struct TakeEvaluation: Codable, Hashable, Sendable {
    /// One entry per word in the phrase script, same order.
    public var scores: [WordScore]
    /// Everything the recogniser heard in the take.
    public var heardText: String
    /// Matched = 1, close = 0.5, missed = 0, averaged over expected words (0…100).
    public var accuracy: Double
    /// The script text the take was scored against (scores go stale if it changes).
    public var scriptText: String
    /// Speaking pace: script words per minute of speech (pauses at the ends trimmed).
    public var wordsPerMinute: Double?
    /// Average loudness of the speech, dBFS RMS.
    public var loudnessDB: Double?
    /// The style the phrase was tagged with when this take was checked.
    public var style: DeliveryStyle?
    /// Where each script word was heard in the take (nil for a word that
    /// wasn't heard). Missing on takes checked before Milestone 5.
    public var wordTimings: [WordTiming?]?

    public init(scores: [WordScore], heardText: String, accuracy: Double, scriptText: String) {
        self.scores = scores
        self.heardText = heardText
        self.accuracy = accuracy
        self.scriptText = scriptText
    }

    public var statuses: [WordMatchStatus] { scores.map(\.status) }
}

/// Start and end (seconds) of a word inside a take.
public struct WordTiming: Codable, Hashable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }
}

/// How a line should be delivered. Tagged in a script as `[fast]`, `[whisper]` …
public enum DeliveryStyle: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case normal, fast, slow, whisper, dramatic

    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }
    public var tag: String { "[\(rawValue)]" }

    /// Karaoke sweep speed relative to your chosen WPM.
    public var sweepMultiplier: Double {
        switch self {
        case .normal: 1.0
        case .fast: 1.25
        case .slow: 0.80
        case .whisper: 0.85
        case .dramatic: 0.95
        }
    }

    /// Keys 1–5 in the practice deck.
    public var shortcutNumber: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    /// Accepts the five styles plus a few spellings people use.
    public init?(tag: String) {
        let t = tag.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        switch t {
        case "normal", "neutral": self = .normal
        case "fast", "quick", "rapid": self = .fast
        case "slow", "slowly", "calm": self = .slow
        case "whisper", "whispered", "soft", "quiet": self = .whisper
        case "dramatic", "shout", "shouted", "loud", "intense": self = .dramatic
        default: return nil
        }
    }
}
