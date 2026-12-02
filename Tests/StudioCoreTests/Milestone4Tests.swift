import AVFoundation
import Foundation
import Testing
@testable import StudioCore

private func tempDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "M4-\(name)-\(UUID().uuidString.prefix(6))")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func marker(_ i: Int, _ start: Double, _ duration: Double, _ text: String, style: DeliveryStyle = .normal) -> AudioExportService.Marker {
    .init(phraseIndex: i, start: start, duration: duration, text: text, chapterTitle: nil, style: style)
}

/// A tone at `amplitude` (48 kHz mono) with silence around it.
private func writeTone(_ url: URL, lead: Double, seconds: Double, tail: Double, amplitude: Float) throws {
    let sr = 48_000.0
    var s = [Float](repeating: 0, count: Int(lead * sr))
    s += (0..<Int(seconds * sr)).map { amplitude * sinf(2 * .pi * 440 * Float($0) / Float(sr)) }
    s += [Float](repeating: 0, count: Int(tail * sr))
    let file = try StudioAudioFormat.createWAV(at: url, sampleRate: sr, channels: 1)
    let buf = AVAudioPCMBuffer(pcmFormat: StudioAudioFormat.studioMono48k, frameCapacity: AVAudioFrameCount(s.count))!
    buf.frameLength = AVAudioFrameCount(s.count)
    s.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
    try file.write(from: buf)
}

private func readSamples(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buf)
    return Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
}

@Suite("Markers and subtitles")
struct MarkerFormatTests {
    @Test("Resolve EDL: timecode from 01:00:00:00, duration in frames, colour by style")
    func resolve() {
        var settings = MarkerExportService.ResolveSettings()
        settings.frameRate = .fps25
        let edl = MarkerExportService.resolveEDL(
            markers: [marker(0, 0.48, 2.0, "First | line."), marker(1, 61.04, 1.0, "Second.", style: .whisper)],
            title: "Ep 1", settings: settings
        )
        let lines = edl.components(separatedBy: "\n")
        #expect(lines[0] == "TITLE: Ep 1")
        #expect(lines[1] == "FCM: NON-DROP FRAME")
        #expect(lines[3].hasPrefix("001  001      V     C        01:00:00:12 01:00:00:13 01:00:00:12 01:00:00:13"))
        #expect(lines[4] == " |C:ResolveColorBlue |M:First / line. |D:50")
        #expect(lines[6].contains("01:01:01:01"))
        #expect(lines[7] == " |C:ResolveColorPurple |M:Second. |D:25")

        settings.startHour = 0
        settings.frameRate = .fps2997
        let ndf = MarkerExportService.resolveEDL(markers: [marker(0, 60, 1, "x")], title: "t", settings: settings)
        // 60 s at 29.97 = 1798 frames → 00:00:59:28 in non-drop counting.
        #expect(ndf.contains("00:00:59:28"))
    }

