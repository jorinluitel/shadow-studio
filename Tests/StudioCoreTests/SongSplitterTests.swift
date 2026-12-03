#if os(macOS)
import AVFoundation
import Foundation
import Testing
@testable import StudioCore

@Suite("Song splitter")
struct SongSplitterTests {
    @Test func convertsAnySongToStereo44kWAV() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "split-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // 2 s of mono at 48 kHz, as a phone recording might be.
        let src = dir.appending(path: "song.wav")
        let tone = (0 ..< 96_000).map { 0.3 * Float(sin(2 * Double.pi * 220 * Double($0) / 48_000)) }
        try MyVoice.writeMono(tone, sampleRate: 48_000, to: src)

        let out = dir.appending(path: "out.wav")
        try SongSplitter.toWAV(src, out)
        let file = try AVAudioFile(forReading: out)
        #expect(file.fileFormat.sampleRate == 44_100)
        #expect(file.fileFormat.channelCount == 2)
        #expect(abs(Double(file.length) / 44_100 - 2) < 0.02)

        // Both channels carry the tone.
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        for ch in 0 ..< 2 {
            let x = UnsafeBufferPointer(start: buffer.floatChannelData![ch], count: Int(buffer.frameLength))
            #expect((x.max() ?? 0) > 0.25)
        }
    }

    @Test func splittingWithoutSetupSaysSo() async {
        guard !SongSplitter.isInstalled else { return }
        let job = SongSplitter.split(song: URL(fileURLWithPath: "/nope.mp3"), vocal: URL(fileURLWithPath: "/v.wav"),
                                     backing: URL(fileURLWithPath: "/b.wav"), script: URL(fileURLWithPath: "/s.py"))
        await #expect(throws: SongSplitter.SplitError.self) { try await job.value }
    }
}
#endif
