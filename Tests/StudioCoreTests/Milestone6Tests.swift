import AVFoundation
import Foundation
import Testing
@testable import StudioCore

/// A contour sampled every 10 ms; `hz(t)` returns 0 for silence.
private func sung(_ seconds: Double, start: Double = 0, _ hz: (Double) -> Double) -> [PitchPoint] {
    stride(from: start, to: start + seconds, by: 0.01).map { t in
        let f = hz(t - start)
        return PitchPoint(time: t, frequencyHz: Float(f), confidence: f > 0 ? 0.9 : 0)
    }
}

/// A little tune: A3, C4, E4, D4, each 0.4 s with a short break.
private func tune(_ t: Double) -> Double {
    let notes: [Double] = [57, 60, 64, 62]
    let i = Int(t / 0.45)
    guard i < notes.count, t - Double(i) * 0.45 < 0.4 else { return 0 }
    return 440 * pow(2, (notes[i] - 69) / 12)
}

private func shifted(_ points: [PitchPoint], cents: Float = 0, by seconds: Double = 0) -> [PitchPoint] {
    points.map { PitchPoint(time: $0.time + seconds, frequencyHz: $0.frequencyHz * powf(2, cents / 1200), confidence: $0.confidence) }
}

private func writeTone(_ url: URL, seconds: Double, hz: Double, amplitude: Float = 0.3, channels: AVAudioChannelCount = 1, rate: Double = 48_000) throws {
    let n = Int(seconds * rate)
    let samples = (0 ..< n).map { amplitude * Float(sin(2 * Double.pi * hz * Double($0) / rate)) }
    do {
        let file = try StudioAudioFormat.createWAV(at: url, sampleRate: rate, channels: channels, bitDepth: 24)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        for c in 0 ..< Int(channels) {
            samples.withUnsafeBufferPointer { buffer.floatChannelData![c].update(from: $0.baseAddress!, count: n) }
        }
        try file.write(from: buffer)
    }
}

private func tempFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "M6-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite("Milestone 6: notes")
struct MusicNoteTests {
    @Test func namesAndNumbers() {
        #expect(MusicNote.name(69) == "A4")
        #expect(MusicNote.name(60) == "C4")
        #expect(MusicNote.name(61) == "C♯4")
        #expect(MusicNote.name(47) == "B2")
        #expect(abs(MusicNote.midi(440) - 69) < 0.001)
        #expect(abs(MusicNote.hz(81) - 880) < 0.01)
        let near = MusicNote.nearest(452)!
        #expect(near.midi == 69)
        #expect(abs(near.cents - 46.6) < 1)
    }

    @Test func centsFoldOctaves() {
        #expect(MusicNote.foldCents(1200) == 0)
        #expect(MusicNote.foldCents(-1230) == -30)
        #expect(MusicNote.foldCents(700) == -500)
    }

    @Test func tuneBecomesHeldNotes() {
        let segs = MusicNote.segments(sung(1.8, tune))
        #expect(segs.map(\.midi) == [57, 60, 64, 62])
        #expect(segs.allSatisfy { $0.duration > 0.3 })
        // Transposed up two semitones.
        #expect(MusicNote.segments(sung(1.8, tune), keyShift: 2).map(\.midi) == [59, 62, 66, 64])
    }

    @Test func vibratoStaysOneNote() {
        // ±30 cents at 5.5 Hz around A4.
        let points = sung(1.0) { t in 440 * pow(2, 0.3 * sin(2 * .pi * 5.5 * t) / 12) }
        #expect(MusicNote.segments(points).map(\.midi) == [69])
    }
}

@Suite("Milestone 6: singing score")
struct SingingScoreTests {
    let reference = sung(1.8, tune)

    @Test func perfectTakeScoresFull() {
        let e = SingingScorer.score(reference: reference, user: reference, userOffset: 0)
        #expect(e.pitchAccuracy > 99)
        #expect(e.coverage > 99)
        #expect(abs(e.timingOffset ?? 1) < 0.001)
        #expect(e.overall > 99)
        #expect(PhraseStatus(singing: e.overall) == .good)
    }

    @Test func anOctaveDownStillCounts() {
        let e = SingingScorer.score(reference: reference, user: shifted(reference, cents: -1200), userOffset: 0)
        #expect(e.pitchAccuracy > 99)
        let strict = SingingScorer.score(reference: reference, user: shifted(reference, cents: -1200), userOffset: 0, octaveFree: false)
        #expect(strict.pitchAccuracy < 1)
    }

