import AVFoundation
import Accelerate
import Foundation

/// A long-running job that reports 0…1 progress and returns a value.
public struct ProgressJob<Value: Sendable>: Sendable {
    public let progress: AsyncStream<Double>
    public let task: Task<Value, any Error>

    public var value: Value {
        get async throws { try await task.value }
    }

    public func cancel() { task.cancel() }

    /// Runs `work` off the main actor, handing it a progress callback.
    static func run(
        priority: TaskPriority = .userInitiated,
        _ work: @escaping @Sendable (_ report: @escaping @Sendable (Double) -> Void) async throws -> Value
    ) -> ProgressJob<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task.detached(priority: priority) {
            defer { continuation.finish() }
            let value = try await work { p in continuation.yield(min(max(p, 0), 1)) }
            continuation.yield(1)
            return value
        }
        return ProgressJob(progress: stream, task: task)
    }
}

public enum StudioAudioError: LocalizedError, Sendable {
    case unreadableFile(URL)
    case emptyAudio(URL)
    case noSpeechFound
    case microphonePermissionDenied
    case noInputDevice
    case formatConversionFailed(String)
    case nothingToExport

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let url): "Couldn't read audio file “\(url.lastPathComponent)”."
        case .emptyAudio(let url): "“\(url.lastPathComponent)” contains no audio."
        case .noSpeechFound: "No speech found. Try a lower silence threshold (e.g. −50 dB)."
        case .microphonePermissionDenied: "Microphone access is off. Turn it on in System Settings ▸ Privacy & Security ▸ Microphone."
        case .noInputDevice: "No microphone input was found."
        case .formatConversionFailed(let detail): "Audio format conversion failed: \(detail)"
        case .nothingToExport: "No recorded takes to export yet."
        }
    }
}

/// Formats used across the app.
public enum StudioAudioFormat {
    /// File settings for a linear PCM `.wav`.
    public static func wavSettings(sampleRate: Double, channels: AVAudioChannelCount, bitDepth: Int = 24) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: bitDepth,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }

    /// Opens a `.wav` for writing; callers write Float32 non-interleaved buffers.
    public static func createWAV(at url: URL, sampleRate: Double, channels: AVAudioChannelCount, bitDepth: Int = 24) throws -> AVAudioFile {
        try? FileManager.default.removeItem(at: url)
        return try AVAudioFile(
            forWriting: url,
            settings: wavSettings(sampleRate: sampleRate, channels: channels, bitDepth: bitDepth),
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
    }

    /// Mono 48 kHz Float32 processing format (recording + export).
    public static let studioMono48k = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false
    )!

    /// Duration of an audio file in seconds, read from its header.
    public static func duration(of url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        return rate > 0 ? Double(file.length) / rate : nil
    }

    /// RMS of a buffer averaged over channels, in dBFS.
    public static func rmsDB(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return -160 }
        let n = vDSP_Length(buffer.frameLength)
        var sum: Float = 0
        let channels = Int(buffer.format.channelCount)
        for c in 0..<channels {
            var ms: Float = 0
            vDSP_measqv(data[c], 1, &ms, n)
            sum += ms
        }
        let meanSquare = sum / Float(max(channels, 1))
        return 10 * log10(max(meanSquare, 1e-16))
    }

    /// Converts a whole buffer to another format (sample rate / channels).
    public static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if buffer.format == format { return buffer }
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else {
            throw StudioAudioError.formatConversionFailed("\(buffer.format) → \(format)")
        }
        converter.downmix = true
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw StudioAudioError.formatConversionFailed("buffer allocation")
        }
        let feeder = OneShotFeeder(buffer)
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            feeder.next(outStatus)
        }
        if status == .error {
            throw StudioAudioError.formatConversionFailed(error?.localizedDescription ?? "unknown")
        }
        return out
    }
}

/// Hands a single buffer to an AVAudioConverter, then reports end of stream
/// (or "no data now" for streaming use).
final class OneShotFeeder: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    private let endOfStream: Bool

    init(_ buffer: AVAudioPCMBuffer, endOfStream: Bool = true) {
        self.buffer = buffer
        self.endOfStream = endOfStream
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if let b = buffer {
            buffer = nil
            status.pointee = .haveData
            return b
        }
        status.pointee = endOfStream ? .endOfStream : .noDataNow
        return nil
    }
}

/// Peak envelope for the static waveform previews.
public enum WaveformSampler {
    /// Reads `url` in chunks and returns `bucketCount` peak values in 0…1.
    public static func peaks(of url: URL, bucketCount: Int = 400) async throws -> [Float] {
        try await Task.detached(priority: .utility) {
            try computePeaks(url: url, bucketCount: bucketCount)
        }.value
    }

    static func computePeaks(url: URL, bucketCount: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let total = file.length
        guard total > 0, bucketCount > 0 else { return [] }
        let format = file.processingFormat
        let chunk: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return [] }
        var peaks = [Float](repeating: 0, count: bucketCount)
        let framesPerBucket = max(Double(total) / Double(bucketCount), 1)
        var position: Int64 = 0
        while position < total {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: chunk)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            // Walk the chunk bucket by bucket.
            var offset = 0
            while offset < n {
                let absolute = position + Int64(offset)
                let bucket = min(Int(Double(absolute) / framesPerBucket), bucketCount - 1)
                let bucketEnd = Int64((Double(bucket + 1) * framesPerBucket).rounded(.up))
                let len = max(1, min(n - offset, Int(bucketEnd - absolute)))
                var peak: Float = 0
                for c in 0..<Int(format.channelCount) {
                    var m: Float = 0
                    vDSP_maxmgv(data[c] + offset, 1, &m, vDSP_Length(len))
                    peak = max(peak, m)
                }
                peaks[bucket] = max(peaks[bucket], min(peak, 1))
                offset += len
            }
            position += Int64(n)
        }
        return peaks
    }
}
