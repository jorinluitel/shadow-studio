#if os(macOS)
import Foundation

/// Runs the "my voice" converter: a separate Python program (Seed-VC,
/// GPL-3.0) installed in Application Support. It stays loaded while the app
/// runs and converts one phrase per request, so the model loads only once.
public actor MyVoiceHelper {
    public static let shared = MyVoiceHelper()

    public enum HelperError: LocalizedError {
        case notInstalled
        case startFailed(String)
        case conversionFailed(String)
        public var errorDescription: String? {
            switch self {
            case .notInstalled: "My Voice isn't set up yet (Settings ▸ My Voice)."
            case .startFailed(let s): "The voice converter didn't start: \(s)"
            case .conversionFailed(let s): "The voice conversion failed: \(s)"
            }
        }
    }

    // MARK: Install location

    public static var installDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Shadow Studio/MyVoice", directoryHint: .isDirectory)
    }
    static var python: URL { installDirectory.appending(path: ".venv/bin/python") }
    static var installedServer: URL { installDirectory.appending(path: "server.py") }

    public static var isInstalled: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: installDirectory.appending(path: ".installed").path)
            && fm.isExecutableFile(atPath: python.path)
    }

    /// Disk space the install takes (bytes).
    public static func installedSize() -> Int64 {
        guard let e = FileManager.default.enumerator(at: installDirectory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    // MARK: Running

    private var process: Process?
    private var input: FileHandle?
    private var reader: Task<Void, Never>?
    private var ready: CheckedContinuation<Void, Error>?
    private var waiting: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var nextID = 1
    private var stderrTail: [String] = []
    public private(set) var device: String?

    public var isRunning: Bool { process?.isRunning == true }

    /// Starts the helper if it isn't running. `server` is the app's copy of
    /// server.py; it replaces the installed one when they differ.
    public func start(server: URL) async throws {
        if isRunning { return }
        guard Self.isInstalled else { throw HelperError.notInstalled }
        if let new = try? Data(contentsOf: server), (try? Data(contentsOf: Self.installedServer)) != new {
            try? new.write(to: Self.installedServer, options: .atomic)
        }
        let p = Process()
        p.executableURL = Self.python
        p.arguments = ["-u", Self.installedServer.path]
        p.currentDirectoryURL = Self.installDirectory
        var env = ProcessInfo.processInfo.environment
        env["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
        env["TOKENIZERS_PARALLELISM"] = "false"
        p.environment = env
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = inp
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            Task { await self?.ended(status: status) }
        }
        stderrTail = []
        try p.run()
        process = p
        input = inp.fileHandleForWriting
        reader = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    do { for try await line in out.fileHandleForReading.bytes.lines { await self?.received(line) } } catch {}
                }
                group.addTask {
                    do { for try await line in err.fileHandleForReading.bytes.lines { await self?.logged(line) } } catch {}
                }
            }
        }
        // Loading the model takes a while the first time (files from disk, GPU warm-up).
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            ready = c
        }
    }

    /// Converts `source` (a reference phrase) into the voice in `voice`.
    /// Returns the seconds it took.
    @discardableResult
    public func convert(source: URL, voice: URL, out: URL, mode: MyVoice.Mode, semitones: Int = 0, steps: Int = 30, server: URL) async throws -> Double {
        try await start(server: server)
        let id = nextID
        nextID += 1
        let request: [String: Any] = [
            "id": id, "source": source.path, "voice": voice.path, "out": out.path,
            "mode": mode.rawValue, "semitones": semitones, "steps": steps,
        ]
        var line = try JSONSerialization.data(withJSONObject: request)
        line.append(0x0A)
        let reply = try await withCheckedThrowingContinuation { (c: CheckedContinuation<[String: Any], Error>) in
            waiting[id] = c
            do { try input?.write(contentsOf: line) } catch {
                waiting[id] = nil
                c.resume(throwing: HelperError.conversionFailed(error.localizedDescription))
            }
        }
        if reply["ok"] as? Bool == true { return reply["seconds"] as? Double ?? 0 }
        throw HelperError.conversionFailed(reply["error"] as? String ?? "unknown error")
    }

    public func stop() {
        process?.terminate()
    }

    private func received(_ line: String) {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if json["ready"] as? Bool == true {
            device = json["device"] as? String
            ready?.resume()
            ready = nil
        } else if let id = json["id"] as? Int, let c = waiting.removeValue(forKey: id) {
            c.resume(returning: json)
        }
    }

    private func logged(_ line: String) {
        stderrTail.append(line)
        if stderrTail.count > 12 { stderrTail.removeFirst(stderrTail.count - 12) }
    }

    private func ended(status: Int32) {
        let why = stderrTail.last(where: { !$0.contains("Warning") && !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            ?? "exited with status \(status)"
        ready?.resume(throwing: HelperError.startFailed(why))
        ready = nil
        for (_, c) in waiting { c.resume(throwing: HelperError.conversionFailed(why)) }
        waiting = [:]
        process = nil
        input = nil
        reader?.cancel()
        reader = nil
    }
}

/// Runs setup.sh (downloads and installs the helper) and reports progress.
public enum MyVoiceInstaller {
    public enum Event: Sendable {
        case step(Int, Int, String)
        case finished
        case failed(String)
    }

    public static func install(setupScript: URL, server: URL) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [setupScript.path, MyVoiceHelper.installDirectory.path, server.path]
            var env = ProcessInfo.processInfo.environment
            // Finder-launched apps get a bare PATH; git and curl live here.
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
                    if proc.terminationStatus == 0, MyVoiceHelper.isInstalled {
                        continuation.yield(.finished)
                    } else {
                        let why = tail.last(where: { !$0.contains("Warning") }) ?? "setup exited with status \(proc.terminationStatus)"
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

    /// Deletes the helper and its models.
    public static func remove() throws {
        let dir = MyVoiceHelper.installDirectory
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }
}

/// The last few lines of a stream, safe to append from any thread.
final class LockedLines: @unchecked Sendable {
    private var lines: [String] = []
    private let lock = NSLock()
    func append(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append(line)
        if lines.count > 20 { lines.removeFirst(lines.count - 20) }
    }
    func last(where match: (String) -> Bool) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return lines.last(where: match)
    }
}
#endif
