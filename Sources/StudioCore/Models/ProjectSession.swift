import Foundation

/// A practice project. Lives in its own folder:
///
///     <project>/session.json
///     <project>/reference/phrase_0001.wav …
///     <project>/takes/phrase_0001_take01.wav …
///     <project>/exports/<name>_master_<date>.wav
public struct ProjectSession: Codable, Identifiable, Sendable {
    public static let fileName = "session.json"
    public static let scriptFileName = "script.md"

    /// Audio projects shadow a reference recording; script projects narrate
    /// pasted text; song projects sing along to a vocal stem.
    public enum Kind: String, Codable, Sendable {
        case audio, script, song
    }

    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    /// The long source file the phrases were cut from (not copied).
    public var sourceAudioURL: URL
    /// The project folder that holds `session.json`.
    public var outputDirectoryURL: URL
    public var clips: [PhraseClip]
    public var slicerSettings: SlicerSettings
    public var kind: Kind
    /// Stems, lyrics and levels (song projects).
    public var song: SongInfo?

    public init(
        id: UUID = UUID(),
        name: String,
        sourceAudioURL: URL,
        outputDirectoryURL: URL,
        clips: [PhraseClip] = [],
        slicerSettings: SlicerSettings = .init(),
        kind: Kind = .audio,
        song: SongInfo? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.sourceAudioURL = sourceAudioURL
        self.outputDirectoryURL = outputDirectoryURL
        self.clips = clips
        self.slicerSettings = slicerSettings
        self.kind = kind
        self.song = song
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, createdAt, updatedAt, sourceAudioURL, outputDirectoryURL, clips, slicerSettings, kind, song
    }

    /// Lenient: projects saved before script projects existed are audio projects.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        sourceAudioURL = try c.decode(URL.self, forKey: .sourceAudioURL)
        outputDirectoryURL = try c.decode(URL.self, forKey: .outputDirectoryURL)
        clips = try c.decode([PhraseClip].self, forKey: .clips)
        slicerSettings = try c.decodeIfPresent(SlicerSettings.self, forKey: .slicerSettings) ?? .init()
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .audio
        song = try c.decodeIfPresent(SongInfo.self, forKey: .song)
    }

    public var isScriptProject: Bool { kind == .script }
    public var isSongProject: Bool { kind == .song }
    /// Where a song project keeps its stems.
    public var stemsDirectory: URL { outputDirectoryURL.appending(path: "stems", directoryHint: .isDirectory) }
    /// The pasted script (script projects), kept beside session.json.
    public var scriptFileURL: URL { outputDirectoryURL.appending(path: Self.scriptFileName) }

    /// Chapters in order, with their phrases. Empty titles mean "no chapters".
    public var chapters: [Chapter] {
        var out: [Chapter] = []
        for clip in clips {
            if let last = out.last, last.index == clip.chapterIndex {
                out[out.count - 1].clipIndices.append(clip.index)
            } else {
                out.append(Chapter(index: clip.chapterIndex, title: clip.chapterTitle, clipIndices: [clip.index]))
            }
        }
        return out
    }

    /// True when phrases carry chapter titles (script projects).
    public var hasChapters: Bool { clips.contains { $0.chapterTitle != nil } }

    // MARK: Folders

    public var sessionFileURL: URL { outputDirectoryURL.appending(path: Self.fileName) }
    public var referenceDirectory: URL { outputDirectoryURL.appending(path: "reference", directoryHint: .isDirectory) }
    public var takesDirectory: URL { outputDirectoryURL.appending(path: "takes", directoryHint: .isDirectory) }
    public var exportsDirectory: URL { outputDirectoryURL.appending(path: "exports", directoryHint: .isDirectory) }

    public func createDirectories() throws {
        let fm = FileManager.default
        for dir in [outputDirectoryURL, referenceDirectory, takesDirectory, exportsDirectory] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public var completedCount: Int { clips.filter(\.isCompleted).count }

    // MARK: Persistence

    public mutating func save() throws {
        updatedAt = .now
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        try data.write(to: sessionFileURL, options: .atomic)
    }

    /// Loads `session.json` from a project folder. If the folder was moved
    /// since it was saved, file URLs inside the project are re-pointed to the
    /// new location.
    public static func load(from directory: URL) throws -> ProjectSession {
        let url = directory.appending(path: fileName)
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var session = try decoder.decode(ProjectSession.self, from: data)
        let actual = directory.standardizedFileURL
        if session.outputDirectoryURL.standardizedFileURL.path != actual.path {
            session.rebase(from: session.outputDirectoryURL, to: actual)
        }
        return session
    }

    private mutating func rebase(from old: URL, to new: URL) {
        let oldPath = old.standardizedFileURL.path
        func move(_ url: URL) -> URL {
            let p = url.standardizedFileURL.path
            guard p.hasPrefix(oldPath) else { return url }
            return URL(fileURLWithPath: new.path + p.dropFirst(oldPath.count))
        }
        outputDirectoryURL = new
        sourceAudioURL = move(sourceAudioURL)
        if var info = song {
            info.vocalURL = move(info.vocalURL)
            info.backingURL = info.backingURL.map(move)
            song = info
        }
        for i in clips.indices {
            clips[i].referenceClipURL = clips[i].referenceClipURL.map(move)
            clips[i].userTakes = clips[i].userTakes.map(move)
        }
    }
}

/// A run of phrases under one `#` heading.
public struct Chapter: Identifiable, Hashable, Sendable {
    public var index: Int
    public var title: String?
    public var clipIndices: [Int]
    public var id: Int { index }

    /// "01_The_Midnight_Train" — safe for file names and After Effects.
    public var fileStem: String {
        let base = (title ?? "Chapter \(index + 1)")
        var cleaned = ""
        var lastUnderscore = false
        for ch in base {
            if ch.isLetter || ch.isNumber {
                cleaned.append(ch)
                lastUnderscore = false
            } else if !lastUnderscore, !cleaned.isEmpty {
                cleaned.append("_")
                lastUnderscore = true
            }
        }
        while cleaned.hasSuffix("_") { cleaned.removeLast() }
        if cleaned.isEmpty { cleaned = "Chapter_\(index + 1)" }
        return String(format: "%02d_", index + 1) + String(cleaned.prefix(60))
    }
}
