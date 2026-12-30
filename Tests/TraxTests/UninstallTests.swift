import Foundation
import Testing

/// Runs the real script against a throwaway home and install folder. `defaults` is replaced by a stand-in, because the
/// real one would reach the user's own preferences whatever HOME says.
@Suite struct UninstallTests {
    private final class World {
        let tmp = TempDir()
        var session: Process?
        var app: String { tmp.path + "/Apps/Trax.app" }
        var worktree: String { tmp.path + "/home/.trax/worktrees/w" }

        init() throws {
            let stub = tmp.write("stub/defaults", "#!/bin/sh\n[ \"$1\" = read ] && echo dev.zxdev.trax\nexit 0\n")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
            _ = tmp.mkdir("Apps/Trax.app/Contents/MacOS")
            tmp.write("home/.trax/worktrees/w/a.txt", "saved\n")
            try run("/usr/bin/git", ["init", "-q"], in: worktree)
            try run("/usr/bin/git", ["add", "-A"], in: worktree)
            try run("/usr/bin/git", ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "init"], in: worktree)
        }
        deinit { session?.terminate() }

        /// A process that looks like one of the app's daemons and runs `onStop` when it is told to stop.
        func startSession(onStop: String, fromTheApp: Bool = false) async throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            // From the app: a parent that looks like Trax itself, which has the daemon as its child.
            let start = "exec -a \"$0\" /bin/bash -c \"$1\""
            p.arguments = ["-c", fromTheApp ? "(\(start)) & exec -a \"$2\" /bin/sleep 30" : start, app + "/Contents/MacOS/TraxPTYDaemon",
                           "trap '\(onStop); exit 0' TERM; echo > '\(tmp.path)/ready'; while :; do sleep 0.1; done", app + "/Contents/MacOS/Trax"]
            try p.run()
            session = p
            for _ in 0..<100 where !exists(tmp.path + "/ready") { try await Task.sleep(nanoseconds: 50_000_000) }
            #expect(exists(tmp.path + "/ready"))
        }

        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/uninstall.sh")
        var environment: [String: String] {
            ["HOME": tmp.path + "/home", "INSTALL_DIR": tmp.path + "/Apps", "PATH": tmp.path + "/stub:/usr/bin:/bin"]
        }

        func purge() throws -> (status: Int32, output: String) {
            let p = Process(), out = Pipe()
            p.executableURL = script
            p.arguments = ["--purge", "--yes"]
            p.environment = environment
            p.standardOutput = out; p.standardError = out
            try p.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return (p.terminationStatus, text)
        }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    }

    @Test func purgeKeepsWorkASessionSavesWhileItIsStopping() async throws {
        let w = try World()
        try await w.startSession(onStop: "echo unsaved > \(w.worktree)/late.txt")
        let (status, output) = try w.purge()
        #expect(status != 0, "\(output)")
        #expect(w.exists(w.worktree + "/late.txt"), "the work was deleted: \(output)")
        #expect(w.exists(w.app) && output.contains("nothing was removed"))
    }

    @Test func purgeRemovesEverythingOnceSessionsHaveStopped() async throws {
        let w = try World()
        try await w.startSession(onStop: ":")
        let (status, output) = try w.purge()
        #expect(status == 0, "\(output)")
        #expect(!w.exists(w.app) && !w.exists(w.tmp.path + "/home/.trax"))
        #expect(w.session?.isRunning == false)
    }

    @Test func purgeQuitsTheAppBeforeItsSessions() async throws {
        let w = try World()
        try await w.startSession(onStop: "echo unsaved > \(w.worktree)/late.txt", fromTheApp: true)
        let (status, output) = try w.purge()
        #expect(status != 0 && w.exists(w.worktree + "/late.txt") && output.contains("nothing was removed"), "\(output)")
        #expect(!output.contains("still running"), "\(output)")
        #expect(w.session?.isRunning == false)
    }

    /// Stopping its own session would end the script halfway.
    @Test func purgeRefusesToRunInsideASession() async throws {
        let w = try World()
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "exec -a \"$0\" /bin/bash -c '\"$0\" --purge --yes; exit $?' \"$1\"", w.app + "/Contents/MacOS/TraxPTYDaemon", w.script.path]
        p.environment = w.environment
        p.standardOutput = out; p.standardError = out
        try p.run()
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        #expect(p.terminationStatus != 0 && output.contains("inside a Trax session"), "\(output)")
        #expect(w.exists(w.app) && w.exists(w.worktree))
    }

    @Test func purgeStillRefusesUnsavedWorkUpFront() async throws {
        let w = try World()
        try await w.startSession(onStop: ":")
        w.tmp.write("home/.trax/worktrees/w/new.txt", "unsaved\n")
        let (status, output) = try w.purge()
        #expect(status != 0 && w.exists(w.worktree + "/new.txt") && w.exists(w.app), "\(output)")
        #expect(w.session?.isRunning == true)                                 // nothing was stopped either
    }
}
