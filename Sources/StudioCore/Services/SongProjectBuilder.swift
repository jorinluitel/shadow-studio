import Foundation

/// Makes a song project: copies the stems in, cuts the vocal into phrases at
/// its breaths, and spreads pasted lyrics over the phrases (they're matched
/// properly once the recogniser has listened to each phrase).
public enum SongProjectBuilder {
    /// Phrase cutting for songs, with the threshold chosen per vocal.
    public static var defaultSettings: SlicerSettings {
        var s = SongInfo.slicerSettings
        s.automaticThreshold = true
        return s
    }

    /// Progress: 0–1 for the cutting. `directory` must not exist yet.
    public static func make(
        name: String, directory: URL, vocal: URL, backing: URL?, lyrics: String,
        settings: SlicerSettings = defaultSettings
    ) -> ProgressJob<ProjectSession> {
        ProgressJob.run { report in
            let stems = directory.appending(path: "stems", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: stems, withIntermediateDirectories: true)
            func copy(_ url: URL, as base: String) throws -> URL {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let ext = url.pathExtension.isEmpty ? "wav" : url.pathExtension.lowercased()
                let dest = stems.appending(path: "\(base).\(ext)")
                try FileManager.default.copyItem(at: url, to: dest)
                return dest
            }
            let vocalCopy = try copy(vocal, as: "vocal")
            let backingCopy = try backing.map { try copy($0, as: "backing") }
            let info = SongInfo(vocalURL: vocalCopy, backingURL: backingCopy, lyrics: lyrics)
            var session = ProjectSession(
                name: name, sourceAudioURL: vocalCopy, outputDirectoryURL: directory,
                slicerSettings: settings, kind: .song, song: info
            )
            try session.createDirectories()
            let job = AudioSlicerService().slice(sourceURL: vocalCopy, outputDirectory: session.referenceDirectory, settings: settings)
            for await p in job.progress { report(p) }
            let result = try await job.value
            session.clips = result.clips
            session.slicerSettings = result.settings
            let words = info.lyricWords
            if !words.isEmpty {
                let laid = LyricsAligner.assign(lyrics: words, to: session.clips.map { .init(duration: $0.duration) })
                for i in session.clips.indices {
                    session.clips[i].words = laid[i]
                    session.clips[i].transcriptText = laid[i].map(\.word).joined(separator: " ")
                }
            }
            try session.save()
            return session
        }
    }
}
