import Foundation
import WhisperKit

/// On-device speech recognition with word timestamps (WhisperKit, Core ML).
///
/// The model downloads once into Application Support ▸ Shadow Studio ▸ Models
/// and loads from there on every later run, with no network access.
public actor TranscriptionService {
    public static let shared = TranscriptionService()

    public enum ModelState: Sendable, Equatable {
        case notDownloaded
        case downloading(Double)
        case loading
        case ready
        case failed(String)
    }

    /// The English Whisper model. `base.en` is ~140 MB; `small.en` (~480 MB)
    /// is more accurate but about 3× slower.
    public let variant: String
    public let modelsRoot: URL

    private var kit: KitBox?
    private var loadTask: Task<KitBox, Error>?

    public init(variant: String = "openai_whisper-base.en", modelsRoot: URL = TranscriptionService.defaultModelsRoot) {
        self.variant = variant
        self.modelsRoot = modelsRoot
    }

    public static var defaultModelsRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Shadow Studio/Models", directoryHint: .isDirectory)
    }

    /// Where the hub layout puts the model files.
    public var modelFolder: URL {
        modelsRoot.appending(path: "models/argmaxinc/whisperkit-coreml/\(variant)", directoryHint: .isDirectory)
    }

    /// True when the model files and tokenizer are already on disk.
    public nonisolated var isModelDownloaded: Bool {
        let fm = FileManager.default
        let folder = modelsRoot.appending(path: "models/argmaxinc/whisperkit-coreml/\(variant)")
        let required = ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc", "config.json"]
        guard required.allSatisfy({ fm.fileExists(atPath: folder.appending(path: $0).path) }) else { return false }
        return Self.tokenizerFolder(in: modelsRoot, variant: variant).map {
            fm.fileExists(atPath: $0.appending(path: "tokenizer.json").path)
        } ?? false
    }

    /// The tokenizer WhisperKit fetches on first load (hub layout under `modelsRoot`).
    static func tokenizerFolder(in root: URL, variant: String) -> URL? {
        let name = variant.replacingOccurrences(of: "openai_", with: "")  // whisper-base.en
        return root.appending(path: "models/openai/\(name)", directoryHint: .isDirectory)
    }

    /// Downloads (first run only) and loads the model. Safe to call repeatedly.
    public func prepare(progress: @escaping @Sendable (ModelState) -> Void = { _ in }) async throws {
        if kit != nil { progress(.ready); return }
        if let loadTask {
            kit = try await loadTask.value
            progress(.ready)
            return
        }
        let variant = variant, root = modelsRoot, folder = modelFolder
        let downloaded = isModelDownloaded
        let task = Task<KitBox, Error> {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var modelURL = folder
            if !downloaded {
                progress(.downloading(0))
                modelURL = try await WhisperKit.download(variant: variant, downloadBase: root) { p in
                    // Leave the last 5% for the tokenizer and first load.
                    progress(.downloading(min(0.95, p.fractionCompleted * 0.95)))
                }
            }
            progress(.loading)
            let config = WhisperKitConfig(
                model: variant,
                downloadBase: root,
                modelFolder: modelURL.path,
                tokenizerFolder: root,
                verbose: false,
                logLevel: .error,
                prewarm: true,
                load: true,
                download: false
            )
            return KitBox(try await WhisperKit(config))
        }
        loadTask = task
        do {
            kit = try await task.value
            loadTask = nil
            progress(.ready)
        } catch {
            loadTask = nil
            progress(.failed(error.localizedDescription))
            throw error
        }
    }

    public struct Transcript: Sendable, Hashable {
        public var words: [TimedWord]
        public var text: String
    }

    // One recognition at a time; urgent requests (a take just recorded) go
    // ahead of background script generation.
    private var busy = false
    private var urgentWaiters: [CheckedContinuation<Void, Never>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire(urgent: Bool) async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { c in
            if urgent { urgentWaiters.append(c) } else { waiters.append(c) }
        }
    }

    private func release() {
        if !urgentWaiters.isEmpty { urgentWaiters.removeFirst().resume() }
        else if !waiters.isEmpty { waiters.removeFirst().resume() }
        else { busy = false }
    }

    /// Transcribes 16 kHz mono samples. Word times are relative to the start of `samples`.
    public func transcribe(samples: [Float], urgent: Bool = false) async throws -> Transcript {
        try await prepare()
        await acquire(urgent: urgent)
        defer { release() }
        try Task.checkCancellation()
        guard let kit else { throw StudioAudioError.formatConversionFailed("speech model not loaded") }
        guard samples.count > 1_600 else { return Transcript(words: [], text: "") }
        var options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: "en",
            temperature: 0,
            usePrefillPrompt: true,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: true
        )
        options.chunkingStrategy = nil
        let results = try await kit.kit.transcribe(audioArray: samples, decodeOptions: options)
        return Self.transcript(from: results, duration: Double(samples.count) / 16_000)
    }

    /// Transcribes an audio file of any format.
    public func transcribe(url: URL, urgent: Bool = false) async throws -> Transcript {
        let samples = try await Task.detached(priority: .userInitiated) { try AudioSampleLoader.mono16k(url) }.value
        return try await transcribe(samples: samples, urgent: urgent)
    }

    static func transcript(from results: [TranscriptionResult], duration: TimeInterval) -> Transcript {
        var words: [TimedWord] = []
        var text: [String] = []
        for result in results {
            for segment in result.segments {
                // Whole-segment tags like "[BLANK_AUDIO]" come back split into word pieces.
                if Self.isNonSpeechTag(segment.text.trimmingCharacters(in: .whitespacesAndNewlines)) { continue }
                if let timings = segment.words, !timings.isEmpty {
                    for w in timings {
                        let token = w.word.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !token.isEmpty, !Self.isNonSpeechTag(token) else { continue }
                        let start = max(0, min(duration, TimeInterval(w.start)))
                        let end = max(start, min(duration, TimeInterval(w.end)))
                        words.append(TimedWord(word: token, startTime: start, endTime: end, confidence: w.probability))
                    }
                } else {
                    let t = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty, !Self.isNonSpeechTag(t) { text.append(t) }
                }
            }
        }
        let joined = words.isEmpty ? text.joined(separator: " ") : words.map(\.word).joined(separator: " ")
        return Transcript(words: Self.mergeFragments(words), text: joined)
    }

    /// Whisper sometimes splits a word into pieces without a leading space
    /// ("don" + "'t"); glue punctuation-only and apostrophe pieces back on.
    static func mergeFragments(_ words: [TimedWord]) -> [TimedWord] {
        var out: [TimedWord] = []
        for w in words {
            if let last = out.last,
               w.word.first.map({ $0 == "'" || $0 == "’" || ($0.isPunctuation && w.word.allSatisfy(\.isPunctuation)) }) == true {
                out[out.count - 1].word = last.word + w.word
                out[out.count - 1].endTime = max(last.endTime, w.endTime)
                out[out.count - 1].confidence = min(last.confidence, w.confidence)
            } else {
                out.append(w)
            }
        }
        return out
    }

    /// "[MUSIC]", "(laughs)", "♪" and similar.
    static func isNonSpeechTag(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("["), t.hasSuffix("]") { return true }
        if t.contains("[") || t.contains("]") || t.contains("_AUDIO") { return true }
        if t.hasPrefix("("), t.hasSuffix(")") { return true }
        if t.allSatisfy({ $0 == "♪" || $0 == "♫" || $0.isWhitespace }) { return true }
        return false
    }
}

/// WhisperKit isn't marked Sendable; the actor above is its only owner and
/// calls it one request at a time.
private struct KitBox: @unchecked Sendable {
    let kit: WhisperKit
    init(_ kit: WhisperKit) { self.kit = kit }
}
