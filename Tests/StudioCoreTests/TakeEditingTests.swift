import Foundation
import Testing
@testable import StudioCore

private let rate = 48_000.0

/// `lead` s quiet, `seconds` of a 220 Hz tone, `tail` s quiet.
private func tone(_ seconds: Double, lead: Double = 0, tail: Double = 0, hz: Double = 220, amp: Float = 0.5) -> EditableAudio {
    let q1 = [Float](repeating: 0, count: Int(lead * rate)), q2 = [Float](repeating: 0, count: Int(tail * rate))
    let t = (0 ..< Int(seconds * rate)).map { amp * Float(sin(2 * Double.pi * hz * Double($0) / rate)) }
    return EditableAudio(channels: [q1 + t + q2], sampleRate: rate)
}

/// Frequency from upward zero crossings in the middle of `x`.
private func frequency(_ x: [Float]) -> Double {
    let mid = x[x.count / 4 ..< 3 * x.count / 4]
    var crossings = 0
    var prev = mid.first ?? 0
    for v in mid.dropFirst() { if prev < 0, v >= 0 { crossings += 1 }; prev = v }
    return Double(crossings) / (Double(mid.count) / rate)
}

@Suite("Take editing")
struct TakeEditingTests {
    @Test func deleteTrimAndSilenceChangeTheRightFrames() {
        let a = tone(2)
        let cut = a.deleting(a.frames(0.5 ... 1.0))
        // Deleting 0.5 s; the join's cross-fade overlaps 5 ms.
        #expect(abs(cut.duration - (1.5 - EditableAudio.joinFade)) < 0.001)

        let kept = a.trimmed(to: a.frames(0.25 ... 0.75))
        #expect(abs(kept.duration - 0.5) < 0.0001)
        #expect(abs(kept.timelineStart - 0.25) < 0.0001)
        // Deleting from the very start is a trim: no cross-fade, the start moves.
        let front = a.deleting(a.frames(0 ... 0.3))
        #expect(abs(front.duration - 1.7) < 0.0001 && abs(front.timelineStart - 0.3) < 0.0001)
        #expect(cut.timelineStart == 0)

        let quiet = a.silencing(a.frames(0.5 ... 1.0))
        #expect(quiet.frameCount == a.frameCount)
        #expect(quiet.peak(in: quiet.frames(0.52 ... 0.98)) == 0)
        #expect(quiet.peak(in: quiet.frames(1.1 ... 1.5)) > 0.45)
    }

    @Test func fadesAndVolume() {
        let a = tone(1)
        let faded = a.fading(a.frames(0 ... 0.5), in: true)
        #expect(faded.peak(in: faded.frames(0 ... 0.01)) < 0.05)
        #expect(faded.peak(in: faded.frames(0.6 ... 0.9)) > 0.49)
        let out = a.fading(a.frames(0.5 ... 1), in: false)
        #expect(out.peak(in: out.frames(0.99 ... 1)) < 0.05)

        let louder = a.changingVolume(0 ..< a.frameCount, by: 6)
        #expect(abs(louder.peak() - 0.5 * 1.995) < 0.01)
        let softer = a.changingVolume(a.frames(0.2 ... 0.8), by: -6)
        #expect(abs(softer.peak(in: softer.frames(0.3 ... 0.7)) - 0.5 * 0.501) < 0.01)
        #expect(softer.peak(in: softer.frames(0.85 ... 0.95)) > 0.49)
    }

    @Test(arguments: [0.75, 1.3])
    func stretchingChangesLengthNotPitch(factor: Double) throws {
        let a = tone(2)
        let target = Int(Double(a.frameCount) * factor)
        let b = try a.stretching(0 ..< a.frameCount, toFrames: target)
        #expect(b.frameCount == target)
        #expect(abs(frequency(b.channels[0]) - 220) < 4)
        // Level is kept (no fade-in from the unit's lag left at the front).
        #expect(b.peak(in: 0 ..< b.frameCount / 4) > 0.4)
        #expect(b.peak(in: 3 * b.frameCount / 4 ..< b.frameCount) > 0.4)
    }

