import Foundation

/// Silence-detection settings for cutting the reference into phrases.
public struct SlicerSettings: Codable, Hashable, Sendable {
    /// Choose the threshold per recording from its background level
    /// (see `AudioSlicerService.automaticThreshold`). When on,
    /// `silenceThresholdDB` is overwritten with the chosen value.
    public var automaticThreshold: Bool = true
    /// Windows quieter than this (dBFS RMS) count as silence.
    public var silenceThresholdDB: Float = -40
    /// A silence at least this long ends a phrase (seconds).
    public var minimumPauseDuration: TimeInterval = 0.45
    /// RMS analysis window (seconds).
    public var windowDuration: TimeInterval = 0.05
    /// Phrases shorter than this are merged with a neighbour when possible.
    public var targetMinPhraseDuration: TimeInterval = 2
    /// Phrases longer than this are split at their quietest point.
    public var targetMaxPhraseDuration: TimeInterval = 10
    /// Never merge two phrases across a pause longer than this (seconds).
    public var maximumMergeGap: TimeInterval = 2
    /// Sound bursts shorter than this are treated as clicks and ignored.
    public var minimumBurstDuration: TimeInterval = 0.1
    /// Extra audio kept before each phrase so the first consonant isn't cut.
    public var leadPadding: TimeInterval = 0.12
    /// Extra audio kept after each phrase so the tail/breath isn't cut.
    public var tailPadding: TimeInterval = 0.2

    public init() {}

    // Decodes leniently so projects saved by older versions (missing newer
    // keys) still open; anything absent keeps its default.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SlicerSettings()
        // Projects made before automatic thresholds used a fixed value.
        automaticThreshold = try c.decodeIfPresent(Bool.self, forKey: .automaticThreshold) ?? false
        silenceThresholdDB = try c.decodeIfPresent(Float.self, forKey: .silenceThresholdDB) ?? d.silenceThresholdDB
        minimumPauseDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .minimumPauseDuration) ?? d.minimumPauseDuration
        windowDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .windowDuration) ?? d.windowDuration
        targetMinPhraseDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .targetMinPhraseDuration) ?? d.targetMinPhraseDuration
        targetMaxPhraseDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .targetMaxPhraseDuration) ?? d.targetMaxPhraseDuration
        maximumMergeGap = try c.decodeIfPresent(TimeInterval.self, forKey: .maximumMergeGap) ?? d.maximumMergeGap
        minimumBurstDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .minimumBurstDuration) ?? d.minimumBurstDuration
        leadPadding = try c.decodeIfPresent(TimeInterval.self, forKey: .leadPadding) ?? d.leadPadding
        tailPadding = try c.decodeIfPresent(TimeInterval.self, forKey: .tailPadding) ?? d.tailPadding
    }

    public init(
        silenceThresholdDB: Float = -40,
        minimumPauseDuration: TimeInterval = 0.45,
        targetMinPhraseDuration: TimeInterval = 2,
        targetMaxPhraseDuration: TimeInterval = 10
    ) {
        self.silenceThresholdDB = silenceThresholdDB
        self.minimumPauseDuration = minimumPauseDuration
        self.targetMinPhraseDuration = targetMinPhraseDuration
        self.targetMaxPhraseDuration = targetMaxPhraseDuration
    }
}
