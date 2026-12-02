import Foundation

/// Hands-free recording: decides from the mic level when you started
/// speaking and when you've finished (quiet for `silenceToStop`).
///
/// The room's noise floor is learned from the quietest moments, so speech
/// is "clearly above the room" rather than a fixed level.
public struct SpeechEndDetector: Sendable {
    public enum Event: Equatable, Sendable {
        case speechStarted
        /// Quiet long enough after speech: stop the take.
        case speechEnded
        /// Nothing heard for `noSpeechTimeout`: throw the take away.
        case noSpeech
        /// The take ran past `maxDuration`.
        case tooLong
    }

    public var silenceToStop: TimeInterval
    public var noSpeechTimeout: TimeInterval
    public var maxDuration: TimeInterval
    /// Speech must be this far above the room (dB) …
    public static let marginDB: Float = 12
    /// … and above this level (dBFS).
    public static let minimumSpeechDB: Float = -50
    /// Sound must last this long to count as speech (ignores clicks).
    public static let minimumSpeech: TimeInterval = 0.12
    /// The room is measured for this long before speech can be detected.
    public static let calibration: TimeInterval = 0.25

    public private(set) var heardSpeech = false
    public private(set) var noiseFloorDB: Float = -60
    private var aboveSince: TimeInterval?
    private var quietSince: TimeInterval?
    private var floorSet = false
    private var finished = false

    public init(silenceToStop: TimeInterval = 1.2, noSpeechTimeout: TimeInterval = 8, maxDuration: TimeInterval = 60) {
        self.silenceToStop = silenceToStop
        self.noSpeechTimeout = noSpeechTimeout
        self.maxDuration = maxDuration
    }

    public var speechThresholdDB: Float { max(noiseFloorDB + Self.marginDB, Self.minimumSpeechDB) }

    /// Feed one level reading (dBFS) at `time` seconds into the take.
    public mutating func process(levelDB db: Float, at time: TimeInterval) -> Event? {
        guard !finished else { return nil }
        // Noise floor: the quietest reading of the first moments, then it
        // drops at once to anything quieter and creeps up slowly while it's
        // quiet. Digital silence (mic still starting) is ignored.
        if db > -100 {
            if !floorSet { noiseFloorDB = db; floorSet = true }
            else if db < noiseFloorDB { noiseFloorDB = db }
            else if time >= Self.calibration, db < speechThresholdDB { noiseFloorDB += min(db - noiseFloorDB, 0.05) }
            noiseFloorDB = min(noiseFloorDB, -30)
        }
        // (With no usable reading yet, the floor stays at −60 dBFS.)
        guard time >= Self.calibration else {
            if time >= noSpeechTimeout { finished = true; return .noSpeech }
            return nil
        }

        let loud = db > speechThresholdDB
        let quiet = db < speechThresholdDB - 3  // hysteresis
        if loud {
            if aboveSince == nil { aboveSince = time }
            quietSince = nil
            if !heardSpeech, let since = aboveSince, time - since >= Self.minimumSpeech {
                heardSpeech = true
                return .speechStarted
            }
        } else {
            aboveSince = nil
            if quiet, heardSpeech, quietSince == nil { quietSince = time }
        }
        if heardSpeech, let q = quietSince, time - q >= silenceToStop {
            finished = true
            return .speechEnded
        }
        if !heardSpeech, time >= noSpeechTimeout {
            finished = true
            return .noSpeech
        }
        if time >= maxDuration {
            finished = true
            return heardSpeech ? .tooLong : .noSpeech
        }
        return nil
    }
}
