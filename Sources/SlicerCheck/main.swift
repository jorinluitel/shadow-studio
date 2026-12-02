// SlicerCheck — end-to-end verification of AudioSlicerService.
//
//   swift run SlicerCheck            # temp folder
//   swift run SlicerCheck <outdir>   # keep the files to listen to
//
// Writes a synthetic speech-like WAV (see SyntheticSpeech.standardScenario),
// slices it with default settings, prints the phrase table and checks it.
// Exits 1 on any failed check.
//   swift run -c release SlicerCheck --minutes 30 [<outdir>]
//   swift run -c release SlicerCheck --minutes 60 --source long.m4a [<outdir>]
//
// Stress mode: repeats the scenario to build a long source (stereo 48 kHz),
// slices it, then exports every phrase as if it were a take, reporting time,
// peak memory and any phrase-rule violations.
import AVFoundation
import Darwin
import Foundation
import StudioCore

func peakMemoryMB() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_maxrss) / 1_048_576  // bytes on macOS
}

// `--import <source> <projectDir>`: creates a project exactly as the app's
// Import does (automatic threshold, same folders and session.json).
if let flag = CommandLine.arguments.firstIndex(of: "--import"), CommandLine.arguments.count > flag + 2 {
    let source = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
    let dir = URL(fileURLWithPath: CommandLine.arguments[flag + 2], isDirectory: true)
    guard !FileManager.default.fileExists(atPath: dir.path) else {
        print("Refusing to overwrite existing folder \(dir.path)"); exit(1)
    }
    var session = ProjectSession(
        name: source.deletingPathExtension().lastPathComponent,
        sourceAudioURL: source, outputDirectoryURL: dir
    )
    try session.createDirectories()
    let t0 = Date()
    let result = try await AudioSlicerService().slice(
        sourceURL: source, outputDirectory: session.referenceDirectory, settings: session.slicerSettings
    ).value
    session.clips = result.clips
    session.slicerSettings = result.settings
    try session.save()
    let ranges = result.clips.map { PhraseRange(start: $0.startTime, end: $0.endTime) }
    print(String(format: "Imported %@: %d phrases, threshold %.0f dB (automatic), %.0f%% forced cuts, %.1fs",
                 source.lastPathComponent, result.clips.count, result.settings.silenceThresholdDB,
                 100 * AudioSlicerService.forcedCutRatio(ranges), Date().timeIntervalSince(t0)))
    exit(0)
}

// `--transcribe <projectDir> [count] [start]`: read-only. Downloads the speech
// model if needed, then prints the script, word timings and pitch for a few
// phrases. Doesn't change the project.
if let flag = CommandLine.arguments.firstIndex(of: "--transcribe"), CommandLine.arguments.count > flag + 1 {
    let dir = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
    let count = CommandLine.arguments.count > flag + 2 ? Int(CommandLine.arguments[flag + 2]) ?? 5 : 5
    let start = CommandLine.arguments.count > flag + 3 ? Int(CommandLine.arguments[flag + 3]) ?? 0 : 0
    let session = try ProjectSession.load(from: dir)
    let service = TranscriptionService.shared
    let t0 = Date()
    try await service.prepare { state in
        switch state {
        case .downloading(let p):
            let pct = Int(p * 1000)
            if pct % 100 == 0 { print("  downloading model… \(pct / 10)%") }
        case .loading: print("  loading model…")
        case .ready: print(String(format: "  model ready (%.1fs)", Date().timeIntervalSince(t0)))
        case .failed(let m): print("  failed: \(m)")
        default: break
        }
    }
    print("Model folder:", await service.modelFolder.path)
    for clip in session.clips.dropFirst(start).prefix(count) {
        guard let url = clip.referenceClipURL else { continue }
        let t = Date()
        let samples = try AudioSampleLoader.mono16k(url)
        let transcript = try await service.transcribe(samples: samples)
        let tASR = Date().timeIntervalSince(t)
        let t2 = Date()
        let pitch = PitchTrackerService.contour(samples: samples)
        let tPitch = Date().timeIntervalSince(t2)
        let voiced = pitch.filter(\.isVoiced).count
        print(String(format: "\n#%d  %.2f–%.2fs (%.1fs)  ASR %.2fs  pitch %.3fs  median %.0f Hz  voiced %d/%d",
                     clip.index + 1, clip.startTime, clip.endTime, clip.duration, tASR, tPitch,
                     PitchTrackerService.medianHz(pitch) ?? 0, voiced, pitch.count))
        print("  \"\(transcript.text)\"")
        print("  " + transcript.words.map { String(format: "%@[%.2f–%.2f %.0f%%]", $0.word, $0.startTime, $0.endTime, $0.confidence * 100) }.joined(separator: " "))
    }
    exit(0)
}

