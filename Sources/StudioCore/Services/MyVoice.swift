import AVFoundation
import Accelerate
import Foundation

/// "Reference in my voice": the reference phrase re-voiced in your voice,
/// keeping its words, timing and melody (Milestone 7).
///
/// Your voice comes from your own best takes in the project, joined into one
/// short sample. Converted phrases are kept in the project's `myvoice/`
/// folder, named for the sample they were made from, so they're made once and
/// remade only when the sample changes.
public enum MyVoice {
    /// Seconds of your voice needed before conversion can start.
    public static let minimumSeconds: TimeInterval = 8
    /// Longest sample made. Enough for the converter to copy a voice; a
    /// longer one makes every conversion slower.
    public static let maximumSeconds: TimeInterval = 12
    /// Rate the sample and the converted phrases are written at.
    public static let sampleRate: Double = 44_100

    /// How a phrase is converted.
    public enum Mode: String, Sendable {
        /// The reference's intonation is moved into your voice's range.
        case speech
        /// The melody is kept as sung (plus any key change).
        case singing

        /// Diffusion steps. 10 keeps every word and the intonation in speech
        /// (speech-recogniser and pitch-contour checks) and the melody in
        /// singing (87% within half a semitone, as good as 20 steps) at
        /// half the time.
        public var steps: Int { 10 }
    }

    /// One take offered for the sample.
    public struct Candidate: Hashable, Sendable {
        public var url: URL
        /// 0…100, nil when the take hasn't been scored.
        public var score: Double?
        public var phraseIndex: Int
    }

    /// The best take of each phrase that has one: the highest-scoring take,
    /// else the chosen take, else the newest. Best first; unscored takes
    /// after scored ones, newest phrases first among them.
    public static func candidates(from clips: [PhraseClip]) -> [Candidate] {
        var out: [Candidate] = []
        for clip in clips where !clip.userTakes.isEmpty {
            let scored = clip.userTakes.compactMap { url in score(of: url, in: clip).map { (url, $0) } }
            if let best = scored.max(by: { $0.1 < $1.1 }) {
                out.append(Candidate(url: best.0, score: best.1, phraseIndex: clip.index))
            } else if let url = clip.selectedTakeURL ?? clip.userTakes.last {
                out.append(Candidate(url: url, score: nil, phraseIndex: clip.index))
            }
        }
        return out.sorted { a, b in
            switch (a.score, b.score) {
            case let (x?, y?): return x != y ? x > y : a.phraseIndex < b.phraseIndex
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.phraseIndex > b.phraseIndex
            }
        }
    }

    /// A take's score: the singing score in songs, the words score otherwise.
    static func score(of url: URL, in clip: PhraseClip) -> Double? {
        if let sung = clip.singingEvaluations[url.lastPathComponent] { return sung.overall }
        return clip.evaluation(forTake: url)?.accuracy
    }

    /// The sample made from some takes.
    public struct Sample: Codable, Hashable, Sendable {
        /// Changes whenever the takes in it change.
        public var id: String
        public var takes: [String]
        public var seconds: TimeInterval
        public var createdAt: Date
    }