    @Test("SRT: times, numbering, two balanced lines, long sentences split")
    func srt() {
        let short = marker(0, 1.5, 2.25, "The train left at midnight.")
        let long = marker(1, 4, 9, "They arrived at dawn, tired but alive, and the city was still asleep under a thin grey blanket of fog that rolled in from the harbour.")
        let text = MarkerExportService.srt(markers: [short, long])
        let blocks = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n")
        #expect(blocks[0] == "1\n00:00:01,500 --> 00:00:03,750\nThe train left at midnight.")
        #expect(blocks.count >= 3)
        var end = 0.0
        for (n, block) in blocks.enumerated() {
            let lines = block.components(separatedBy: "\n")
            #expect(lines[0] == "\(n + 1)")
            #expect(lines.count <= 2 + MarkerExportService.srtMaxLines)
            for line in lines.dropFirst(2) { #expect(line.count <= MarkerExportService.srtLineLength) }
            end = Double(lines[1].suffix(12).replacingOccurrences(of: ",", with: ".").split(separator: ":").last!)!
        }
        #expect(abs(end - 13) < 0.002)  // pieces fill the sentence's time exactly
        #expect(MarkerExportService.srtTime(3725.0456) == "01:02:05,046")
    }

    @Test("Only the ticked formats are written")
    func writesOnlyChosen() throws {
        let dir = try tempDir("formats")
        let summary = AudioExportService.Summary(url: dir.appending(path: "ep.wav"), duration: 3, phrasesIncluded: 1, phrasesMissing: 0,
                                                 markers: [marker(0, 0.5, 2, "Hi.")])
        #expect(try MarkerExportService.write([], for: summary).isEmpty)
        let urls = try MarkerExportService.write([.srt, .resolve], for: summary)
        #expect(urls.map(\.lastPathComponent) == ["ep_resolve_markers.edl", "ep.srt"])
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(Set(files) == ["ep_resolve_markers.edl", "ep.srt"])
    }
}

@Suite("Export clean-up")
struct ExportCleanupTests {
    @Test("K-weighted loudness of a 997 Hz sine at −20 dBFS is about −20 LUFS")
    func loudnessReference() {
        let sr = 48_000.0
        let amp = Float(pow(10, -20.0 / 20) * 2.0.squareRoot())  // RMS −20 dBFS
        let s = (0..<Int(sr * 5)).map { amp * sinf(2 * .pi * 997 * Float($0) / Float(sr)) }
        let lufs = LoudnessMeter.loudness(of: s)!
        #expect(abs(lufs - (-20.0 - 0.691 + 0.69)) < 0.3)  // K-weighting ≈ +0.69 dB at 1 kHz
        #expect(LoudnessMeter.loudness(of: [Float](repeating: 0, count: 48_000)) == nil)
    }

    @Test("Trim, levelling and loudness target; whisper stays quieter")
    func trimAndLevel() async throws {
        let dir = try tempDir("clean")
        let a = dir.appending(path: "a.wav"), b = dir.appending(path: "b.wav"), w = dir.appending(path: "w.wav")
        try writeTone(a, lead: 1.0, seconds: 2, tail: 1.5, amplitude: 0.3)
        try writeTone(b, lead: 0.5, seconds: 2, tail: 0.5, amplitude: 0.03)  // 20 dB quieter
        try writeTone(w, lead: 0.5, seconds: 2, tail: 0.5, amplitude: 0.01)
        let clips = [
            PhraseClip(index: 0, startTime: 0, endTime: 2, userTakes: [a], selectedTakeIndex: 0),
            PhraseClip(index: 1, startTime: 2, endTime: 4, userTakes: [b], selectedTakeIndex: 0),
            PhraseClip(index: 2, startTime: 4, endTime: 6, userTakes: [w], selectedTakeIndex: 0, deliveryStyle: .whisper),
        ]
        var o = AudioExportService.Options()
        o.trimSilence = true
        o.trimPadding = 0.1
        o.pauseDuration = 0.4
        o.headTailSilence = 0.5
        let trimmed = try await AudioExportService().exportMaster(clips: clips, to: dir.appending(path: "t.wav"), options: o).value
        #expect(abs(trimmed.markers[0].duration - 2.2) < 0.03)
        #expect(abs(trimmed.markers[1].start - (0.5 + trimmed.markers[0].duration + 0.4)) < 0.001)
        #expect(trimmed.loudnessLUFS == nil)

        o.levelTakes = true
        o.loudnessTarget = .lufs16
        let levelled = try await AudioExportService().exportMaster(clips: clips, to: dir.appending(path: "l.wav"), options: o).value
        #expect(levelled.loudnessLUFS == -16)
        let samples = try readSamples(levelled.url)
        func lufs(_ m: AudioExportService.Marker) -> Double {
            let s = Int(m.start * 48_000), e = Int((m.start + m.duration) * 48_000)
            return LoudnessMeter.loudness(of: Array(samples[s..<e]))!
        }
        let (la, lb, lw) = (lufs(levelled.markers[0]), lufs(levelled.markers[1]), lufs(levelled.markers[2]))
        #expect(abs(la - lb) < 0.5)        // evened out
        #expect(lw < la - 6)               // whisper still well below
        #expect(samples.map(abs).max()! <= Float(pow(10, -1.0 / 20)) + 0.001)  // peak ceiling
        let whole = LoudnessMeter.loudness(of: samples)!
        #expect(abs(whole - -16) < 1.0)
    }

