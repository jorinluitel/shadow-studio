import Foundation
import Testing
@testable import StudioCore

private func words(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }

@Suite("PronunciationEvaluator")
struct PronunciationTests {
    @Test("Identical take scores 100%, punctuation and case ignored")
    func identical() {
        let r = PronunciationEvaluator.evaluate(
            expected: words("Eight years ago, monsters poured through a rupture in space."),
            heard: words("eight years ago monsters poured through a rupture in space")
        )
        #expect(r.statuses.allSatisfy { $0 == .matched })
        #expect(r.accuracy == 100)
    }

    @Test("Dropped -ed and -s are close, not missed")
    func inflections() {
        let r = PronunciationEvaluator.evaluate(
            expected: words("monsters poured through"),
            heard: words("monster pour through")
        )
        #expect(r.statuses == [.close, .close, .matched])
        #expect(abs(r.accuracy - 100 * 2.0 / 3.0) < 1e-9)
    }

    @Test("A skipped word is missed and the rest still line up")
    func skipped() {
        let r = PronunciationEvaluator.evaluate(
            expected: words("the roads were made of dirt"),
            heard: words("the roads made of dirt")
        )
        #expect(r.statuses == [.matched, .matched, .missed, .matched, .matched, .matched])
        #expect(r.scores[2].heard == nil)
    }

    @Test("Extra words don't shift the alignment")
    func inserted() {
        let r = PronunciationEvaluator.evaluate(
            expected: words("his father thought it was wonderful"),
            heard: words("his uh father thought that it was wonderful")
        )
        #expect(r.statuses.allSatisfy { $0 == .matched })
    }

    @Test("Sound-alike and slight vowel slips are close; a wrong word is missed")
    func closeAndWrong() {
        let r = PronunciationEvaluator.evaluate(
            expected: words("the buildings were made of stone"),
            heard: words("the bildings were made of bread")
        )
        #expect(r.statuses == [.matched, .close, .matched, .matched, .matched, .missed])
        #expect(r.scores[5].heard == "bread")
        #expect(r.scores[1].heard == "bildings")
    }

    @Test("Digits match spelt-out numbers; split compounds match")
    func numbersAndCompounds() {
        let r = PronunciationEvaluator.evaluate(
            expected: words("Eight years and twenty-one days every everyday"),
            heard: words("8 years and 21 days every every day")
        )
        #expect(r.statuses == [.matched, .matched, .matched, .matched, .matched, .matched, .matched])
    }

    @Test("Clock times match however they're heard")
    func clockTimes() {
        for heard in ["at exactly 2:17 p.m.", "at exactly two seventeen PM", "at exactly 2.17 p.m.", "at exactly two-seventeen p.m."] {
            let r = PronunciationEvaluator.evaluate(expected: words("at exactly 2:17 p.m."), heard: words(heard))
            #expect(r.statuses == [.matched, .matched, .matched, .matched], "\(heard)")
        }
        #expect(PronunciationEvaluator.normalize("2:05") == "twoohfive")
        #expect(PronunciationEvaluator.normalize("10:00,") == "tenoclock")
        #expect(PronunciationEvaluator.spellTime("3.5") == nil)
    }

    @Test("Nothing heard → every word missed, 0%")
    func silence() {
        let r = PronunciationEvaluator.evaluate(expected: words("hello there"), heard: [])
        #expect(r.statuses == [.missed, .missed])
        #expect(r.accuracy == 0)
    }

    @Test("Edited script keeps the time span, spread by word length")
    func editedScript() {
        var clip = PhraseClip(index: 0, startTime: 0, endTime: 4, words: [
            TimedWord(word: "So", startTime: 0.1, endTime: 0.2, confidence: 0.9),
            TimedWord(word: "Academy's", startTime: 0.2, endTime: 0.7, confidence: 0.5),
            TimedWord(word: "now", startTime: 0.7, endTime: 0.8, confidence: 0.9),
        ], transcriptText: "So Academy's now")
        // Same count: timings untouched.
        clip.applyEditedTranscript("So academies now")
        #expect(clip.words.map(\.word) == ["So", "academies", "now"])
        #expect(clip.words[1].startTime == 0.2 && clip.words[1].endTime == 0.7)
        // Different count: spread over 0.1…0.8 by length.
        clip.applyEditedTranscript("So academies now train")
        #expect(clip.words.count == 4)
        #expect(abs(clip.words.first!.startTime - 0.1) < 1e-9)
        #expect(abs(clip.words.last!.endTime - 0.8) < 1e-9)
        #expect(clip.words[1].endTime - clip.words[1].startTime > clip.words[0].endTime - clip.words[0].startTime)
        #expect(clip.transcriptText == "So academies now train")
    }

    @Test("Old session.json (no Milestone 2 fields) still decodes")
    func oldClipDecodes() throws {
        let json = #"{"id":"6E1C2C7E-7B0B-4B9E-9C55-1B0F3E0A9A11","index":0,"startTime":0,"endTime":2,"userTakes":[],"isCompleted":false}"#
        let clip = try JSONDecoder().decode(PhraseClip.self, from: Data(json.utf8))
        #expect(clip.words.isEmpty && clip.referencePitch.isEmpty && clip.takeEvaluations.isEmpty)
    }
}

@Suite("Transcript cleanup")
struct TranscriptCleanupTests {
    @Test("Silence tags never become script words")
    func tags() {
        for tag in ["[BLANK_AUDIO]", "[BLANK", "_AUDIO]", "(music)", "♪", "[ Silence ]"] {
            #expect(TranscriptionService.isNonSpeechTag(tag), "\(tag)")
        }
        for word in ["blank", "audio", "Alex", "don't"] {
            #expect(!TranscriptionService.isNonSpeechTag(word), "\(word)")
        }
    }
}

@Suite("Phrase status")
struct PhraseStatusTests {
    private func clip(score: Double?, scriptWords: Int = 2) -> PhraseClip {
        let take = URL(fileURLWithPath: "/t/phrase_0001_take01.wav")
        var c = PhraseClip(index: 0, startTime: 0, endTime: 2, userTakes: [take], selectedTakeIndex: 0, isCompleted: true,
                           isTranscribed: true,
                           words: (0..<scriptWords).map { TimedWord(word: "w\($0)", startTime: 0, endTime: 1, confidence: 1) })
        if let score {
            c.takeEvaluations[take.lastPathComponent] = TakeEvaluation(
                scores: Array(repeating: WordScore(status: .matched, heard: "w"), count: 2), heardText: "", accuracy: score, scriptText: "")
        }
        return c
    }

    @Test("Status follows the selected take's score")
    func thresholds() {
        #expect(clip(score: 100).status == .good)
        #expect(clip(score: 85).status == .good)
        #expect(clip(score: 70).status == .check)
        #expect(clip(score: 0).status == .retake)
        #expect(clip(score: nil).status == .recorded)
        #expect(PhraseClip(index: 0, startTime: 0, endTime: 1).status == .notRecorded)
    }

    @Test("A score made against an older script doesn't count")
    func staleScore() {
        #expect(clip(score: 100, scriptWords: 3).status == .recorded)
    }
}
