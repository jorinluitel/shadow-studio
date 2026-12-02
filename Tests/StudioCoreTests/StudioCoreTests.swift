import AVFoundation
import Foundation
import Testing
@testable import StudioCore

private func tempDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "StudioCoreTests-\(name)-\(UUID().uuidString.prefix(6))")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Checks the slicer result for `SyntheticSpeech.standardScenario`.
private func expectStandardPhrases(_ clips: [PhraseClip], settings: SlicerSettings = .init()) {
    let e = SyntheticSpeech.standardExpected
    #expect(clips.count == 5)
    guard clips.count == 5 else { return }
    let tolStart = 0.1 + settings.leadPadding
    let tolEnd = 0.15 + settings.tailPadding
    func near(_ a: Double, _ b: Double, _ tol: Double) -> Bool { abs(a - b) <= tol }
    // A
    #expect(near(clips[0].startTime, e[0].start, tolStart) && near(clips[0].endTime, e[0].end, tolEnd))
    // B + C merged (B joins the closer neighbour)
    #expect(near(clips[1].startTime, e[1].start, tolStart) && near(clips[1].endTime, e[1].end, tolEnd))
    // D split into two pieces that meet exactly
    #expect(near(clips[2].startTime, e[2].start, tolStart) && near(clips[3].endTime, e[2].end, tolEnd))
    #expect(abs(clips[2].endTime - clips[3].startTime) < 1e-6)
    #expect(clips[2].duration <= 10.4 && clips[3].duration <= 10.4)
    // E + F bridged across a 0.3 s gap
    #expect(near(clips[4].startTime, e[3].start, tolStart) && near(clips[4].endTime, e[3].end, tolEnd))
    for (a, b) in zip(clips, clips.dropFirst()) { #expect(a.endTime <= b.startTime + 1e-9) }
    #expect(clips.map(\.index) == Array(0..<5))
}

@Suite("AudioSlicerService")
struct SlicerTests {
    @Test("Mono 44.1 kHz WAV is cut at the right pauses")
    func monoWav() async throws {
        let dir = try tempDir("mono")
        let src = dir.appending(path: "src.wav")
        try SyntheticSpeech.write(SyntheticSpeech.standardScenario, to: src)
        let clips = try await AudioSlicerService().slice(sourceURL: src, outputDirectory: dir.appending(path: "ref")).value.clips
        expectStandardPhrases(clips)
        for c in clips {
            let url = try #require(c.referenceClipURL)
            let d = try #require(StudioAudioFormat.duration(of: url))
            #expect(abs(d - c.duration) < 0.01)
        }
    }

    @Test("Stereo 48 kHz WAV keeps its format in the clips")
    func stereo48k() async throws {
        let dir = try tempDir("stereo")
        let src = dir.appending(path: "src.wav")
        try SyntheticSpeech.write(SyntheticSpeech.standardScenario, to: src, sampleRate: 48_000, channels: 2)
        let clips = try await AudioSlicerService().slice(sourceURL: src, outputDirectory: dir.appending(path: "ref")).value.clips
        expectStandardPhrases(clips)
        let first = try AVAudioFile(forReading: try #require(clips.first?.referenceClipURL))
        #expect(first.processingFormat.sampleRate == 48_000)
        #expect(first.processingFormat.channelCount == 2)
    }

    @Test("Compressed AAC (.m4a) imports and slices")
    func aacM4A() async throws {
        let dir = try tempDir("aac")
        let wav = dir.appending(path: "src.wav")
        let m4a = dir.appending(path: "src.m4a")
        try SyntheticSpeech.write(SyntheticSpeech.standardScenario, to: wav)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        p.arguments = ["-f", "m4af", "-d", "aac", "-b", "128000", wav.path, m4a.path]
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        let clips = try await AudioSlicerService().slice(sourceURL: m4a, outputDirectory: dir.appending(path: "ref")).value.clips
        expectStandardPhrases(clips)
    }

    @Test("Silence-only file reports no speech")
    func silenceOnly() async throws {
        let dir = try tempDir("silent")
        let src = dir.appending(path: "src.wav")
        try SyntheticSpeech.write([.silence(5)], to: src)
        await #expect(throws: StudioAudioError.self) {
            _ = try await AudioSlicerService().slice(sourceURL: src, outputDirectory: dir).value
        }
    }

    @Test("Progress is reported and reaches 1")
    func progress() async throws {
        let dir = try tempDir("progress")
        let src = dir.appending(path: "src.wav")
        try SyntheticSpeech.write(SyntheticSpeech.standardScenario, to: src)
        let job = AudioSlicerService().slice(sourceURL: src, outputDirectory: dir.appending(path: "ref"))
        var values: [Double] = []
        for await v in job.progress { values.append(v) }
        _ = try await job.value
        #expect(values.last == 1)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test("Phrase detection on a hand-made level profile")
    func pureDetection() {
        // 0.05 s windows: 1 s silence, 3 s speech, 0.3 s dip, 2 s speech, 1 s silence.
        var db = [Float](repeating: -70, count: 20)
        db += [Float](repeating: -20, count: 60)
        db += [Float](repeating: -70, count: 6)
        db += [Float](repeating: -20, count: 40)
        db += [Float](repeating: -70, count: 20)
        let profile = LevelProfile(levelsDB: db, windowDuration: 0.05, totalDuration: Double(db.count) * 0.05, sampleRate: 48_000, channelCount: 1)
        let ranges = AudioSlicerService.detectPhrases(in: profile, settings: .init())
        #expect(ranges.count == 1)  // the 0.3 s dip is shorter than the 0.45 s pause
        #expect(abs(ranges[0].start - (1.0 - 0.12)) < 1e-6)
        #expect(abs(ranges[0].end - (6.3 + 0.2)) < 1e-6)
    }
}

@Suite("AudioExportService")
struct ExportTests {
    @Test("Takes are stitched in order with pauses, converted to 48 kHz mono")
    func stitch() async throws {
        let dir = try tempDir("export")
        let t1 = dir.appending(path: "t1.wav"), t2 = dir.appending(path: "t2.wav")
        try SyntheticSpeech.write([.speech(2.0)], to: t1, sampleRate: 44_100, channels: 2)
        try SyntheticSpeech.write([.speech(3.0)], to: t2, sampleRate: 48_000, channels: 1)
        let clips = [
            PhraseClip(index: 1, startTime: 3, endTime: 6, userTakes: [t2], selectedTakeIndex: 0),
            PhraseClip(index: 0, startTime: 0, endTime: 2, userTakes: [t1], selectedTakeIndex: 0),
            PhraseClip(index: 2, startTime: 6, endTime: 8),  // unrecorded
        ]
        var options = AudioExportService.Options()
        options.pauseDuration = 0.35
        options.headTailSilence = 0.5

        let out = dir.appending(path: "master.wav")
        let summary = try await AudioExportService().exportMaster(clips: clips, to: out, options: options).value
        #expect(summary.phrasesIncluded == 2 && summary.phrasesMissing == 1)
        let file = try AVAudioFile(forReading: out)
        #expect(file.fileFormat.sampleRate == 48_000)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 24)
        let expected = 0.5 + 2.0 + 0.35 + 3.0 + 0.5
        #expect(abs(Double(file.length) / 48_000 - expected) < 0.01)
        #expect(!FileManager.default.fileExists(atPath: out.deletingPathExtension().appendingPathExtension("partial.wav").path))

        // Silence mode keeps the missing phrase's slot.
        options.missingTakeBehavior = .silence
        let summary2 = try await AudioExportService().exportMaster(clips: clips, to: out, options: options).value
        #expect(abs(summary2.duration - (expected + 0.35 + 2.0)) < 0.01)
    }

    @Test("Nothing recorded → error")
    func empty() async throws {
        let dir = try tempDir("empty")
        await #expect(throws: StudioAudioError.self) {
            _ = try await AudioExportService().exportMaster(
                clips: [PhraseClip(index: 0, startTime: 0, endTime: 2)], to: dir.appending(path: "m.wav")
            ).value
        }
    }
}

@Suite("ProjectSession")
struct SessionTests {
    @Test("Saves, loads and re-points URLs when the folder moves")
    func roundTripAndRelocate() throws {
        let root = try tempDir("session")
        let a = root.appending(path: "A")
        var s = ProjectSession(name: "Test", sourceAudioURL: URL(fileURLWithPath: "/tmp/source.wav"), outputDirectoryURL: a)
        try s.createDirectories()
        s.clips = [PhraseClip(
            index: 0, startTime: 0, endTime: 2,
            referenceClipURL: s.referenceDirectory.appending(path: "phrase_0001.wav"),
            userTakes: [s.takesDirectory.appending(path: "phrase_0001_take01.wav")],
            selectedTakeIndex: 0, isCompleted: true
        )]
        try s.save()

        let loaded = try ProjectSession.load(from: a)
        #expect(loaded.clips == s.clips)
        #expect(loaded.name == "Test")

        let b = root.appending(path: "B")
        try FileManager.default.moveItem(at: a, to: b)
        let moved = try ProjectSession.load(from: b)
        #expect(moved.outputDirectoryURL.path == b.standardizedFileURL.path)
        #expect(moved.clips[0].userTakes[0].path.hasPrefix(b.standardizedFileURL.path))
        #expect(moved.clips[0].referenceClipURL!.path.hasPrefix(b.standardizedFileURL.path))
        #expect(moved.sourceAudioURL.path == "/tmp/source.wav")
    }

    @Test("Take selection stays valid")
    func normalize() {
        var c = PhraseClip(index: 0, startTime: 0, endTime: 1, userTakes: [URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")], selectedTakeIndex: 5)
        c.normalizeTakeSelection()
        #expect(c.selectedTakeIndex == 1 && c.isCompleted)
        c.userTakes = []
        c.normalizeTakeSelection()
        #expect(c.selectedTakeIndex == nil && !c.isCompleted)
    }
}