    @Test("AAC export writes an .m4a of the same length")
    func aac() async throws {
        let dir = try tempDir("aac")
        let a = dir.appending(path: "a.wav")
        try writeTone(a, lead: 0.2, seconds: 2, tail: 0.2, amplitude: 0.2)
        var o = AudioExportService.Options()
        o.fileFormat = .aac
        let summary = try await AudioExportService().exportMaster(
            clips: [PhraseClip(index: 0, startTime: 0, endTime: 2, userTakes: [a], selectedTakeIndex: 0)],
            to: dir.appending(path: "m.wav"), options: o
        ).value
        #expect(summary.url.pathExtension == "m4a")
        let file = try AVAudioFile(forReading: summary.url)
        #expect(file.fileFormat.settings[AVFormatIDKey] as? UInt32 == kAudioFormatMPEG4AAC)
        #expect(abs(Double(file.length) / file.fileFormat.sampleRate - summary.duration) < 0.1)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!left.contains { $0.contains("partial") })
    }

    @Test("Chapter gap is used between chapters")
    func chapterGap() async throws {
        let dir = try tempDir("gap")
        var clips = StyleProfileService.makeClips(from: StyleProfileService.parse("# One\nA line.\n# Two\nB line."))
        for i in clips.indices {
            let t = dir.appending(path: "\(i).wav")
            try writeTone(t, lead: 0, seconds: 1, tail: 0, amplitude: 0.2)
            clips[i].userTakes = [t]
            clips[i].normalizeTakeSelection()
        }
        var o = AudioExportService.Options()
        o.pauseDuration = 0.3
        o.chapterPauseDuration = 2
        o.headTailSilence = 0
        let s = try await AudioExportService().exportMaster(clips: clips, to: dir.appending(path: "m.wav"), options: o).value
        #expect(abs(s.markers[1].start - 3) < 0.01)
    }

