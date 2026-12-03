import AVFoundation
import Foundation
import Testing
@testable import StudioCore

private func folder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "M7-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// A tone with silence either side: `lead` s quiet, `seconds` of tone, `lead` s quiet.
private func writeTake(_ url: URL, seconds: Double, lead: Double = 0.4, rate: Double = 48_000) throws {
    let quiet = [Float](repeating: 0, count: Int(lead * rate))
    let tone = (0 ..< Int(seconds * rate)).map { 0.3 * Float(sin(2 * Double.pi * 220 * Double($0) / rate)) }
    try MyVoice.writeMono(quiet + tone + quiet, sampleRate: rate, to: url)
}

private func sungScore(_ overall: Double) -> SingingEvaluation {
    // pitch accuracy p, perfect timing and coverage: overall = 0.75p + 25.
    SingingEvaluation(pitchAccuracy: (overall - 25) / 0.75, averageCentsOff: 0, centsBias: 0, timingOffset: 0, coverage: 100, keyShift: 0)
}

@Suite("Milestone 7: my voice sample")
struct MyVoiceSampleTests {
    @Test func picksTheBestTakeOfEachPhraseBestFirst() {
        let a1 = URL(fileURLWithPath: "/t/p1_take1.wav"), a2 = URL(fileURLWithPath: "/t/p1_take2.wav")
        let b1 = URL(fileURLWithPath: "/t/p2_take1.wav")
        let c1 = URL(fileURLWithPath: "/t/p3_take1.wav"), c2 = URL(fileURLWithPath: "/t/p3_take2.wav")
        var p1 = PhraseClip(index: 0, startTime: 0, endTime: 3, userTakes: [a1, a2], selectedTakeIndex: 1)
        p1.singingEvaluations = [a1.lastPathComponent: sungScore(90), a2.lastPathComponent: sungScore(60)]
        var p2 = PhraseClip(index: 1, startTime: 3, endTime: 6, userTakes: [b1])
        p2.singingEvaluations = [b1.lastPathComponent: sungScore(95)]
        let p3 = PhraseClip(index: 2, startTime: 6, endTime: 9, userTakes: [c1, c2], selectedTakeIndex: 0)
        let empty = PhraseClip(index: 3, startTime: 9, endTime: 12)

        let picked = MyVoice.candidates(from: [p1, p2, p3, empty])
        // Scored first (95 then 90: the better take of phrase 1 even though take 2 is chosen),
        // then the unscored phrase's chosen take. Phrases without takes are skipped.
        #expect(picked.map(\.url) == [b1, a1, c1])
        #expect(abs((picked[0].score ?? 0) - 95) < 0.01)
        #expect(picked[2].score == nil)
    }

    @Test func joinsTrimmedTakesUpToTheLimit() throws {
        let dir = try folder()
        let takes = try (0 ..< 4).map { i -> MyVoice.Candidate in
            let url = dir.appending(path: "take\(i).wav")
            try writeTake(url, seconds: 9)
            return MyVoice.Candidate(url: url, score: nil, phraseIndex: i)
        }
        let out = dir.appending(path: "sample.wav")
        let sample = try #require(try MyVoice.buildSample(from: takes, to: out))
        // 9 s of tone each, silence trimmed: the second take reaches the 12 s cap.
        #expect(sample.takes == ["take0.wav", "take1.wav"])
        #expect(abs(sample.seconds - MyVoice.maximumSeconds) < 0.01)
        let file = try AVAudioFile(forReading: out)
        #expect(file.processingFormat.sampleRate == MyVoice.sampleRate)
        #expect(abs(Double(file.length) / MyVoice.sampleRate - MyVoice.maximumSeconds) < 0.01)
    }

    @Test func tooLittleVoiceMakesNoSample() throws {
        let dir = try folder()
        let url = dir.appending(path: "short.wav")
        try writeTake(url, seconds: 3, lead: 2)  // 7 s long, only 3 s of voice
        let sample = try MyVoice.buildSample(from: [.init(url: url, score: nil, phraseIndex: 0)], to: dir.appending(path: "s.wav"))
        #expect(sample == nil)
    }