// `--new-script <folder> "<script text>"`: makes a script project in <folder>
// exactly as File ▸ New Script Project does (for testing without the UI).
if let flag = CommandLine.arguments.firstIndex(of: "--new-script"), CommandLine.arguments.count > flag + 2 {
    let dir = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
    let text = CommandLine.arguments[flag + 2]
    let parsed = StyleProfileService.parse(text)
    var s = ProjectSession(
        name: dir.lastPathComponent,
        sourceAudioURL: dir.appending(path: ProjectSession.scriptFileName),
        outputDirectoryURL: dir,
        clips: StyleProfileService.makeClips(from: parsed),
        kind: .script
    )
    try s.createDirectories()
    try text.write(to: s.scriptFileURL, atomically: true, encoding: .utf8)
    try s.save()
    print("Made \(dir.path) with \(s.clips.count) sentences")
    exit(0)
}

// `--new-song <folder> <vocal> [<backing>] [--lyrics "<text>"]`: makes a song
// project in <folder> as File ▸ New Song Project does.
if let flag = CommandLine.arguments.firstIndex(of: "--new-song"), CommandLine.arguments.count > flag + 2 {
    let args = CommandLine.arguments
    let dir = URL(fileURLWithPath: args[flag + 1], isDirectory: true)
    let vocal = URL(fileURLWithPath: args[flag + 2])
    let backing = args.count > flag + 3 && !args[flag + 3].hasPrefix("--") ? URL(fileURLWithPath: args[flag + 3]) : nil
    let lyrics = args.firstIndex(of: "--lyrics").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } ?? ""
    let s = try await SongProjectBuilder.make(name: dir.lastPathComponent, directory: dir, vocal: vocal, backing: backing, lyrics: lyrics).value
    print("Made \(dir.path) with \(s.clips.count) phrases")
    for c in s.clips {
        print(String(format: "  %2d  %6.2f–%6.2f  %@", c.index + 1, c.startTime, c.endTime, c.transcriptText))
    }
    exit(0)
}

// `--evaluate <takeAudio> "<script>"`: transcribes a take and scores it against the script.
if let flag = CommandLine.arguments.firstIndex(of: "--evaluate"), CommandLine.arguments.count > flag + 2 {
    let url = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
    let script = CommandLine.arguments[flag + 2]
    let t = Date()
    let transcript = try await TranscriptionService.shared.transcribe(url: url)
    let result = PronunciationEvaluator.evaluate(
        expected: script.split(whereSeparator: \.isWhitespace).map(String.init),
        heard: transcript.words.map(\.word)
    )
    print(String(format: "Heard: \"%@\"  (%.2fs)", transcript.text, Date().timeIntervalSince(t)))
    let marks = zip(script.split(whereSeparator: \.isWhitespace), result.scores).map { w, s in
        switch s.status {
        case .matched: "\(w)✓"
        case .close: "\(w)~(\(s.heard ?? ""))"
        case .missed: "\(w)✗(\(s.heard ?? "—"))"
        }
    }
    print(marks.joined(separator: " "))
    print(String(format: "Accuracy %.0f%%", result.accuracy))
    exit(0)
}

