import AVFoundation
import Foundation
import Testing
@testable import StudioCore

@Suite("Automatic threshold")
struct AutoThresholdTests {
    private func tempDir(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "AutoThreshold-\(name)-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Narration over a loud background bed (−30 dB, like a music bed in a
    /// recap video): a fixed −40 dB threshold never sees a pause, so nearly
    /// every cut is forced; automatic mode should find the real pauses.
    @Test("Loud background: automatic mode cuts at real pauses, fixed −40 dB doesn't")
    func loudBackground() async throws {
        let dir = try tempDir("bed")
        let src = dir.appending(path: "bed.wav")
        let script: [SyntheticSpeech.Event] = Array(repeating: [.speech(4.0), .silence(0.7)], count: 12).flatMap { $0 }
        try SyntheticSpeech.write(script, to: src, noiseFloorDB: -30)
        let profile = try AudioSlicerService.analyzeLevels(of: src, windowDuration: 0.05)

        var fixed = SlicerSettings()
        fixed.automaticThreshold = false
        let fixedRanges = AudioSlicerService.detectPhrases(in: profile, settings: fixed)
        #expect(AudioSlicerService.forcedCutRatio(fixedRanges) > 0.5)

        let result = try await AudioSlicerService().slice(sourceURL: src, outputDirectory: dir.appending(path: "ref")).value
        #expect(result.settings.automaticThreshold)
        #expect(result.settings.silenceThresholdDB > -40)  // raised above the old fixed default
        #expect(result.clips.count == 12)
        let ranges = result.clips.map { PhraseRange(start: $0.startTime, end: $0.endTime) }
        #expect(AudioSlicerService.forcedCutRatio(ranges) == 0)
    }

    @Test("Quiet background: automatic mode keeps a cautious threshold")
    func quietBackground() async throws {
        let dir = try tempDir("quiet")
        let src = dir.appending(path: "quiet.wav")
        try SyntheticSpeech.write(SyntheticSpeech.standardScenario, to: src)
        let result = try await AudioSlicerService().slice(sourceURL: src, outputDirectory: dir.appending(path: "ref")).value
        #expect(result.settings.silenceThresholdDB <= -40)
    }

    @Test("Projects saved before automatic thresholds still open, with a fixed threshold")
    func oldSessionDecodes() throws {
        let json = #"{"silenceThresholdDB":-38,"minimumPauseDuration":0.5,"windowDuration":0.05,"targetMinPhraseDuration":2,"targetMaxPhraseDuration":10,"maximumMergeGap":2,"minimumBurstDuration":0.1,"leadPadding":0.12,"tailPadding":0.2}"#
        let s = try JSONDecoder().decode(SlicerSettings.self, from: Data(json.utf8))
        #expect(!s.automaticThreshold)
        #expect(s.silenceThresholdDB == -38 && s.minimumPauseDuration == 0.5)
        let sparse = try JSONDecoder().decode(SlicerSettings.self, from: Data("{}".utf8))
        #expect(sparse.targetMaxPhraseDuration == 10)
    }

    @Test("Clips from a compressed source are 16-bit; from a 24-bit WAV, 24-bit")
    func clipBitDepth() async throws {
        let dir = try tempDir("depth")
        let wav = dir.appending(path: "src.wav"), m4a = dir.appending(path: "src.m4a")
        try SyntheticSpeech.write([.silence(0.3), .speech(3), .silence(0.8)], to: wav)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        p.arguments = ["-f", "m4af", "-d", "aac", wav.path, m4a.path]
        try p.run(); p.waitUntilExit()
        let aacClips = try await AudioSlicerService().slice(sourceURL: m4a, outputDirectory: dir.appending(path: "a")).value.clips
        let aacFile = try AVAudioFile(forReading: try #require(aacClips.first?.referenceClipURL))
        #expect(aacFile.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 16)

        let wav24 = dir.appending(path: "src24.wav")
        let src = try AVAudioFile(forReading: wav)
        let buf = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: AVAudioFrameCount(src.length))!
        try src.read(into: buf)
        do {
            let out = try StudioAudioFormat.createWAV(at: wav24, sampleRate: src.processingFormat.sampleRate, channels: 1, bitDepth: 24)
            try out.write(from: buf)
        }
        let pcmClips = try await AudioSlicerService().slice(sourceURL: wav24, outputDirectory: dir.appending(path: "b")).value.clips
        let pcmFile = try AVAudioFile(forReading: try #require(pcmClips.first?.referenceClipURL))
        #expect(pcmFile.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 24)
    }
}
