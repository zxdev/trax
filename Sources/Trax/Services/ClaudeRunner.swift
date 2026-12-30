import Foundation

/// Runs `claude -p` through the user's login shell (as the daemon does, so PATH matches their terminal) and returns stdout.
/// Cancelling the task, or the timeout, terminates it.
final class ClaudeRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopped: BranchError?

    static func run(_ arguments: [String], input: String, in dir: String, timeout: TimeInterval = 600) async throws -> Data {
        let r = ClaudeRunner()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
                // A GCD thread: this blocks for as long as Claude thinks, which would starve Swift's own small pool.
                DispatchQueue.global(qos: .userInitiated).async {
                    c.resume(with: Result { try r.launch(arguments, input: input, in: dir, timeout: timeout) })
                }
            }
        } onCancel: { r.stop(.cancelled) }
    }

    private func stop(_ why: BranchError) {
        lock.lock(); defer { lock.unlock() }
        if stopped == nil { stopped = why }
        if let process, process.isRunning { process.terminate() }
    }

    private func reason() -> BranchError? { lock.lock(); defer { lock.unlock() }; return stopped }

    /// An open temporary file that is already unlinked, so nothing is left behind.
    private static func scratch(_ text: String = "") throws -> FileHandle {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trax-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw BranchError.claude("couldn't create a temporary file")
        }
        defer { try? FileManager.default.removeItem(at: url) }
        return try FileHandle(forUpdating: url)
    }

    private func launch(_ arguments: [String], input: String, in dir: String, timeout: TimeInterval) throws -> Data {
        let home = NSHomeDirectory()
        // Strip what would make claude think it is a child of another session (see the daemon).
        var env = ProcessInfo.processInfo.environment.filter { k, _ in
            k != "CLAUDECODE" && k != "CLAUDE_PID" && k != "CLAUDE_CODE_ENTRYPOINT"
                && !["CLAUDE_CODE_CHILD_", "CLAUDE_CODE_MESSAGING_", "CLAUDE_CODE_SESSION_"].contains(where: k.hasPrefix)
        }
        env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: env["SHELL"] ?? "/bin/zsh")
        p.arguments = ["-l", "-c", "exec claude \"$@\"", "claude"] + arguments
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: FileManager.default.fileExists(atPath: dir) ? dir : home)
        // Files, not pipes, for stdin and stderr: no SIGPIPE if claude exits early, and no deadlock on a chatty stderr.
        let stdin = try Self.scratch(input), stderr = try Self.scratch(), out = Pipe()
        p.standardInput = stdin; p.standardOutput = out; p.standardError = stderr

        lock.lock()
        if let stopped { lock.unlock(); throw stopped }
        do { try p.run() } catch { lock.unlock(); throw BranchError.claude(error.localizedDescription) }
        process = p
        lock.unlock()
        let timer = DispatchWorkItem { [weak self] in self?.stop(.timedOut) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()

        if let why = reason() { throw why }
        guard p.terminationStatus == 0 else {
            // With --output-format json a failed run still explains itself on stdout.
            try? stderr.seek(toOffset: 0)
            let e = String(decoding: (try? stderr.readToEnd()) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let o = data.split(separator: 0x0A).last.flatMap { (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any] }
            throw BranchError.claude(o?["result"] as? String ?? (e.isEmpty ? "exited with status \(p.terminationStatus)" : String(e.suffix(600))))
        }
        return data
    }
}
