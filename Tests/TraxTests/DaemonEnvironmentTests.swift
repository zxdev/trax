import Foundation
import Testing
@testable import Trax

/// Runs the real daemon with a throwaway home, a login shell whose profile exports a key, and a stand-in for claude
/// that writes down what it was given.
@Suite struct DaemonEnvironmentTests {
    private func launch(_ options: [String]) async throws -> (env: [String: String], args: [String]) {
        let t = TempDir()
        // The profile puts the stand-in first, so an installed claude can never be started by this test.
        t.write(".zprofile", "export PATH=\"$HOME/bin:$PATH\"\nexport ZT_FROM_PROFILE=leaked\n")
        let claude = t.write("bin/claude", "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$HOME/args\"\nenv > \"$HOME/env.part\"\nmv \"$HOME/env.part\" \"$HOME/env\"\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)

        let daemon = Process()
        daemon.executableURL = Bundle(for: TempDir.self).bundleURL.deletingLastPathComponent().appendingPathComponent("TraxPTYDaemon")
        daemon.arguments = ["--daemon", "s", t.mkdir("proj")] + options + ["--claude-arg", "two words"]
        daemon.environment = ["HOME": t.path, "CFFIXED_USER_HOME": t.path, "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin",
                              "USER": NSUserName(), "ZT_FROM_APP": "leaked", "TRAX_SECRET_ZT_GRANTED": "yes = \"quoted\""]
        daemon.standardOutput = FileHandle.nullDevice; daemon.standardError = FileHandle.nullDevice
        try daemon.run()
        defer { daemon.terminate() }

        let result = t.url.appendingPathComponent("env")
        for _ in 0..<400 where !FileManager.default.fileExists(atPath: result.path) { try await Task.sleep(nanoseconds: 50_000_000) }
        var env: [String: String] = [:]
        for line in try String(contentsOf: result, encoding: .utf8).split(separator: "\n") {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { env[String(pair[0])] = String(pair[1]) }
        }
        let args = try String(contentsOf: t.url.appendingPathComponent("args"), encoding: .utf8).split(separator: "\n").map(String.init)
        return (env, args)
    }

    @Test func anIsolatedSessionGetsNothingFromTheAppOrTheShellProfile() async throws {
        let (env, args) = try await launch(["--scrub-env"])
        #expect(env["ZT_FROM_PROFILE"] == nil, "the login shell's profile put it back")
        #expect(env["ZT_FROM_APP"] == nil)
        #expect(env["ZT_GRANTED"] == "yes = \"quoted\"")                    // a secret the user allowed still arrives, intact
        #expect(!env.keys.contains { $0.hasPrefix("TRAX_SECRET_") })
        #expect(env["PATH"]?.contains("/bin:") == true && env["TERM"] == "xterm-256color" && env["HOME"] != nil)
        #expect(args == ["two words"])
    }

    @Test func anOrdinarySessionStillGetsTheUsersEnvironment() async throws {
        let (env, args) = try await launch([])
        #expect(env["ZT_FROM_PROFILE"] == "leaked" && env["ZT_FROM_APP"] == "leaked")
        #expect(env["ZT_GRANTED"] == "yes = \"quoted\"" && !env.keys.contains { $0.hasPrefix("TRAX_SECRET_") })
        #expect(args == ["two words"])
    }
}