    @Test("Saved options from older versions still load")
    func optionsDecode() throws {
        let o = try JSONDecoder().decode(AudioExportService.Options.self, from: Data(#"{"pauseDuration":0.5}"#.utf8))
        #expect(o.pauseDuration == 0.5 && o.fileFormat == .wav24 && !o.trimSilence)
    }
}

@Suite("Editing a script project")
struct ScriptRevisionTests {
    func project(_ script: String) -> [PhraseClip] {
        var clips = StyleProfileService.makeClips(from: StyleProfileService.parse(script))
        for i in clips.indices {
            let url = URL(fileURLWithPath: "/tmp/take_\(i).wav")
            clips[i].userTakes = [url]
            clips[i].normalizeTakeSelection()
            clips[i].takeEvaluations[url.lastPathComponent] = PronunciationEvaluator.evaluate(
                expected: clips[i].words.map(\.word), heard: clips[i].words.map(\.word), scriptText: clips[i].transcriptText)
        }
        return clips
    }

    @Test("Unchanged keep takes, reworded keep and re-score, new and removed reported")
    func revise() {
        let old = project("# One\nThe train left at midnight. Nobody spoke. She waited.\n# Two\nThey arrived at dawn.")
        let ids = old.map(\.id)
        let edited = StyleProfileService.parse("# One\nA new opening line. The train left at midnight! Nobody said a word at all today. \n# Two\nThey arrived at dawn.")
        let r = ScriptRevision.apply(edited, to: old)
        #expect(r.clips.count == 4)
        #expect(r.added == 2)          // "A new opening line." and the rewrite of "Nobody spoke."
        #expect(r.unchanged == 2)      // "!" vs "." still matches
        #expect(r.removed.map(\.transcriptText) == ["Nobody spoke.", "She waited."])
        #expect(r.removedTakeCount == 2)
        #expect(r.clips[1].id == ids[0] && r.clips[1].userTakes == old[0].userTakes)
        #expect(r.clips[1].transcriptText == "The train left at midnight!")
        #expect(r.clips[3].id == ids[3] && r.clips[3].index == 3)
        #expect(r.clips[0].userTakes.isEmpty)
        #expect(r.clips.map(\.index) == [0, 1, 2, 3])
    }

    @Test("A small rewording keeps the take and scores it against the new words")
    func reword() {
        let old = project("The old train left the station at midnight.")
        let r = ScriptRevision.apply(StyleProfileService.parse("The old train left the platform at midnight."), to: old)
        #expect(r.reworded == 1 && r.added == 0 && r.removed.isEmpty)
        #expect(r.clips[0].id == old[0].id)
        let e = r.clips[0].takeEvaluations.values.first!
        #expect(e.scores.count == 8 && e.accuracy < 100 && e.accuracy > 80)
    }

    @Test("Style: a tag in the script wins, otherwise the style picked in the app stays")
    func styles() {
        var old = project("First line. Second line.")
        old[0].deliveryStyle = .dramatic  // picked with key 5
        old[1].deliveryStyle = .fast
        let r = ScriptRevision.apply(StyleProfileService.parse("First line. [whisper] Second line."), to: old)
        #expect(r.clips[0].deliveryStyle == .dramatic)
        #expect(r.clips[1].deliveryStyle == .whisper)
        #expect(r.styleChanges == 1)
        #expect(!ScriptRevision.apply(StyleProfileService.parse("First line. Second line."), to: old).hasChanges)
    }
}

@Suite("Hands-free speech detection")
struct SpeechEndDetectorTests {
    /// Feeds readings every 20 ms: `segments` of (seconds, dB).
    func run(_ segments: [(Double, Float)], silence: Double = 1.2) -> [(SpeechEndDetector.Event, Double)] {
        var d = SpeechEndDetector(silenceToStop: silence, noSpeechTimeout: 8, maxDuration: 60)
        var t = 0.0
        var events: [(SpeechEndDetector.Event, Double)] = []
        for (length, db) in segments {
            let end = t + length
            while t < end - 1e-9 {
                t += 0.02
                if let e = d.process(levelDB: db + Float.random(in: -1...1), at: t) { events.append((e, t)) }
            }
        }
        return events
    }

    @Test("Starts on speech, ignores short pauses, stops after the silence")
    func normal() {
        let e = run([(0.6, -62), (1.5, -25), (0.5, -60), (1.0, -28), (2.0, -61)])
        #expect(e.map(\.0) == [.speechStarted, .speechEnded])
        #expect(abs(e[1].1 - (0.6 + 1.5 + 0.5 + 1.0 + 1.2)) < 0.1)
    }

    @Test("Clicks don't count; nothing heard → noSpeech")
    func silenceOnly() {
        let e = run([(1, -62), (0.06, -20), (8, -62)])
        #expect(e.map(\.0) == [.noSpeech])
    }

    @Test("Works in a noisy room (speech judged against the room)")
    func noisyRoom() {
        let e = run([(0.5, -42), (2, -20), (2, -42)], silence: 1.0)
        #expect(e.map(\.0) == [.speechStarted, .speechEnded])
    }

    @Test("Digital silence while the mic starts is ignored")
    func micStartup() {
        let e = run([(0.2, -160), (0.5, -60), (1, -30), (2, -60)])
        #expect(e.map(\.0) == [.speechStarted, .speechEnded])
    }

    @Test("A perfectly silent input (loopback) still detects speech and its end")
    func digitalSilence() {
        let e = run([(1, -160), (2, -14), (2, -160)])
        #expect(e.map(\.0) == [.speechStarted, .speechEnded])
        #expect(abs(e[1].1 - 4.2) < 0.1)
    }
}
