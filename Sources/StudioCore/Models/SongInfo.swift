import Foundation

/// What a song project knows beyond its phrases: the stems, the lyrics and
/// how you like to hear them.
///
///     <project>/stems/vocal.wav     the singer alone (phrases are cut from it)
///     <project>/stems/backing.m4a   the music without the singer (optional)
public struct SongInfo: Codable, Hashable, Sendable {
    /// The vocal stem, copied into the project.
    public var vocalURL: URL
    /// The backing track (instrumental), copied into the project.
    public var backingURL: URL?
    /// Lyrics as pasted (one sung line per row is nice but not needed).
    public var lyrics: String
    /// True once the pasted lyrics have been laid over the phrases using
    /// what the recogniser heard (before that they're spread by length).
    public var lyricsMatched: Bool
    /// Transpose, in semitones (−6…+6): what you hear and what you're
    /// scored against move together.
    public var keyShift: Int
    /// Level of the original singer while you record (0…1). Quiet by default.
    public var guideLevel: Float
    /// Level of the backing, while recording and in the mix (0…1).
    public var backingLevel: Float
    /// Level of the original singer when you play a phrase (R).
    public var referenceLevel: Float

    public init(
        vocalURL: URL, backingURL: URL? = nil, lyrics: String = "", lyricsMatched: Bool = false,
        keyShift: Int = 0, guideLevel: Float = 0.25, backingLevel: Float = 0.8, referenceLevel: Float = 1
    ) {
        self.vocalURL = vocalURL
        self.backingURL = backingURL
        self.lyrics = lyrics
        self.lyricsMatched = lyricsMatched
        self.keyShift = keyShift
        self.guideLevel = guideLevel
        self.backingLevel = backingLevel
        self.referenceLevel = referenceLevel
    }

    private enum CodingKeys: String, CodingKey {
        case vocalURL, backingURL, lyrics, lyricsMatched, keyShift, guideLevel, backingLevel, referenceLevel
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SongInfo(vocalURL: try c.decode(URL.self, forKey: .vocalURL))
        vocalURL = d.vocalURL
        backingURL = try c.decodeIfPresent(URL.self, forKey: .backingURL)
        lyrics = try c.decodeIfPresent(String.self, forKey: .lyrics) ?? ""
        lyricsMatched = try c.decodeIfPresent(Bool.self, forKey: .lyricsMatched) ?? false
        keyShift = try c.decodeIfPresent(Int.self, forKey: .keyShift) ?? 0
        guideLevel = try c.decodeIfPresent(Float.self, forKey: .guideLevel) ?? d.guideLevel
        backingLevel = try c.decodeIfPresent(Float.self, forKey: .backingLevel) ?? d.backingLevel
        referenceLevel = try c.decodeIfPresent(Float.self, forKey: .referenceLevel) ?? d.referenceLevel
    }

    public static let keyShiftRange = -6 ... 6

    /// Lyrics as words, section labels like "[Chorus]" left out.
    public var lyricWords: [String] { LyricsAligner.words(in: lyrics) }

    /// Phrase-cutting settings tuned for singing: shorter breaths end a
    /// phrase, and phrases run a little longer than spoken ones.
    public static var slicerSettings: SlicerSettings {
        var s = SlicerSettings(silenceThresholdDB: -40, minimumPauseDuration: 0.35, targetMinPhraseDuration: 2.5, targetMaxPhraseDuration: 10)
        s.maximumMergeGap = 1.2
        s.leadPadding = 0.15
        s.tailPadding = 0.35
        return s
    }
}

/// How a sung take went.
public struct SingingEvaluation: Codable, Hashable, Sendable {
    /// Share of the singer's notes you hit (0…100), within a quarter tone
    /// for full credit. Octave doesn't matter.
    public var pitchAccuracy: Double
    /// Typical distance from the right note, in cents (100 = a semitone).
    public var averageCentsOff: Double?
    /// Your usual leaning: + sharp, − flat (cents).
    public var centsBias: Double?
    /// How far your phrase sat from the singer's, seconds: + late, − early.
    public var timingOffset: TimeInterval?
    /// Share of the singer's sung time where you were singing too (0…100).
    public var coverage: Double
    /// The key shift the take was scored against.
    public var keyShift: Int

    public init(pitchAccuracy: Double, averageCentsOff: Double?, centsBias: Double?, timingOffset: TimeInterval?, coverage: Double, keyShift: Int) {
        self.pitchAccuracy = pitchAccuracy
        self.averageCentsOff = averageCentsOff
        self.centsBias = centsBias
        self.timingOffset = timingOffset
        self.coverage = coverage
        self.keyShift = keyShift
    }

    /// Timing out of 100: full marks within 60 ms, none past 400 ms.
    public var timingScore: Double {
        guard let t = timingOffset else { return 0 }
        let a = abs(t)
        return a <= 0.06 ? 100 : max(0, 100 * (1 - (a - 0.06) / 0.34))
    }

    /// One number for the phrase list: mostly pitch, partly timing, held
    /// back when you only sang part of it.
    public var overall: Double {
        let base = 0.75 * pitchAccuracy + 0.25 * timingScore
        return base * min(1, coverage / 80)
    }
}
