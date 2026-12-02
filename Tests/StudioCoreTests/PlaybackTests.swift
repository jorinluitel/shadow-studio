import Foundation
import Testing
@testable import StudioCore

@Suite("AudioEngineManager playback")
struct PlaybackTests {
    /// Reference clips keep the source's rate and channels, so playback must
    /// accept any of them, switching formats between files (regression: a
    /// 24 kHz mono clip failed with -10868).
    @MainActor
    @Test("Plays clips of different sample rates and channel counts back to back")
    func formatSwitching() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "PlaybackTests-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formats: [(Double, UInt32)] = [(24_000, 1), (44_100, 2), (48_000, 1), (24_000, 1)]
        let manager = AudioEngineManager()
        for (i, (rate, channels)) in formats.enumerated() {
            let url = dir.appending(path: "clip\(i).wav")
            try SyntheticSpeech.write([.speech(0.5)], to: url, sampleRate: rate, channels: channels, noiseFloorDB: -90)
            for speed in AudioEngineManager.PlaybackSpeed.allCases {
                try manager.play(url: url, speed: speed)
                #expect(manager.isPlaying)
                try await Task.sleep(for: .milliseconds(60))
                manager.stopPlayback()
                #expect(!manager.isPlaying)
            }
        }
    }
}
