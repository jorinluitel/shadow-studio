import AVFoundation
import Foundation

/// Reads a script line aloud with the Mac's own voices (offline), so you can
/// hear how a tricky word is said. Prefers Premium, then Enhanced, English voices.
///
/// The voice is rendered to audio first and then played by the app's own
/// engine, so it comes out of the speakers chosen in Settings and the
/// karaoke can follow it word by word.
@MainActor
public final class LineSpeaker {
    /// A rendered line: the audio and when each word starts.
    public struct SpokenLine: @unchecked Sendable {
        public var buffer: AVAudioPCMBuffer
        public var text: String
        /// Start time (seconds) and UTF-16 range of each word in `text`.
        public var words: [(time: TimeInterval, range: NSRange)]

        /// Index of the space-separated word being said at `time`.
        public func wordIndex(at time: TimeInterval) -> Int? {
            guard let current = words.last(where: { $0.time <= time }) else { return nil }
            var offset = 0
            for (i, word) in text.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
                let len = word.utf16.count
                if current.range.location < offset + len + 1 { return i }
                offset += len + 1
            }
            return nil
        }

        /// Length of the audio in seconds.
        public var duration: TimeInterval {
            buffer.format.sampleRate > 0 ? Double(buffer.frameLength) / buffer.format.sampleRate : 0
        }

        /// The space-separated words of `text` with the time the voice says
        /// each (a word ends where the next begins). Words the voice gave no
        /// marker for are spread between their neighbours.
        public var timedWords: [TimedWord] {
            let tokens = text.split(separator: " ", omittingEmptySubsequences: false)
            var starts = [TimeInterval?](repeating: nil, count: tokens.count)
            var offset = 0
            for (i, token) in tokens.enumerated() {
                let len = token.utf16.count
                if let m = words.first(where: { $0.range.location >= offset && $0.range.location < offset + max(len, 1) }) {
                    starts[i] = m.time
                }
                offset += len + 1
            }
            // Fill gaps by spreading evenly between known starts.
            var i = 0
            while i < starts.count {
                if starts[i] == nil {
                    let before = i > 0 ? starts[i - 1] ?? 0 : 0
                    var j = i
                    while j < starts.count, starts[j] == nil { j += 1 }
                    let after = j < starts.count ? starts[j]! : duration
                    let step = (after - before) / Double(j - i + 1)
                    for k in i ..< j { starts[k] = before + step * Double(k - i + 1) }
                    i = j
                } else { i += 1 }
            }
            return tokens.indices.map { i in
                let start = starts[i] ?? 0
                let end = i + 1 < tokens.count ? max(start, starts[i + 1] ?? duration) : duration
                return TimedWord(word: String(tokens[i]), startTime: start, endTime: end, confidence: 1)
            }
        }
    }

    private let synthesizer = AVSpeechSynthesizer()
    private let voice: AVSpeechSynthesisVoice?

    public init() {
        voice = Self.bestVoice()
    }

    /// Name and quality of the voice in use, e.g. "Ava (Premium)".
    public var voiceDescription: String {
        guard let voice else { return "System voice" }
        // Some voice names already say it: "Jamie (Premium)".
        if voice.name.contains("(") { return voice.name }
        return "\(voice.name) (\(Self.qualityName(voice.quality)))"
    }

    /// True when only the basic (compact) voices are installed.
    public var onlyBasicVoices: Bool { (voice?.quality ?? .default) == .default }

    public static func bestVoice() -> AVSpeechSynthesisVoice? {
        let english = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice)
        }
        func rank(_ v: AVSpeechSynthesisVoice) -> (Int, Int) {
            let q: Int = switch v.quality {
            case .premium: 3
            case .enhanced: 2
            default: 1
            }
            let lang = v.language == "en-US" ? 3 : v.language == "en-GB" ? 2 : 1
            return (q, lang)
        }
        return english.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    static func qualityName(_ q: AVSpeechSynthesisVoiceQuality) -> String {
        switch q {
        case .premium: "Premium"
        case .enhanced: "Enhanced"
        default: "Basic"
        }
    }

    /// Renders `text` to audio; `speed` scales the voice's normal rate (0.75 = slower).
    public func render(_ text: String, speed: Float = 1) async -> SpokenLine? {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                             max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * speed))
        let collector = RenderCollector()
        return await withCheckedContinuation { continuation in
            collector.onDone = { continuation.resume(returning: collector.line(text: text)) }
            synthesizer.write(utterance, toBufferCallback: { collector.add($0) }, toMarkerCallback: { collector.mark($0) })
            // Safety net if the voice never reports the end.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { collector.finish() }
        }
    }
}

/// Gathers the voice's buffers and word markers until the final empty buffer.
private final class RenderCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers: [AVAudioPCMBuffer] = []
    private var marks: [(bytes: Int, range: NSRange)] = []
    private var done = false
    var onDone: (() -> Void)?

    func add(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        if pcm.frameLength == 0 { finish(); return }
        lock.lock(); buffers.append(pcm); lock.unlock()
    }

    func mark(_ markers: [AVSpeechSynthesisMarker]) {
        lock.lock()
        defer { lock.unlock() }
        for m in markers where m.mark == .word { marks.append((m.byteSampleOffset, m.textRange)) }
    }

    func finish() {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        let callback = onDone
        lock.unlock()
        callback?()
    }

    /// One buffer with every piece, and word start times in seconds.
    func line(text: String) -> LineSpeaker.SpokenLine? {
        lock.lock()
        defer { lock.unlock() }
        guard let format = buffers.first?.format else { return nil }
        let total = buffers.reduce(0) { $0 + Int($1.frameLength) }
        guard total > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)) else { return nil }
        let channels = Int(format.channelCount)
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        for b in buffers where b.format == format {
            let start = Int(out.frameLength)
            for c in 0..<channels {
                if let src = b.floatChannelData?[c], let dst = out.floatChannelData?[c] {
                    (dst + start).update(from: src, count: Int(b.frameLength))
                } else if let src = b.int16ChannelData?[c], let dst = out.int16ChannelData?[c] {
                    (dst + start).update(from: src, count: Int(b.frameLength))
                }
            }
            out.frameLength += b.frameLength
        }
        // Marker offsets are in bytes of the voice's audio.
        let rate = format.sampleRate
        let words = marks.map { m in
            (time: min(Double(m.bytes / max(bytesPerFrame, 1)), Double(total)) / rate, range: m.range)
        }
        return LineSpeaker.SpokenLine(buffer: out, text: text, words: words)
    }
}