    @Test func flatSingingLosesMarksAndSaysSo() {
        let e = SingingScorer.score(reference: reference, user: shifted(reference, cents: -60), userOffset: 0)
        #expect(e.pitchAccuracy > 50 && e.pitchAccuracy < 70)
        #expect(abs((e.centsBias ?? 0) + 60) < 1)
        #expect(SingingScorer.describe(cents: e.centsBias) == "60¢ flat")
        // A semitone off is no credit.
        #expect(SingingScorer.score(reference: reference, user: shifted(reference, cents: 100), userOffset: 0).pitchAccuracy < 1)
    }

    @Test func lateEntryIsMeasured() {
        let e = SingingScorer.score(reference: reference, user: shifted(reference, by: 0.15), userOffset: 0)
        #expect(abs((e.timingOffset ?? 0) - 0.15) < 0.011)
        #expect(e.pitchAccuracy > 95)
        #expect(e.timingScore < 80)
        #expect(SingingScorer.describe(timing: e.timingOffset)?.hasSuffix("ms late") == true)
        #expect(SingingScorer.describe(timing: 0.02) == "on time")
        #expect(SingingScorer.describe(timing: -0.2) == "200 ms early")
    }

    @Test func takeOffsetPutsYouInPlace() {
        // The take started 1.2 s before the phrase (the count-in).
        let take = shifted(reference, by: 1.2)
        let e = SingingScorer.score(reference: reference, user: take, userOffset: -1.2)
        #expect(abs(e.timingOffset ?? 1) < 0.011)
        #expect(e.pitchAccuracy > 99)
        // Unknown offset: found by searching the take.
        let found = SingingScorer.score(reference: reference, user: take, userOffset: nil)
        #expect(abs((found.timingOffset ?? 0) - 1.2) < 0.011)
    }

    @Test func keyShiftMovesTheTarget() {
        let up2 = shifted(reference, cents: 200)
        #expect(SingingScorer.score(reference: reference, user: up2, userOffset: 0, keyShift: 2).pitchAccuracy > 99)
        #expect(SingingScorer.score(reference: reference, user: up2, userOffset: 0, keyShift: 0).pitchAccuracy < 1)
    }

    @Test func halfSungIsHeldBack() {
        let half = reference.map { $0.time < 0.9 ? $0 : PitchPoint(time: $0.time, frequencyHz: 0, confidence: 0) }
        let e = SingingScorer.score(reference: reference, user: half, userOffset: 0)
        #expect(e.coverage > 40 && e.coverage < 60)
        #expect(e.overall < 50)
    }

    @Test func silenceScoresNothing() {
        let e = SingingScorer.score(reference: reference, user: [], userOffset: 0)
        #expect(e.pitchAccuracy == 0)
        #expect(e.timingOffset == nil)
        #expect(PhraseStatus(singing: e.overall) == .retake)
    }

    @Test func singingEvaluationRoundTrips() throws {
        var clip = PhraseClip(index: 0, startTime: 10, endTime: 14, userTakes: [URL(fileURLWithPath: "/t/phrase_0001_take01.wav")], selectedTakeIndex: 0)
        let e = SingingScorer.score(reference: reference, user: reference, userOffset: 0)
        clip.singingEvaluations["phrase_0001_take01.wav"] = e
        clip.takeSongStarts["phrase_0001_take01.wav"] = 8.8
        let back = try JSONDecoder().decode(PhraseClip.self, from: JSONEncoder().encode(clip))
        #expect(back.singingEvaluations["phrase_0001_take01.wav"] == e)
        #expect(back.takeSongStarts["phrase_0001_take01.wav"] == 8.8)
        #expect(back.status == .good)
    }
}

@Suite("Milestone 6: lyrics")
struct LyricsTests {
    @Test func sectionLabelsAreDropped() {
        let text = """
        [Verse 1]
        Hello darkness (my old friend)
        Chorus:
        I've come to talk
        """
        #expect(LyricsAligner.words(in: text) == ["Hello", "darkness", "I've", "come", "to", "talk"])
    }

    @Test func spreadByLengthWithoutAnchors() {
        let lyrics = "one two three four five six".split(separator: " ").map(String.init)
        let out = LyricsAligner.assign(lyrics: lyrics, to: [.init(duration: 2), .init(duration: 4)])
        #expect(out[0].map(\.word) == ["one", "two"])
        #expect(out[1].map(\.word) == ["three", "four", "five", "six"])
        // Timings run forward inside the phrase.
        for words in out {
            #expect(zip(words, words.dropFirst()).allSatisfy { $0.endTime <= $1.startTime + 1e-9 })
            #expect((words.last?.endTime ?? 0) <= 4)
        }
    }

