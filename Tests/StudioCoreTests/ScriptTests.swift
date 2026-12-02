import Foundation
import Testing
@testable import StudioCore

@Suite("Script parsing")
struct ScriptParsingTests {
    @Test("Headings become chapters; text before the first heading stays its own chapter")
    func chapters() {
        let script = """
        Cold open line.

        # The Midnight Train
        The train left at midnight. Nobody spoke.

        ## Arrival
        They arrived at dawn.
        """
        let p = StyleProfileService.parse(script)
        #expect(p.hasHeadings)
        #expect(p.chapterTitles == ["Chapter 1", "The Midnight Train", "Arrival"])
        #expect(p.sentences.map(\.chapterIndex) == [0, 1, 1, 2])
        #expect(p.sentences.map(\.text) == ["Cold open line.", "The train left at midnight.", "Nobody spoke.", "They arrived at dawn."])
    }

    @Test("No headings → everything in Chapter 1")
    func noHeadings() {
        let p = StyleProfileService.parse("One. Two!")
        #expect(!p.hasHeadings)
        #expect(p.chapterTitles == ["Chapter 1"])
        #expect(p.sentences.allSatisfy { $0.chapterTitle == "Chapter 1" && $0.chapterIndex == 0 })
    }

    @Test("A heading first names chapter 0; # inside text isn't a heading")
    func headingFirst() {
        let p = StyleProfileService.parse("# Start\nShe wore #5 proudly. #hashtag is fine.")
        #expect(p.chapterTitles == ["Start"])
        #expect(p.sentences.count == 2 && p.sentences.allSatisfy { $0.chapterIndex == 0 })
    }

    @Test("Tags set the style and are removed from the spoken text")
    func tags() {
        let p = StyleProfileService.parse("[whisper] Come closer. He ran. [fast] She bolted!\n\n[slow]\n\nThe door creaked. Plain line. [laughs] Odd tag.")
        #expect(p.sentences.map(\.style) == [.whisper, .normal, .fast, .slow, .normal, .normal])
        #expect(p.sentences.map(\.text) == ["Come closer.", "He ran.", "She bolted!", "The door creaked.", "Plain line.", "Odd tag."])
        #expect(p.unknownTags == ["[laughs]"])
        #expect(p.sentences.allSatisfy { !$0.text.contains("[") })
    }

    @Test("Abbreviations, initials, decimals and ellipses don't end sentences early")
    func boundaries() {
        let text = "Mr. Smith met J. K. Rowling at 3.5 p.m. on Main St. today. And then... he left. Wait... Then silence."
        let sentences = StyleProfileService.sentenceRanges(in: text).map { String(text[$0]) }
        #expect(sentences == ["Mr. Smith met J. K. Rowling at 3.5 p.m. on Main St. today.", "And then... he left.", "Wait...", "Then silence."])
    }

    @Test("Quotes stay with their sentence")
    func quotes() {
        let text = "\"Run!\" she shouted. \"Now?\" He froze."
        let sentences = StyleProfileService.sentenceRanges(in: text).map { String(text[$0]) }
        #expect(sentences == ["\"Run!\" she shouted.", "\"Now?\"", "He froze."])
    }

    @Test("Sentences over 28 words split at the comma nearest the middle")
    func longSentences() {
        let long = "When the old man finally reached the top of the hill after walking for most of the night, he sat down on a cold flat stone and watched the sun come up over the quiet valley below him."
        let pieces = StyleProfileService.splitLong(long)
        #expect(pieces.count == 2)
        #expect(pieces[0].hasSuffix("night,"))
        #expect(pieces.allSatisfy { $0.split(separator: " ").count <= 28 })
        #expect(pieces.joined(separator: " ") == long)
        // No punctuation at all still ends up under the limit.
        let plain = Array(repeating: "word", count: 70).joined(separator: " ")
        #expect(StyleProfileService.splitLong(plain).allSatisfy { $0.split(separator: " ").count <= 28 })
    }

    @Test("Estimated timings fill words ÷ WPM and grow with word length")
    func timing() {
        let words = StyleProfileService.estimatedWords(for: "I walked, unbelievably slowly, home.", wpm: 145)
        #expect(words.count == 5)
        let total = 5.0 / 145 * 60
        #expect(abs(words.last!.endTime - total) < total * 0.25)  // final pause after "home." is outside the last word
        #expect(words[2].endTime - words[2].startTime > words[0].endTime - words[0].startTime)
        for (a, b) in zip(words, words.dropFirst()) { #expect(a.endTime <= b.startTime + 1e-9) }
    }

    @Test("Clips carry chapter, style, script words and no reference audio")
    func clips() {
        let p = StyleProfileService.parse("# One\n[fast] Go now. Stop.")
        let clips = StyleProfileService.makeClips(from: p)
        #expect(clips.count == 2)
        #expect(clips[0].deliveryStyle == .fast && clips[1].deliveryStyle == .normal)
        #expect(clips[0].chapterTitle == "One" && clips[0].referenceClipURL == nil)
        #expect(StyleProfileService.makeClips(from: StyleProfileService.parse("No headings here. None at all.")).allSatisfy { $0.chapterTitle == nil })
        #expect(clips[0].isTranscribed && clips[0].words.map(\.word) == ["Go", "now."])
        #expect(clips[1].startTime > clips[0].endTime)
    }

    @Test("Chapter file names are clean")
    func fileStem() {
        #expect(Chapter(index: 0, title: "The Midnight Train", clipIndices: []).fileStem == "01_The_Midnight_Train")
        #expect(Chapter(index: 11, title: "  What?! — Part 2: \"Home\" ", clipIndices: []).fileStem == "12_What_Part_2_Home")
        #expect(Chapter(index: 2, title: "!!!", clipIndices: []).fileStem == "03_Chapter_3")
    }
}

@Suite("Auto-suggest tags")
struct AutoTagTests {
    @Test("Explicit cues get tags; plain lines and headings don't")
    func rules() {
        let script = """
        # Chapter One
        She whispered his name. The car stopped.
        "Get out!" he roared. Suddenly the lights died.
        The shadows waited... Nothing moved.
        """
        let (text, added) = StyleProfileService.autoSuggestEmotionTags(for: script)
        #expect(added == 4)
        #expect(text.contains("# Chapter One\n"))
        #expect(text.contains("[whisper] She whispered his name. The car stopped."))
        #expect(text.contains("[dramatic] \"Get out!\" he roared."))
        #expect(text.contains("[fast] Suddenly the lights died."))
        #expect(text.contains("[slow] The shadows waited... Nothing moved."))
        // Running it again adds nothing.
        #expect(StyleProfileService.autoSuggestEmotionTags(for: text).added == 0)
    }