    /// Joins the takes' sound (silence at the ends trimmed, a short gap
    /// between) into one file, up to `maximumSeconds`. Nil when there's less
    /// than `minimumSeconds` of voice.
    public static func buildSample(from candidates: [Candidate], to url: URL) throws -> Sample? {
        let rate = sampleRate
        let gap = [Float](repeating: 0, count: Int(0.15 * rate))
        var joined: [Float] = []
        var used: [String] = []
        for c in candidates {
            guard Double(joined.count) / rate < maximumSeconds,
                  let (x, _) = try? TakePatcher.loadMono(c.url, sampleRate: rate) else { continue }
            let voice = TakePatcher.trimToSpeech(x, sampleRate: rate, padding: 0.05)
            guard Double(voice.count) / rate >= 0.5 else { continue }
            if !joined.isEmpty { joined += gap }
            joined += voice
            used.append(c.url.lastPathComponent)
        }
        joined = Array(joined.prefix(Int(maximumSeconds * rate)))
        let seconds = Double(joined.count) / rate
        guard seconds >= minimumSeconds else { return nil }
        // Even level: peak at -1 dBFS.
        var peak: Float = 0
        vDSP_maxmgv(joined, 1, &peak, vDSP_Length(joined.count))
        if peak > 0 {
            var g = 0.89 / peak
            vDSP_vsmul(joined, 1, &g, &joined, 1, vDSP_Length(joined.count))
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeMono(joined, sampleRate: rate, to: url)
        return Sample(id: sampleID(for: used), takes: used, seconds: seconds, createdAt: Date())
    }

    /// Where your voice comes from.
    public enum Source: String, CaseIterable, Sendable {
        /// A short recording of you reading (Settings ▸ My Voice), used by every project.
        case recorded
        /// Your best takes in each project.
        case projectTakes
    }

    /// The recording of you reading, shared by every project.
    public static var recordedStore: Store {
        Store(directory: URL.applicationSupportDirectory.appending(path: "Shadow Studio/My Voice Sample", directoryHint: .isDirectory))
    }

    /// Makes a sample from one recording of you reading: silence at the ends
    /// trimmed, up to `maximumSeconds`. Nil when there's less than
    /// `minimumSeconds` of voice. The id changes with the recording's name,
    /// so phrases made from an earlier recording are remade.
    public static func buildRecordedSample(from recording: URL, store: Store) throws -> Sample? {
        guard let sample = try buildSample(from: [Candidate(url: recording, score: nil, phraseIndex: 0)], to: store.sampleURL) else { return nil }
        try store.save(sample)
        return sample
    }

    /// Seconds of voice in a recording (silence at the ends trimmed).
    public static func voiceSeconds(in url: URL) -> Double? {
        guard let (x, _) = try? TakePatcher.loadMono(url, sampleRate: sampleRate) else { return nil }
        return Double(TakePatcher.trimToSpeech(x, sampleRate: sampleRate, padding: 0.05).count) / sampleRate
    }

    /// A short stable id for a list of take names (FNV-1a).
    public static func sampleID(for takes: [String]) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in takes.joined(separator: "|").utf8 {
            h ^= UInt64(byte)
            h = h &* 0x100_0000_01b3
        }
        return String(h, radix: 16)
    }

    /// Writes a rendered buffer (the Mac voice) as a mono WAV for the converter.
    public static func writeBuffer(_ buffer: AVAudioPCMBuffer, to url: URL) throws {
        let rate = buffer.format.sampleRate
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
            throw StudioAudioError.formatConversionFailed("line format")
        }
        let out = try StudioAudioFormat.convert(buffer, to: mono)
        guard let ch = out.floatChannelData else { throw StudioAudioError.formatConversionFailed("line buffer") }
        try writeMono(Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength))), sampleRate: rate, to: url)
    }

    static func writeMono(_ x: [Float], sampleRate rate: Double, to url: URL) throws {
        let file = try StudioAudioFormat.createWAV(at: url, sampleRate: rate, channels: 1, bitDepth: 24)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, x.count))) else {
            throw StudioAudioError.formatConversionFailed("sample buffer")
        }
        buffer.frameLength = AVAudioFrameCount(x.count)
        x.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        try file.write(from: buffer)
    }

    /// Where a project's "my voice" files live.
    public struct Store: Sendable {
        public var directory: URL
        public init(project: ProjectSession) {
            directory = project.outputDirectoryURL.appending(path: "myvoice", directoryHint: .isDirectory)
        }
        public init(directory: URL) { self.directory = directory }

        public var sampleURL: URL { directory.appending(path: "my-voice-sample.wav") }
        var manifestURL: URL { directory.appending(path: "sample.json") }

        public func loadSample() -> Sample? {
            guard let data = try? Data(contentsOf: manifestURL),
                  FileManager.default.fileExists(atPath: sampleURL.path) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode(Sample.self, from: data)
        }

        public func save(_ sample: Sample) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(sample).write(to: manifestURL, options: .atomic)
        }

        /// The converted phrase for this sample and key.
        public func convertedURL(phrase index: Int, sample: Sample, semitones: Int = 0) -> URL {
            let key = semitones == 0 ? "" : (semitones > 0 ? "_up\(semitones)" : "_down\(-semitones)")
            return directory.appending(path: String(format: "phrase_%03d_%@%@.wav", index + 1, sample.id, key))
        }

        /// A script line (the Mac voice reading it) in your voice. `key`
        /// identifies the spoken audio: the text, voice and pace.
        public func convertedURL(lineKey key: String, sample: Sample) -> URL {
            directory.appending(path: "line_\(key)_\(sample.id).wav")
        }

        /// Removes converted phrases and lines made from any other sample.
        public func removeConverted(except sample: Sample?) {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for f in files where f.lastPathComponent.hasPrefix("phrase_") || f.lastPathComponent.hasPrefix("line_") {
                if let s = sample, f.lastPathComponent.contains("_\(s.id)") { continue }
                try? FileManager.default.removeItem(at: f)
            }
        }
    }
}