    @Test func heardWordsAnchorTheSplit() {
        // The recogniser caught "river" in phrase 2 and "home" in phrase 3.
        let lyrics = "take me down to the river take me home".split(separator: " ").map(String.init)
        let phrases: [LyricsAligner.Phrase] = [
            .init(duration: 3, heard: [TimedWord(word: "take", startTime: 0.2, endTime: 0.5, confidence: 0.6)]),
            .init(duration: 3, heard: [TimedWord(word: "river", startTime: 2.1, endTime: 2.8, confidence: 0.5)]),
            .init(duration: 3, heard: [TimedWord(word: "home", startTime: 1.0, endTime: 1.8, confidence: 0.5)]),
        ]
        let out = LyricsAligner.assign(lyrics: lyrics, to: phrases)
        #expect(out.flatMap { $0 }.map(\.word) == lyrics)
        #expect(out[1].last?.word == "river")
        #expect(out[2].last?.word == "home")
        // Anchored words keep the recogniser's times.
        #expect(out[1].last?.startTime == 2.1)
        #expect(out[2].last?.startTime == 1.0)
    }

    @Test func noLyricsMeansEmptyPhrases() {
        #expect(LyricsAligner.assign(lyrics: [], to: [.init(duration: 2)]).map(\.count) == [0])
    }
}

@Suite("Milestone 6: song projects")
struct SongProjectTests {
    @Test func oldProjectsHaveNoSong() throws {
        let dir = try tempFolder()
        var s = ProjectSession(name: "x", sourceAudioURL: dir.appending(path: "a.wav"), outputDirectoryURL: dir)
        try s.createDirectories()
        try s.save()
        let back = try ProjectSession.load(from: dir)
        #expect(back.kind == .audio)
        #expect(back.song == nil)
    }

    @Test func songSurvivesAMovedFolder() throws {
        let dir = try tempFolder()
        let info = SongInfo(vocalURL: dir.appending(path: "stems/vocal.wav"), backingURL: dir.appending(path: "stems/backing.wav"), lyrics: "la la", keyShift: -2)
        var s = ProjectSession(name: "Song", sourceAudioURL: info.vocalURL, outputDirectoryURL: dir, kind: .song, song: info)
        try s.createDirectories()
        try s.save()
        let moved = dir.deletingLastPathComponent().appending(path: "M6-moved-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: dir, to: moved)
        let back = try ProjectSession.load(from: moved)
        #expect(back.isSongProject)
        #expect(back.song?.keyShift == -2)
        #expect(back.song?.vocalURL.path == moved.appending(path: "stems/vocal.wav").path)
        #expect(back.song?.backingURL?.path == moved.appending(path: "stems/backing.wav").path)
        #expect(back.song?.lyricWords == ["la", "la"])
    }

    @Test func songDefaultsAreGentle() throws {
        let json = #"{"vocalURL":"file:///v.wav"}"#
        let info = try JSONDecoder().decode(SongInfo.self, from: Data(json.utf8))
        #expect(info.keyShift == 0)
        #expect(info.guideLevel < 0.5)
        #expect(info.backingURL == nil)
    }
}

@Suite("Milestone 6: singing pitch range")
struct SingingRangeTests {
    @Test func highNotesTrackWithTheSingingRange() {
        let rate = 16_000.0
        let samples = (0 ..< Int(rate * 0.5)).map { 0.3 * Float(sin(2 * Double.pi * 880 * Double($0) / rate)) }
        let speech = PitchTrackerService.contour(samples: samples)
        let singing = PitchTrackerService.contour(samples: samples, singing: true)
        let median = PitchTrackerService.medianHz(singing) ?? 0
        #expect(abs(median - 880) < 5)
        // The speech range (up to 500 Hz) can't report 880 Hz.
        #expect((PitchTrackerService.medianHz(speech) ?? 0) < 600)
    }
}

@Suite("Milestone 6: song export")
struct SongMixerTests {
    @Test func phrasesLandAtTheirSongTime() throws {
        let dir = try tempFolder()
        let take = dir.appending(path: "take.wav")
        try writeTone(take, seconds: 3, hz: 300)
        // The take began at song time 4.0; keep 5.0–6.0 of the song.
        let track = try SongMixer.vocalTrack([.init(url: take, songStart: 4.0, keep: 5.0 ... 6.0)], songDuration: 10)
        let rate = SongMixer.sampleRate
        func rms(_ a: Double, _ b: Double) -> Float {
            let s = track[Int(a * rate) ..< Int(b * rate)]
            return sqrt(s.map { $0 * $0 }.reduce(0, +) / Float(s.count))
        }
        #expect(track.count >= Int(10 * rate))
        #expect(rms(0, 4.9) == 0)
        #expect(rms(5.1, 5.9) > 0.15)
        #expect(rms(6.1, 10) == 0)
    }

