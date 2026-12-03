#if os(macOS)
import AVFoundation
import Foundation

/// Splits a mixed song (singer and music together) into a vocal stem and a
/// backing track with Demucs (MIT), run as a separate program
/// (`scripts/stems/separate.py`) from its own Python environment in
/// Application Support. Set up once with `install`; about 500 MB.
public enum SongSplitter {
    public static var installDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Shadow Studio/Song Splitter", directoryHint: .isDirectory)
    }
    static var python: URL { installDirectory.appending(path: ".venv/bin/python") }
    static var installedScript: URL { installDirectory.appending(path: "separate.py") }

    public static var isInstalled: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: installDirectory.appending(path: ".installed").path)
            && fm.isExecutableFile(atPath: python.path)
    }

    public static func installedSize() -> Int64 {
        guard let e = FileManager.default.enumerator(at: installDirectory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    public enum SplitError: LocalizedError {
        case notInstalled
        case failed(String)
        public var errorDescription: String? {
            switch self {
            case .notInstalled: "The song splitter isn't set up yet."
            case .failed(let why): "Couldn't separate the singer from the music: \(why)"
            }
        }
    }

    /// Splits `song` into `vocal` and `backing` (24-bit WAV, 44.1 kHz stereo).
    /// Progress runs 0…1: converting the song, then separating it. Cancelling
    /// the job stops the splitter.
    public static func split(song: URL, vocal: URL, backing: URL, script: URL) -> ProgressJob<Void> {
        ProgressJob.run { report in
            guard isInstalled else { throw SplitError.notInstalled }
            // A newer script in the app replaces the installed one.
            if let new = try? Data(contentsOf: script), (try? Data(contentsOf: installedScript)) != new {
                try? new.write(to: installedScript, options: .atomic)
            }
            let work = FileManager.default.temporaryDirectory.appending(path: "split-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }
            let wav = work.appending(path: "song.wav")
            try toWAV(song, wav)
            report(0.05)
            try await run(wav: wav, vocal: vocal, backing: backing) { report(0.05 + 0.95 * $0) }
        }
    }

    /// Any file AVFoundation reads → 44.1 kHz stereo 16-bit WAV.
    static func toWAV(_ src: URL, _ dst: URL) throws {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        let input = try AVAudioFile(forReading: src)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false),
              let converter = AVAudioConverter(from: input.processingFormat, to: target) else {
            throw StudioAudioError.formatConversionFailed("song format")
        }
        if input.processingFormat.channelCount == 1 { converter.channelMap = [0, 0] }
        let output = try StudioAudioFormat.createWAV(at: dst, sampleRate: 44_100, channels: 2, bitDepth: 16)
        let chunk: AVAudioFrameCount = 65_536
        var finished = false
        while !finished {
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: chunk) else { break }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { count, state in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: count),
                      (try? input.read(into: buffer, frameCount: count)) != nil, buffer.frameLength > 0 else {
                    state.pointee = .endOfStream
                    return nil
                }
                state.pointee = .haveData
                return buffer
            }
            if let error { throw error }
            if out.frameLength > 0 { try output.write(from: out) }
            finished = status == .endOfStream || status == .error || out.frameLength == 0
        }
    }

    private static func run(wav: URL, vocal: URL, backing: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let p = Process()
        p.executableURL = python
        p.arguments = ["-u", installedScript.path, wav.path, vocal.path, backing.path]
        p.currentDirectoryURL = installDirectory
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let tail = LockedLines()
        let result = LockedLines()
        try await withTaskCancellationHandler {
            try p.run()
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    do {
                        for try await line in out.fileHandleForReading.bytes.lines {
                            if line.hasPrefix("PROGRESS "), let v = Double(line.dropFirst(9)) { progress(min(1, v)) }
                            else if line.hasPrefix("{") { result.append(line) }
                        }
                    } catch {}
                }
                group.addTask {
                    do { for try await line in err.fileHandleForReading.bytes.lines { tail.append(line) } } catch {}
                }
            }
            p.waitUntilExit()
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
        try Task.checkCancellation()
        struct Reply: Decodable { var ok: Bool; var error: String? }
        if let line = result.last(where: { _ in true }), let data = line.data(using: .utf8),
           let reply = try? JSONDecoder().decode(Reply.self, from: data) {
            if reply.ok { return }
            throw SplitError.failed(reply.error ?? "unknown error")
        }
        throw SplitError.failed(tail.last(where: { !$0.contains("Warning") }) ?? "the splitter stopped (status \(p.terminationStatus))")
    }

    public enum Event: Sendable {
        case step(Int, Int, String)
        case finished
        case failed(String)
    }

    /// Runs setup.sh: Python, Demucs and the model, with progress.
    public static func install(setupScript: URL, script: URL) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [setupScript.path, installDirectory.path, script.path]
            var env = ProcessInfo.processInfo.environment
            // Finder-launched apps get a bare PATH; curl lives here.
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            let tail = LockedLines()
            let reader = Task {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        do {
                            for try await line in out.fileHandleForReading.bytes.lines where line.hasPrefix("STEP ") {
                                let parts = line.dropFirst(5).split(separator: " ", maxSplits: 1)
                                let nums = parts.first?.split(separator: "/").compactMap { Int($0) } ?? []
                                if nums.count == 2 { continuation.yield(.step(nums[0], nums[1], parts.count > 1 ? String(parts[1]) : "")) }
                            }
                        } catch {}
                    }
                    group.addTask {
                        do { for try await line in err.fileHandleForReading.bytes.lines { tail.append(line) } } catch {}
                    }
                }
            }
            p.terminationHandler = { proc in
                Task {
                    await reader.value
                    if proc.terminationStatus == 0, isInstalled {
                        continuation.yield(.finished)
                    } else {
                        let why = tail.last(where: { !$0.contains("Warning") && !$0.contains("%|") }) ?? "setup exited with status \(proc.terminationStatus)"
                        continuation.yield(.failed(why))
                    }
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in if p.isRunning { p.terminate() } }
            do { try p.run() } catch {
                continuation.yield(.failed(error.localizedDescription))
                continuation.finish()
            }
        }
    }

    /// Deletes the splitter and its model.
    public static func remove() throws {
        let dir = installDirectory
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }
}
#endif