// `--levels <file>`: prints the level distribution of a real recording and how
// many cuts would land on natural pauses at different thresholds.
if let flag = CommandLine.arguments.firstIndex(of: "--levels"), CommandLine.arguments.count > flag + 1 {
    let url = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
    let profile = try AudioSlicerService.analyzeLevels(of: url, windowDuration: 0.05)
    let sorted = profile.levelsDB.sorted()
    func pct(_ p: Double) -> Float { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
    print(String(format: "%@: %.1f min", url.lastPathComponent, profile.totalDuration / 60))
    print(String(format: "Levels (dBFS): p5 %.1f  p10 %.1f  p25 %.1f  p50 %.1f  p75 %.1f  p90 %.1f  p95 %.1f",
                 pct(0.05), pct(0.1), pct(0.25), pct(0.5), pct(0.75), pct(0.9), pct(0.95)))
    for threshold: Float in [-50, -45, -40, -35, -30, -27, -24, -21, -18] {
        var settings = SlicerSettings()
        settings.silenceThresholdDB = threshold
        let ranges = AudioSlicerService.detectPhrases(in: profile, settings: settings)
        let touching = zip(ranges, ranges.dropFirst()).filter { abs($0.end - $1.start) < 1e-6 }.count
        let silent = profile.levelsDB.filter { $0 <= threshold }.count
        print(String(format: "  %5.0f dB: %4d phrases, %3.0f%% forced cuts, %4.1f%% of audio counted as silence",
                     threshold, ranges.count, 100 * Double(touching) / Double(max(1, ranges.count - 1)),
                     100 * Double(silent) / Double(profile.levelsDB.count)))
    }
    let auto = AudioSlicerService.automaticThreshold(for: profile, settings: SlicerSettings())
    var autoSettings = SlicerSettings()
    autoSettings.silenceThresholdDB = auto
    let autoRanges = AudioSlicerService.detectPhrases(in: profile, settings: autoSettings)
    let durations = autoRanges.map(\.duration)
    print(String(format: "Automatic: %.0f dB → %d phrases, %.0f%% forced cuts, %.1f–%.1f s",
                 auto, autoRanges.count, 100 * AudioSlicerService.forcedCutRatio(autoRanges),
                 durations.min() ?? 0, durations.max() ?? 0))
    exit(0)
}

if let flag = CommandLine.arguments.firstIndex(of: "--minutes"),
   CommandLine.arguments.count > flag + 1,
   let minutes = Double(CommandLine.arguments[flag + 1]) {
    var rest = Array(CommandLine.arguments.dropFirst())
    for name in ["--minutes", "--source"] {
        if let i = rest.firstIndex(of: name) { rest.removeSubrange(i ... min(i + 1, rest.count - 1)) }
    }
    let dir = rest.first.map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory.appending(path: "SlicerStress-\(UUID().uuidString.prefix(6))")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let scenarioLength = 32.4  // seconds per standardScenario
    let reps = max(1, Int((minutes * 60 / scenarioLength).rounded()))
    let events = Array(repeating: SyntheticSpeech.standardScenario, count: reps).flatMap { $0 }
    // `--source <file>` slices an existing file (e.g. an AAC copy of a
    // previous stress source) instead of generating a new one.
    var source = dir.appending(path: "long_reference.wav")
    var t0 = Date()
    if let s = CommandLine.arguments.firstIndex(of: "--source"), CommandLine.arguments.count > s + 1 {
        source = URL(fileURLWithPath: CommandLine.arguments[s + 1])
    } else {
        try SyntheticSpeech.write(events, to: source, sampleRate: 48_000, channels: 2)
    }
    let sourceSeconds = StudioAudioFormat.duration(of: source) ?? 0
    let sourceMB = Double((try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int) ?? 0) / 1_048_576
    print(String(format: "Source: %.1f min, stereo 48 kHz, %.0f MB on disk (generated in %.1fs)",
                 sourceSeconds / 60, sourceMB, Date().timeIntervalSince(t0)))
    let memBefore = peakMemoryMB()

    t0 = Date()
    let clips = try await AudioSlicerService().slice(sourceURL: source, outputDirectory: dir.appending(path: "reference")).value.clips
    let sliceTime = Date().timeIntervalSince(t0)
    let memAfterSlice = peakMemoryMB()

    var takeClips = clips
    for i in takeClips.indices {
        takeClips[i].userTakes = takeClips[i].referenceClipURL.map { [$0] } ?? []
        takeClips[i].selectedTakeIndex = 0
    }
    t0 = Date()
    let summary = try await AudioExportService().exportMaster(clips: takeClips, to: dir.appending(path: "master.wav")).value
    let exportTime = Date().timeIntervalSince(t0)
    let memAfterExport = peakMemoryMB()

    let expected = reps * 5
    let tooShort = clips.filter { $0.duration < 2 }.count
    let tooLong = clips.filter { $0.duration > 10.5 }.count
    let overlaps = zip(clips, clips.dropFirst()).filter { $0.endTime > $1.startTime + 1e-9 }.count
    print(String(format: "Slice:  %d phrases (expected %d) in %.1fs  · peak memory %.0f MB (was %.0f MB before slicing)",
                 clips.count, expected, sliceTime, memAfterSlice, memBefore))
    print(String(format: "Export: %d phrases, %.1f min master in %.1fs  · peak memory %.0f MB",
                 summary.phrasesIncluded, summary.duration / 60, exportTime, memAfterExport))
    print("Rules:  \(tooShort) under 2 s, \(tooLong) over 10.5 s, \(overlaps) overlaps")
    let ok = clips.count == expected && tooShort == 0 && tooLong == 0 && overlaps == 0
    print(ok ? "STRESS PASS" : "STRESS FAIL")
    print("Files in \(dir.path)")
    exit(ok ? 0 : 1)
}

let outDir = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : FileManager.default.temporaryDirectory.appending(path: "SlicerCheck-\(UUID().uuidString.prefix(6))")
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let source = outDir.appending(path: "synthetic_reference.wav")
try SyntheticSpeech.write(SyntheticSpeech.standardScenario, to: source)

let settings = SlicerSettings()
let job = AudioSlicerService().slice(sourceURL: source, outputDirectory: outDir.appending(path: "reference"), settings: settings)
var lastShown = -1
for await p in job.progress {
    let pct = Int(p * 100)
    if pct / 20 != lastShown / 20 { print("  progress \(pct)%"); lastShown = pct }
}
let clips = try await job.value.clips

print("\nSource: \(source.path)")
print(String(format: "Settings: threshold %.0f dB, min pause %.2fs, target %.0f–%.0fs\n",
             settings.silenceThresholdDB, settings.minimumPauseDuration,
             settings.targetMinPhraseDuration, settings.targetMaxPhraseDuration))
print("  #   start    end   dur   file")
for c in clips {
    let fileDur = c.referenceClipURL.flatMap(StudioAudioFormat.duration(of:)) ?? -1
    print(String(format: "%3d  %6.2f %6.2f %5.2f   %@ (%.2fs on disk)",
                 c.index + 1, c.startTime, c.endTime, c.duration, c.referenceClipURL?.lastPathComponent ?? "-", fileDur))
}

var failures: [String] = []
@MainActor func check(_ ok: Bool, _ message: String) {
    print("  \(ok ? "PASS" : "FAIL")  \(message)")
    if !ok { failures.append(message) }
}

print("\nChecks:")
let e = SyntheticSpeech.standardExpected
check(clips.count == 5, "5 phrases found (A, B+C merged, D split in 2, E+F bridged) — got \(clips.count)")
if clips.count == 5 {
    let tolStart = 0.1 + settings.leadPadding, tolEnd = 0.15 + settings.tailPadding
    check(abs(clips[0].startTime - e[0].start) <= tolStart && abs(clips[0].endTime - e[0].end) <= tolEnd, "A covers 0.5–3.5 s")
    check(abs(clips[1].startTime - e[1].start) <= tolStart && abs(clips[1].endTime - e[1].end) <= tolEnd, "B+C merged into one phrase 4.3–8.4 s")
    check(abs(clips[2].startTime - e[2].start) <= tolStart && abs(clips[3].endTime - e[2].end) <= tolEnd, "D (14 s) covered by clips 3+4")
    check(abs(clips[2].endTime - clips[3].startTime) < 0.001, "D split cleanly with no gap or overlap")
    check(clips[2].duration <= 10 && clips[3].duration <= 10.4, "both halves of D ≤ 10 s")
    check(abs(clips[4].startTime - e[3].start) <= tolStart && abs(clips[4].endTime - e[3].end) <= tolEnd, "E+F stay one phrase across the 0.3 s gap")
}
check(clips.allSatisfy { $0.duration >= 2 && $0.duration <= 10.5 }, "every phrase is 2–10 s (plus padding)")
check(zip(clips, clips.dropFirst()).allSatisfy { $0.endTime <= $1.startTime + 1e-9 }, "no overlapping phrases")
let diskOK = clips.allSatisfy { c in
    guard let url = c.referenceClipURL, let d = StudioAudioFormat.duration(of: url) else { return false }
    return abs(d - c.duration) < 0.01
}
check(diskOK, "every clip exists on disk with the right length")

print(failures.isEmpty ? "\nAll checks passed. Files in \(outDir.path)" : "\n\(failures.count) check(s) failed.")
exit(failures.isEmpty ? 0 : 1)