    @Test func stretchKeepsTheOnsetInPlace() throws {
        // 0.5 s quiet, then the tone; stretch the whole thing 1.2×: the tone starts at 0.6 s.
        let a = tone(1, lead: 0.5)
        let b = try a.stretching(0 ..< a.frameCount, toFrames: Int(Double(a.frameCount) * 1.2))
        // Where it reaches half volume (the stretch smears a little sound ahead of an attack).
        let x = b.channels[0]
        // One 220 Hz period (4.5 ms) centred on each point.
        let half = try #require(stride(from: 120, to: x.count - 120, by: 24).first { i in x[i - 120 ..< i + 120].map(abs).max()! > 0.25 })
        #expect(abs(Double(half) / rate - 0.6) < 0.005)
    }

    @Test func stretchingASelectionLeavesTheRestAlone() throws {
        let a = tone(3)
        let b = try a.stretching(a.frames(1 ... 2), toFrames: Int(0.5 * rate))
        #expect(abs(b.duration - 2.5) < 0.02)
        #expect(abs(frequency(Array(b.channels[0][b.frames(1.1 ... 1.4)])) - 220) < 6)
    }

    @Test func matchesTheReferenceVoiceLength() throws {
        // 1.5 s of voice between 0.3 s and 0.5 s of quiet → 1.2 s of voice.
        let take = tone(1.5, lead: 0.3, tail: 0.5)
        let fixed = try #require(try take.matchingVoiceLength(1.2))
        let v = try #require(fixed.voicedRange())
        #expect(abs(Double(v.count) / rate - 1.2) < 0.03)
        #expect(abs(Double(v.lowerBound) / rate - 0.3) < 0.02)
        #expect(abs(fixed.duration - 2.0) < 0.01)
        #expect(abs(frequency(Array(fixed.channels[0][fixed.frames(0.5 ... 1.3)])) - 220) < 5)
    }

    @Test func findsTheVoice() throws {
        let a = tone(1, lead: 0.4, tail: 0.6)
        let r = try #require(a.voicedRange())
        #expect(abs(Double(r.lowerBound) / rate - 0.4) < 0.011)
        #expect(abs(Double(r.upperBound) / rate - 1.4) < 0.011)
        #expect(EditableAudio(channels: [[Float](repeating: 0, count: 48_000)], sampleRate: rate).voicedRange() == nil)
    }

    @Test func undoRedo() {
        let a = tone(1)
        var h = EditHistory(a)
        #expect(!h.canUndo && !h.isEdited)
        let b = a.trimmed(to: 0 ..< 24_000)
        h.apply("Trim", b)
        h.apply("Silence", b.silencing(0 ..< 1000))
        #expect(h.undoName == "Silence")
        h.undo()
        #expect(h.current == b && h.redoName == "Silence")
        h.undo()
        #expect(h.current == a && !h.canUndo)
        h.apply("Fade In", a.fading(0 ..< 4800, in: true))  // drops the redo branch
        #expect(!h.canRedo && h.versions.count == 2)
    }

    @Test func savesAndKeepsTheOriginal() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "edit-\(UUID().uuidString)/takes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let take = dir.appending(path: "phrase_0001_take01.wav")
        try tone(1).write(to: take)
        #expect(!TakeOriginals.hasOriginal(take))

        try TakeOriginals.keepOriginal(of: take, songStart: 12.5)
        try tone(1).trimmed(to: 0 ..< 24_000).write(to: take)
        try TakeOriginals.keepOriginal(of: take)  // a second save keeps the first copy
        #expect(abs(try EditableAudio.load(take).duration - 0.5) < 0.001)
        #expect(abs(try EditableAudio.load(TakeOriginals.url(for: take)).duration - 1) < 0.001)

        #expect(TakeOriginals.originalSongStart(of: take) == 12.5)
        try TakeOriginals.restore(take)
        #expect(TakeOriginals.originalSongStart(of: take) == nil)
        #expect(abs(try EditableAudio.load(take).duration - 1) < 0.001)
        #expect(!TakeOriginals.hasOriginal(take))
    }

    /// Deleting an edited take sends the kept recording (and its note) along.
    @Test func listsTheKeptFilesForTheTrash() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "kept-\(UUID().uuidString)/takes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let take = dir.appending(path: "phrase_0001_take01.wav")
        try tone(1).write(to: take)
        #expect(TakeOriginals.keptFiles(for: take).isEmpty)
        try TakeOriginals.keepOriginal(of: take, songStart: 3)
        let kept = TakeOriginals.keptFiles(for: take)
        #expect(kept.map(\.lastPathComponent) == ["phrase_0001_take01.wav", "phrase_0001_take01.wav.json"])
        #expect(kept.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == "originals" })
    }
}
