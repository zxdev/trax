import Foundation
import Testing
@testable import Trax

@Suite struct IsolationTests {
    /// A fake HOME plus a project outside it.
    private struct Env {
        let tmp = TempDir()
        var home: URL { tmp.url.appendingPathComponent("home") }
        var homePath: String { home.path }
        let project: String
        init() {
            _ = tmp.mkdir("home")
            project = tmp.mkdir("proj")
            tmp.write("proj/a.txt", "hello\n"); tmp.write("proj/sub/b.txt", "nested\n")
        }
    }

    private func settings(_ sb: Sandbox) throws -> (obj: [String: Any], fs: [String: [String]], deny: [String]) {
        let obj = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: sb.settings))) as? [String: Any])
        let fs = try #require((obj["sandbox"] as? [String: Any])?["filesystem"] as? [String: [String]])
        let deny = try #require((obj["permissions"] as? [String: [String]])?["deny"])
        return (obj, fs, deny)
    }

    @Test(arguments: ["home", "parent", "root", "inside-trax", "missing"])
    func refusesUnsafeSources(kind: String) {
        let e = Env()
        let path: String
        switch kind {
        case "home": path = e.homePath
        case "parent": path = e.tmp.path                       // contains home
        case "root": path = "/"
        case "inside-trax": path = e.tmp.mkdir("home/.trax/x")
        default: path = e.tmp.path + "/nope"
        }
        #expect(throws: (any Error).self) { try Isolation.prepare(project: path, instructions: "i", home: e.home) }
        #expect(!FileManager.default.fileExists(atPath: e.homePath + "/.trax/sandboxes"))     // nothing left behind
    }

    @Test func clonesProjectWithoutTouchingTheOriginal() throws {
        let e = Env()
        let sb = try Isolation.prepare(project: e.project, instructions: "# rules\n", home: e.home)
        #expect(try String(contentsOfFile: sb.work + "/a.txt", encoding: .utf8) == "hello\n")
        #expect(FileManager.default.fileExists(atPath: sb.work + "/sub/b.txt"))
        try "CHANGED\n".write(toFile: sb.work + "/a.txt", atomically: true, encoding: .utf8)
        #expect(try String(contentsOfFile: e.project + "/a.txt", encoding: .utf8) == "hello\n")
        #expect(try String(contentsOfFile: sb.instructions, encoding: .utf8) == "# rules\n")
        let mode = (try FileManager.default.attributesOfItem(atPath: sb.dir)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o700)
        #expect(Isolation.load(id: sb.id, home: e.home) == sb)
    }

    @Test func settingsMakeTheSessionBlindToOtherSessions() throws {
        let e = Env()
        let sb = try Isolation.prepare(project: e.project, instructions: "i", home: e.home)
        let (obj, fs, deny) = try settings(sb)
        let sandbox = try #require(obj["sandbox"] as? [String: Any])
        #expect(sandbox["enabled"] as? Bool == true)
        #expect(sandbox["allowUnsandboxedCommands"] as? Bool == false)

        for p in ["/.claude/projects", "/.claude/sessions", "/.claude/history.jsonl", "/.claude/file-history", "/.claude/session-env", "/.trax",
                  "/.claude/plans", "/.claude/paste-cache", "/.claude/debug", "/.claude/backups", "/.claude.json", "/.claude.json.backup"] {
            #expect(fs["denyRead"]?.contains(e.homePath + p) == true, "denyRead should cover \(p)")
        }
        // Whatever of Claude's a command can't read, the Read tool can't either.
        for path in try #require(fs["denyRead"]) where path.hasPrefix(e.homePath + "/.claude") {
            let rel = path.dropFirst(e.homePath.count + 1)
            #expect(deny.contains("Read(~/\(rel)/**)") || deny.contains("Read(~/\(rel))"), "the Read tool can still open \(rel)")
        }
        #expect(fs["denyRead"]?.contains("/private/tmp/cc-socks") == true)              // peer-messaging sockets
        let own = Isolation.transcriptDir(forWorkDir: sb.work, home: e.homePath)
        #expect(fs["allowRead"] == [own, sb.dir])                                       // only its own transcript + sandbox
        #expect(deny.contains("Read(~/.claude/projects/**)") && deny.contains("Read(~/.claude/sessions/**)"))
        #expect(fs["denyWrite"]?.contains(sb.source) == true)                           // the original is never writable
        #expect(deny.contains { $0.hasPrefix("Edit(/") && $0.contains(sb.source) })
        #expect(!deny.contains { $0.hasPrefix("Write(") })                              // Write() isn't a valid rule; Edit() covers it
    }

    /// A Read deny also stops writes, so with ~/.claude/plans blocked plan mode needs somewhere else to put its plan.
    @Test func plansAreKeptInTheClone() throws {
        let e = Env()
        let sb = try Isolation.prepare(project: e.project, instructions: "i", home: e.home)
        let (obj, _, deny) = try settings(sb)
        let plans = try #require(obj["plansDirectory"] as? String)
        #expect(plans.hasPrefix("./") && !plans.contains(".."))           // Claude ignores a folder outside the project
        #expect(!deny.contains { $0.hasPrefix("Read(./") })
    }

    @Test func doesNotDenyItsOwnWorkingDirectory() throws {
        // Regression: a blanket Read(~/.trax/**) also blocked the Write/Edit tools in the session's own clone.
        let e = Env()
        let a = try Isolation.prepare(project: e.project, instructions: "i", id: "alpha", home: e.home)
        let (_, _, denyA) = try settings(a)
        #expect(!denyA.contains("Read(~/.trax/**)"))
        #expect(!denyA.contains { $0.contains("sandboxes/alpha") })
        #expect(denyA.contains("Read(~/.trax/keystore.json)") && denyA.contains("Read(~/.trax/branches.json)") && denyA.contains("Read(~/.trax/names.json)") && denyA.contains("Read(~/.trax/worktrees/**)")
                && denyA.contains("Read(~/.trax/sockets/**)"))

        // A second sandbox is hidden from the first when the first is (re)launched, and vice versa.
        let b = try Isolation.prepare(project: e.project, instructions: "i", id: "beta", home: e.home)
        let (_, _, denyB) = try settings(b)
        #expect(denyB.contains("Read(~/.trax/sandboxes/alpha/**)"))
        #expect(!denyB.contains { $0.contains("sandboxes/beta") })
        try Isolation.writeSettings(a, home: e.home)
        #expect(try settings(a).deny.contains("Read(~/.trax/sandboxes/beta/**)"))
    }

    @Test func peerToolsAreDisallowed() {
        let sb = Sandbox(id: "x", source: "/p", dir: "/d")
        let args = Isolation.claudeArguments(for: sb)
        #expect(args.contains("--disallowedTools"))
        #expect(args[args.firstIndex(of: "--disallowedTools")! + 1] == "ListAgents,SendMessage")
        #expect(args[args.firstIndex(of: "--settings")! + 1] == "/d/settings.json")
    }

    @Test func deniesWritesToBothSpellingsOfASymlinkedSource() throws {
        // Regression: /tmp is a symlink to /private/tmp; the kernel matches the resolved path.
        let base = "/private/tmp/trax-test-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: base + "/proj", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        let e = Env()
        let given = "/tmp/" + base.dropFirst("/private/tmp/".count) + "/proj"
        let sb = try Isolation.prepare(project: given, instructions: "i", home: e.home)
        let (_, fs, _) = try settings(sb)
        #expect(sb.source == given)                                  // kept exactly as given, so sessions group together
        #expect(fs["denyWrite"]?.contains(given) == true)
        #expect(fs["denyWrite"]?.contains(base + "/proj") == true)
    }

    @Test func discardIsConfinedToTheSandboxRoot() throws {
        let e = Env()
        let sb = try Isolation.prepare(project: e.project, instructions: "i", home: e.home)
        #expect(throws: (any Error).self) { try Isolation.discard(Sandbox(id: "..", source: "", dir: e.homePath + "/.trax/sandboxes/.."), home: e.home) }
        #expect(throws: (any Error).self) { try Isolation.discard(Sandbox(id: "x", source: "", dir: e.project), home: e.home) }
        try Isolation.discard(sb, home: e.home)
        #expect(!FileManager.default.fileExists(atPath: sb.dir))
        #expect(FileManager.default.fileExists(atPath: e.project + "/a.txt"))
    }

    /// Writes a conversation for `sb` where claude would, and returns its folder.
    private func converse(_ sb: Sandbox, _ e: Env) -> String {
        let dir = Isolation.transcriptDir(forWorkDir: sb.work, home: e.homePath), rel = String(dir.dropFirst(e.tmp.path.count + 1))
        e.tmp.write(rel + "/one.jsonl", "{}\n"); e.tmp.write(rel + "/one/subagents/agent.jsonl", "{}\n")
        return dir
    }

    @Test func discardDeletesOnlyItsOwnConversations() throws {
        let e = Env(), fm = FileManager.default
        let a = try Isolation.prepare(project: e.project, instructions: "i", id: "alpha", home: e.home)
        let b = try Isolation.prepare(project: e.project, instructions: "i", id: "alpha-2", home: e.home)
        let mine = converse(a, e), other = converse(b, e)
        e.tmp.write("home/.claude/projects/-some-project/real.jsonl", "{}\n")
        try Isolation.discard(a, home: e.home)
        #expect(!fm.fileExists(atPath: a.dir) && !fm.fileExists(atPath: mine))
        #expect(fm.fileExists(atPath: b.dir) && fm.fileExists(atPath: other + "/one.jsonl"))
        #expect(fm.fileExists(atPath: e.homePath + "/.claude/projects/-some-project/real.jsonl"))
    }

    /// A refused or failed discard has to leave the conversation: its sidebar row is the only way to try again.
    @Test func conversationSurvivesAFailedDiscard() throws {
        let e = Env(), fm = FileManager.default
        let sb = try Isolation.prepare(project: e.project, instructions: "i", home: e.home)
        let dir = converse(sb, e), locked = sb.work + "/sub"
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked)               // a read-only folder, as Go's module cache has
        #expect(throws: (any Error).self) { try Isolation.discard(sb, home: e.home) }
        #expect(fm.fileExists(atPath: dir + "/one.jsonl"))
        #expect(Isolation.load(id: sb.id, home: e.home) == sb)                               // so the row stays in the sidebar
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked)
        try Isolation.discard(sb, home: e.home)
        #expect(!fm.fileExists(atPath: sb.dir) && !fm.fileExists(atPath: dir))
    }

    @Test func transcriptDirIsOneFlatSegment() {
        let d = Isolation.transcriptDir(forWorkDir: "/Users/me/.trax/sandboxes/a-1/work", home: "/Users/me")
        #expect(d == "/Users/me/.claude/projects/-Users-me--trax-sandboxes-a-1-work")
    }
}
