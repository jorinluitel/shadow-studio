import Foundation

/// Sentence timings of an exported audio file for editing tools, written
/// only when asked for: an After Effects marker script (`.jsx`), a
/// DaVinci Resolve marker list (`.edl`), subtitles (`.srt`) and a `.csv`.
public enum MarkerExportService {
    public enum Format: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
        case afterEffects, resolve, srt, csv
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .afterEffects: "After Effects markers (.jsx)"
            case .resolve: "DaVinci Resolve markers (.edl)"
            case .srt: "Subtitles (.srt)"
            case .csv: "Spreadsheet (.csv)"
            }
        }
        /// Suffix added to the audio file's name.
        public var fileSuffix: String {
            switch self {
            case .afterEffects: "_markers.jsx"
            case .resolve: "_resolve_markers.edl"
            case .srt: ".srt"
            case .csv: "_markers.csv"
            }
        }
    }

    /// Timeline frame rates Resolve projects use.
    public enum FrameRate: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
        case fps23976 = "23.976", fps24 = "24", fps25 = "25", fps2997 = "29.97", fps30 = "30",
             fps50 = "50", fps5994 = "59.94", fps60 = "60"
        public var id: String { rawValue }
        /// Real frames per second.
        public var rate: Double {
            switch self {
            case .fps23976: 24_000.0 / 1001
            case .fps24: 24
            case .fps25: 25
            case .fps2997: 30_000.0 / 1001
            case .fps30: 30
            case .fps50: 50
            case .fps5994: 60_000.0 / 1001
            case .fps60: 60
            }
        }
        /// Frames per timecode second (non-drop-frame counting).
        public var timecodeBase: Int { Int(rate.rounded()) }
    }

    public struct ResolveSettings: Codable, Hashable, Sendable {
        public var frameRate: FrameRate = .fps25
        /// Where the audio starts on the timeline; Resolve timelines start at 01:00:00:00.
        public var startHour: Int = 1
        public init() {}
    }

    /// Writes the chosen files beside the audio file; returns their URLs.
    @discardableResult
    public static func write(
        _ formats: Set<Format>, for summary: AudioExportService.Summary, resolve: ResolveSettings = .init()
    ) throws -> [URL] {
        let stem = summary.url.deletingPathExtension().lastPathComponent
        let folder = summary.url.deletingLastPathComponent()
        var urls: [URL] = []
        for format in Format.allCases where formats.contains(format) {
            let url = folder.appending(path: stem + format.fileSuffix)
            let text: String = switch format {
            case .afterEffects: afterEffectsScript(markers: summary.markers, audioFileName: summary.url.lastPathComponent)
            case .resolve: resolveEDL(markers: summary.markers, title: stem, settings: resolve)
            case .srt: srt(markers: summary.markers)
            case .csv: csvText(markers: summary.markers)
            }
            try text.write(to: url, atomically: true, encoding: .utf8)
            urls.append(url)
        }
        return urls
    }

    /// The After Effects script and the CSV (what Milestone 3 always wrote).
    @discardableResult
    public static func writeMarkers(for summary: AudioExportService.Summary) throws -> [URL] {
        try write([.afterEffects, .csv], for: summary)
    }

    /// ExtendScript (ES3) that adds one marker per sentence. Run it with the
    /// comp open; with the audio layer selected the markers go on that layer
    /// (offset by its start time), otherwise on the composition.
    public static func afterEffectsScript(markers: [AudioExportService.Marker], audioFileName: String) -> String {
        let rows = markers.map { m in
            String(format: "        [%.3f, %.3f, %@]", m.start, m.duration, jsString(m.text))
        }.joined(separator: ",\n")
        return """
        // Shadow Studio: sentence markers for \(jsComment(audioFileName))
        // \(markers.count) markers. In After Effects, open your composition, select the layer
        // holding \(jsComment(audioFileName)) (or nothing, for composition markers), then choose
        // File > Scripts > Run Script File... and pick this file.
        (function () {
            var markers = [
        \(rows)
            ];
            var comp = app.project.activeItem;
            if (!(comp && comp instanceof CompItem)) {
                alert("Open the composition first, then run this script again.");
                return;
            }
            app.beginUndoGroup("Shadow Studio markers");
            var layer = comp.selectedLayers.length > 0 ? comp.selectedLayers[0] : null;
            var target = layer ? layer.property("ADBE Marker") : comp.markerProperty;
            var offset = layer ? layer.startTime : 0;
            for (var i = 0; i < markers.length; i++) {
                var mv = new MarkerValue(markers[i][2]);
                mv.duration = markers[i][1];
                target.setValueAtTime(offset + markers[i][0], mv);
            }
            app.endUndoGroup();
            alert("Added " + markers.length + " markers to " + (layer ? "layer \\"" + layer.name + "\\"" : "the composition") + ".");
        })();

        """
    }

    public static func csvText(markers: [AudioExportService.Marker]) -> String {
        var lines = ["phrase,start_seconds,end_seconds,chapter,style,text"]
        for m in markers {
            lines.append([
                String(m.phraseIndex + 1),
                String(format: "%.3f", m.start),
                String(format: "%.3f", m.start + m.duration),
                csvField(m.chapterTitle ?? ""),
                m.style.rawValue,
                csvField(m.text),
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A double-quoted JavaScript string; non-ASCII is escaped so ExtendScript reads it whatever the file encoding.
    static func jsString(_ s: String) -> String {
        var out = "\""
        for unit in s.utf16 {
            switch unit {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x20...0x7E: out += String(UnicodeScalar(UInt8(unit)))
            default: out += String(format: "\\u%04X", unit)
            }
        }
        return out + "\""
    }

    private static func jsComment(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "*/", with: "* /")
    }

    private static func csvField(_ s: String) -> String {
        guard s.contains(",") || s.contains("\"") || s.contains("\n") else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: - DaVinci Resolve

    /// Resolve marker EDL (Timeline ▸ Import ▸ Timeline Markers from EDL…).
    /// Each sentence is a marker with its text as the name and its length as
    /// the duration; the colour shows the delivery style.
    public static func resolveEDL(markers: [AudioExportService.Marker], title: String, settings: ResolveSettings) -> String {
        let fps = settings.frameRate
        let offset = Int((Double(settings.startHour * 3600) * fps.rate).rounded())
        var lines = ["TITLE: \(edlText(title))", "FCM: NON-DROP FRAME", ""]
        for (n, m) in markers.enumerated() {
            let start = offset + Int((m.start * fps.rate).rounded())
            let frames = max(1, Int((m.duration * fps.rate).rounded()))
            let tcIn = timecode(frame: start, base: fps.timecodeBase)
            let tcOut = timecode(frame: start + 1, base: fps.timecodeBase)
            lines.append(String(format: "%03d  001      V     C        %@ %@ %@ %@  ", n + 1, tcIn, tcOut, tcIn, tcOut))
            lines.append(" |C:\(resolveColor(m.style)) |M:\(edlText(m.text)) |D:\(frames)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func timecode(frame: Int, base: Int) -> String {
        let f = frame % base
        let totalSeconds = frame / base
        return String(format: "%02d:%02d:%02d:%02d", totalSeconds / 3600, (totalSeconds / 60) % 60, totalSeconds % 60, f)
    }

    static func resolveColor(_ style: DeliveryStyle) -> String {
        switch style {
        case .normal: "ResolveColorBlue"
        case .fast: "ResolveColorYellow"
        case .slow: "ResolveColorCyan"
        case .whisper: "ResolveColorPurple"
        case .dramatic: "ResolveColorRed"
        }
    }

    /// One line, no "|" (the EDL field separator).
    private static func edlText(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "/")
            .split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    // MARK: - Subtitles

    /// Longest subtitle line, and lines per subtitle (common broadcast limits).
    public static let srtLineLength = 42
    public static let srtMaxLines = 2

    /// SubRip subtitles. A sentence too long for two lines is split into
    /// several subtitles, timed by their share of the characters.
    public static func srt(markers: [AudioExportService.Marker]) -> String {
        var blocks: [String] = []
        for m in markers {
            let pieces = subtitlePieces(m.text)
            let total = Double(pieces.reduce(0) { $0 + $1.count })
            var t = m.start
            for piece in pieces {
                let d = total > 0 ? m.duration * Double(piece.count) / total : m.duration
                let lines = wrap(piece, width: srtLineLength)
                blocks.append("\(blocks.count + 1)\n\(srtTime(t)) --> \(srtTime(t + d))\n\(lines.joined(separator: "\n"))")
                t += d
            }
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// Splits text into chunks that fit in `srtMaxLines` lines.
    static func subtitlePieces(_ text: String) -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let limit = srtLineLength * srtMaxLines
        guard text.count > limit else { return [words.joined(separator: " ")] }
        // Even pieces: as few as fit, then balanced by length.
        let count = Int((Double(text.count) / Double(limit - 6)).rounded(.up))
        let target = Double(text.count) / Double(count)
        var pieces: [String] = []
        var current: [String] = []
        for w in words {
            let candidate = (current + [w]).joined(separator: " ")
            if !current.isEmpty, pieces.count < count - 1,
               Double(candidate.count) > target || candidate.count > limit {
                pieces.append(current.joined(separator: " "))
                current = [w]
            } else {
                current.append(w)
            }
        }
        if !current.isEmpty { pieces.append(current.joined(separator: " ")) }
        return pieces
    }

    /// Breaks text into lines; two lines are balanced rather than one long, one short.
    static func wrap(_ text: String, width: Int) -> [String] {
        guard text.count > width else { return [text] }
        let words = text.split(separator: " ").map(String.init)
        var best: (Int, [String])?
        for cut in 1..<words.count {
            let a = words[..<cut].joined(separator: " "), b = words[cut...].joined(separator: " ")
            let worst = max(a.count, b.count)
            if best == nil || worst < best!.0 { best = (worst, [a, b]) }
        }
        return best?.1 ?? [text]
    }

    static func srtTime(_ t: TimeInterval) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }
}