    @Test("Existing tags are respected and rules can be switched off")
    func respectAndToggle() {
        var rules = StyleProfileService.AutoTagRules()
        rules.dramatic = false
        let (text, _) = StyleProfileService.autoSuggestEmotionTags(for: "[normal] She whispered. Stop!\n[fast]\nHe whispered.", rules: rules)
        #expect(text == "[normal] She whispered. Stop!\n[fast]\nHe whispered.")
    }

    @Test("Cues match whole words only")
    func wholeWords() {
        #expect(StyleProfileService.suggestStyle(for: "The shadowy figure sat.") == nil)
        #expect(StyleProfileService.suggestStyle(for: "He sat in silence.") == .slow)
        #expect(StyleProfileService.suggestStyle(for: "Her heartbeat raced.") == .fast)
    }
}

@Suite("Old projects")
struct OldProjectTests {
    @Test("A session without kind/chapters decodes as an audio project")
    func legacy() throws {
        let json = #"{"id":"6E1C2C7E-7B0B-4B9E-9C55-1B0F3E0A9A11","name":"x","createdAt":"2026-12-01T10:00:00Z","updatedAt":"2026-12-01T10:00:00Z","sourceAudioURL":"file:///tmp/a.wav","outputDirectoryURL":"file:///tmp/p/","clips":[{"id":"6E1C2C7E-7B0B-4B9E-9C55-1B0F3E0A9A12","index":0,"startTime":0,"endTime":2,"userTakes":[],"isCompleted":false}],"slicerSettings":{}}"#
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let s = try d.decode(ProjectSession.self, from: Data(json.utf8))
        #expect(s.kind == .audio && !s.hasChapters)
        #expect(s.clips[0].deliveryStyle == .normal && s.clips[0].chapterTitle == nil)
    }
}

@Suite("Chapter export and markers")
struct ChapterExportTests {
    @Test("Exporting one chapter includes only its takes, with a marker per sentence at the right time")
    func chapterExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "chapters-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var clips = StyleProfileService.makeClips(from: StyleProfileService.parse("# One\nFirst line. Second line.\n# Two\n[whisper] Third \"quoted\" line, here."))
        for i in clips.indices {
            let take = dir.appending(path: "t\(i).wav")
            try SyntheticSpeech.write([.speech(Double(i) + 1)], to: take)
            clips[i].userTakes = [take]
            clips[i].normalizeTakeSelection()
        }
        var options = AudioExportService.Options()
        options.headTailSilence = 0.5
        options.pauseDuration = 0.35

        let session = ProjectSession(name: "s", sourceAudioURL: dir, outputDirectoryURL: dir, clips: clips, kind: .script)
        #expect(session.chapters.map(\.clipIndices) == [[0, 1], [2]])
        let chapterOne = session.chapters[0].clipIndices.map { clips[$0] }
        let url = dir.appending(path: session.chapters[0].fileStem + ".wav")
        let summary = try await AudioExportService().exportMaster(clips: chapterOne, to: url, options: options).value
        #expect(url.lastPathComponent == "01_One.wav")
        #expect(summary.phrasesIncluded == 2)
        #expect(summary.markers.map(\.phraseIndex) == [0, 1])
        #expect(abs(summary.markers[0].start - 0.5) < 0.001)
        #expect(abs(summary.markers[1].start - (0.5 + 1 + 0.35)) < 0.001)
        #expect(abs(summary.markers[1].duration - 2) < 0.01)

        let full = try await AudioExportService().exportMaster(clips: clips, to: dir.appending(path: "m.wav"), options: options).value
        let files = try MarkerExportService.writeMarkers(for: full)
        let jsx = try String(contentsOf: files[0], encoding: .utf8)
        #expect(jsx.contains("new MarkerValue"))
        #expect(jsx.contains(#"[0.500, 1.000, "First line."]"#))
        #expect(jsx.contains(#""Third \"quoted\" line, here.""#))
        let csv = try String(contentsOf: files[1], encoding: .utf8).split(separator: "\n")
        #expect(csv.count == 4)
        #expect(csv[3].hasSuffix(#",Two,whisper,"Third ""quoted"" line, here.""#))
    }

    @Test("Non-ASCII text is escaped for ExtendScript")
    func escaping() {
        let expected = "\"caf" + "\\u00E9 " + "\\u2014 " + "\\u201Chi" + "\\u201D\""
        #expect(MarkerExportService.jsString("caf\u{E9} \u{2014} \u{201C}hi\u{201D}") == expected)
    }
}