    @Test func sampleIDFollowsTheTakes() {
        let a = MyVoice.sampleID(for: ["a.wav", "b.wav"])
        #expect(a == MyVoice.sampleID(for: ["a.wav", "b.wav"]))
        #expect(a != MyVoice.sampleID(for: ["b.wav", "a.wav"]))
        #expect(a != MyVoice.sampleID(for: ["a.wav", "b.wav", "c.wav"]))
    }
}

@Suite("Milestone 7: my voice store")
struct MyVoiceStoreTests {
    @Test func convertedNamesCarryTheSampleAndKey() throws {
        let store = MyVoice.Store(directory: URL(fileURLWithPath: "/p/myvoice"))
        let s = MyVoice.Sample(id: "abc", takes: [], seconds: 10, createdAt: Date())
        #expect(store.convertedURL(phrase: 0, sample: s).lastPathComponent == "phrase_001_abc.wav")
        #expect(store.convertedURL(phrase: 11, sample: s, semitones: 2).lastPathComponent == "phrase_012_abc_up2.wav")
        #expect(store.convertedURL(phrase: 11, sample: s, semitones: -3).lastPathComponent == "phrase_012_abc_down3.wav")
    }

    @Test func savesTheSampleAndDropsOldConversions() throws {
        let dir = try folder()
        let store = MyVoice.Store(directory: dir)
        try writeTake(store.sampleURL, seconds: 1)
        let old = MyVoice.Sample(id: "old1", takes: ["x.wav"], seconds: 9, createdAt: Date())
        let new = MyVoice.Sample(id: "new2", takes: ["y.wav"], seconds: 12, createdAt: Date())
        for url in [store.convertedURL(phrase: 0, sample: old), store.convertedURL(phrase: 1, sample: old), store.convertedURL(phrase: 0, sample: new),
                    store.convertedURL(lineKey: "k1", sample: old), store.convertedURL(lineKey: "k1", sample: new)] {
            try Data().write(to: url)
        }
        try store.save(new)
        #expect(store.loadSample()?.id == "new2")
        store.removeConverted(except: new)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("phrase_") }
        #expect(left.sorted() == ["phrase_001_new2.wav"])
        let lines = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("line_") }
        #expect(lines == ["line_k1_new2.wav"])
        #expect(FileManager.default.fileExists(atPath: store.sampleURL.path))
    }

    @Test func storeLivesInTheProject() {
        let s = ProjectSession(name: "x", sourceAudioURL: URL(fileURLWithPath: "/a.wav"), outputDirectoryURL: URL(fileURLWithPath: "/proj"))
        #expect(MyVoice.Store(project: s).directory.path == "/proj/myvoice")
    }

    @Test func writesARenderedBufferAsMono() throws {
        let dir = try folder()
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 22_050, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
        buffer.frameLength = 22_050
        for i in 0 ..< 22_050 { buffer.floatChannelData![0][i] = 0.2 * sin(Float(i) * 0.05) }
        let url = dir.appending(path: "line.wav")
        try MyVoice.writeBuffer(buffer, to: url)
        let file = try AVAudioFile(forReading: url)
        #expect(file.length == 22_050)
        #expect(file.processingFormat.sampleRate == 22_050)
    }

    @Test func recordedSampleNeedsEnoughVoiceAndChangesWithEachRecording() throws {
        let dir = try folder()
        let store = MyVoice.Store(directory: dir)
        let short = dir.appending(path: "recording-1.wav")
        try writeTake(short, seconds: 5)
        #expect(try MyVoice.buildRecordedSample(from: short, store: store) == nil)
        #expect(store.loadSample() == nil)
        #expect(abs((MyVoice.voiceSeconds(in: short) ?? 0) - 5.1) < 0.1)

        let first = dir.appending(path: "recording-2.wav"), second = dir.appending(path: "recording-3.wav")
        try writeTake(first, seconds: 15)
        try writeTake(second, seconds: 15)
        let a = try #require(try MyVoice.buildRecordedSample(from: first, store: store))
        #expect(abs(a.seconds - MyVoice.maximumSeconds) < 0.01)
        #expect(store.loadSample()?.id == a.id)
        let b = try #require(try MyVoice.buildRecordedSample(from: second, store: store))
        #expect(a.id != b.id)
        #expect(store.loadSample()?.id == b.id)
    }
}