    @Test func mixHasVocalAndTransposedBacking() throws {
        let dir = try tempFolder()
        let take = dir.appending(path: "take.wav"), backing = dir.appending(path: "backing.wav")
        try writeTone(take, seconds: 2, hz: 300)
        try writeTone(backing, seconds: 4, hz: 220, amplitude: 0.2, channels: 2, rate: 44_100)
        let vocalOut = dir.appending(path: "vocal.wav"), mixOut = dir.appending(path: "mix.wav")
        let r = try SongMixer.render(
            placements: [.init(url: take, songStart: 1, keep: 1 ... 3)], songDuration: 4,
            backing: backing, backingLevel: 0.8, keyShift: 2, vocalOut: vocalOut, mixOut: mixOut
        )
        #expect(r.mixURL == mixOut)
        let vocal = try AVAudioFile(forReading: vocalOut)
        let mix = try AVAudioFile(forReading: mixOut)
        #expect(vocal.processingFormat.channelCount == 1)
        #expect(mix.processingFormat.channelCount == 2)
        #expect(mix.processingFormat.sampleRate == 48_000)
        #expect(abs(Double(mix.length) / 48_000 - 4) < 0.05)
        // The backing came out two semitones up (220 → ≈ 247 Hz).
        let (l, _) = try SongMixer.loadStereo(backing, semitones: 2)
        let mono16 = stride(from: Int(0.5 * 48_000), to: Int(1.5 * 48_000), by: 3).map { l[$0] }
        let hz = PitchTrackerService.medianHz(PitchTrackerService.contour(samples: mono16)) ?? 0
        #expect(abs(hz - 246.9) < 4)
    }

    @Test func nothingToExportThrows() {
        #expect(throws: StudioAudioError.self) {
            try SongMixer.render(placements: [], songDuration: 1, backing: nil, backingLevel: 1, keyShift: 0,
                                 vocalOut: URL(fileURLWithPath: "/tmp/x.wav"), mixOut: nil)
        }
    }
}

@Suite("Milestone 6: making a song project")
struct SongBuilderTests {
    @Test func stemsAreCopiedAndTheVocalIsCut() async throws {
        let dir = try tempFolder()
        let rate = 44_100.0
        // Two sung lines, 2.5 s each, a second of silence between.
        let n = Int(7 * rate)
        let samples: [Float] = (0 ..< n).map { i in
            let t = Double(i) / rate
            let on = (0.5 ..< 3.0).contains(t) || (4.0 ..< 6.5).contains(t)
            return on ? 0.3 * Float(sin(2 * .pi * 220 * t)) : 0
        }
        let vocal = dir.appending(path: "My Song (Vocals).wav")
        do {
            let file = try StudioAudioFormat.createWAV(at: vocal, sampleRate: rate, channels: 1, bitDepth: 24)
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
            buffer.frameLength = AVAudioFrameCount(n)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: n) }
            try file.write(from: buffer)
        }
        let backing = dir.appending(path: "backing.wav")
        try writeTone(backing, seconds: 7, hz: 110, amplitude: 0.1, channels: 2)
        let project = dir.appending(path: "Project", directoryHint: .isDirectory)
        let s = try await SongProjectBuilder.make(
            name: "My Song", directory: project, vocal: vocal, backing: backing,
            lyrics: "[Verse]\nfirst line here\nsecond line too"
        ).value
        #expect(s.isSongProject)
        #expect(s.clips.count == 2)
        #expect(s.song?.vocalURL.lastPathComponent == "vocal.wav")
        #expect(s.song?.backingURL?.lastPathComponent == "backing.wav")
        #expect(FileManager.default.fileExists(atPath: project.appending(path: "stems/vocal.wav").path))
        #expect(s.clips.flatMap(\.words).map(\.word) == ["first", "line", "here", "second", "line", "too"])
        #expect(s.clips[0].words.count == 3)
        let back = try ProjectSession.load(from: project)
        #expect(back.song?.lyrics.contains("second line") == true)
    }

    @Test func farOffTimingSaysSo() {
        #expect(SingingScorer.describe(timing: SingingScorer.maxLag) == "over 400 ms late")
    }
}
