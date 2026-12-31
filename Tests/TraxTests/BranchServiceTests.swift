import Foundation
import Testing
@testable import Trax

private func session(_ claudeID: String?, dir: String = "/p", branch: SessionBranch? = nil, id: String? = nil, isolated: Bool = false,
                     shell: Bool = false) -> ClaudeSession {
    ClaudeSession(id: id ?? "hist:\(claudeID ?? "none")", title: claudeID ?? "x", projectPath: dir, gitBranch: "main", status: .idle,
                  kind: .history, claudeSessionId: claudeID, usage: TokenUsage(), runs: [], lastUpdated: Date(),
                  isolated: isolated, isShell: shell, transcriptPath: claudeID.map { "/t/\($0).jsonl" }, branch: branch)
}
private func branch(_ id: String, of parent: String, worktree: String? = nil) -> SessionBranch {
    SessionBranch(id: id, name: id, intent: "", parentID: parent, projectPath: "/p", workDir: worktree ?? "/p",
                  worktree: worktree.map { WorktreeInfo(repo: "/p", path: $0, gitBranch: "trax/\(id)") }, createdAt: Date())
}

@Suite struct BranchTreeTests {
    @Test func branchesFollowTheirParent() {
        let list = [session("c2", branch: branch("c2", of: "c1")), session("x"), session("c1", branch: branch("c1", of: "root")), session("root")]
        let out = BranchTree.arrange(list)
        #expect(out.map(\.claudeSessionId) == ["x", "root", "c1", "c2"])
        #expect(out.map(\.depth) == [0, 0, 1, 2])
    }

    @Test func orphansAndCyclesAreNeverLost() {
        #expect(BranchTree.arrange([session("c", branch: branch("c", of: "gone")), session("a")]).map(\.depth) == [0, 0])
        let cycle = [session("a", branch: branch("a", of: "b")), session("b", branch: branch("b", of: "a")), session("s", branch: branch("s", of: "s")), session(nil, shell: true)]
        #expect(Set(BranchTree.arrange(cycle).map(\.id)) == Set(cycle.map(\.id)))
    }

    @Test func worktreesMapToTheirProjectByWholePathComponent() {
        let i = BranchIndex([branch("a", of: "r", worktree: "/w/one")])
        #expect(i.owner(of: "/w/one")?.id == "a" && i.owner(of: "/w/one/sub")?.id == "a")
        #expect(i.owner(of: "/w/one-more") == nil && i.owner(of: "/p") == nil)
    }
}

@Suite struct WorktreeTests {
    private struct Env {
        let tmp = TempDir()
        var home: URL { tmp.url.appendingPathComponent("home") }
        let repo: String
        init() throws {
            _ = tmp.mkdir("home")
            repo = tmp.mkdir("repo")
            try git(["init", "-q", "-b", "main"])
            tmp.write("repo/.gitignore", "ignored.txt\n"); tmp.write("repo/a.txt", "v1\n"); tmp.write("repo/sub/b.txt", "b1\n")
            try git(["add", "-A"]); try git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "one"])
        }
        @discardableResult func git(_ a: [String]) throws -> String { try run("/usr/bin/git", a, in: repo) }
        func read(_ p: String) -> String? { try? String(contentsOfFile: p, encoding: .utf8) }
    }

    @Test func carriesUncommittedWorkAndLeavesTheParentAlone() throws {
        let e = try Env()
        e.tmp.write("repo/a.txt", "edited\n"); e.tmp.write("repo/new dir/ü.txt", "new\n"); e.tmp.write("repo/ignored.txt", "secret\n")
        e.tmp.write("repo/staged.txt", "staged\n"); try e.git(["add", "staged.txt"])
        let before = try e.git(["status", "--porcelain"])
        let (w, dir) = try Worktrees.create(from: e.repo, name: "Try X!", id: "0123456789", home: e.home)
        #expect(dir == w.path && w.gitBranch == "trax/try-x")
        #expect(e.read(dir + "/a.txt") == "edited\n" && e.read(dir + "/new dir/ü.txt") == "new\n" && e.read(dir + "/staged.txt") == "staged\n")
        #expect(e.read(dir + "/ignored.txt") == nil)
        #expect(try e.git(["status", "--porcelain"]) == before)
        #expect(try e.git(["stash", "list"]) == "" && e.git(["branch", "--show-current"]) == "main")
        // Editing the branch's copy doesn't reach the parent.
        try "branch\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        #expect(e.read(e.repo + "/a.txt") == "edited\n")
    }

    @Test func keepsTheSubdirectoryAndAvoidsNameClashes() throws {
        let e = try Env()
        let (w1, d1) = try Worktrees.create(from: e.repo + "/sub", name: "x", id: "aaaaaaaa1", home: e.home)
        #expect(d1 == w1.path + "/sub" && e.read(d1 + "/b.txt") == "b1\n")
        let (w2, _) = try Worktrees.create(from: e.repo, name: "x", id: "bbbbbbbb1", home: e.home)
        #expect(w2.gitBranch == "trax/x-bbbbbbbb" && w2.path != w1.path)
    }

    @Test func removeRefusesUnsavedWorkAndKeepsTheGitBranch() throws {
        let e = try Env()
        let (w, dir) = try Worktrees.create(from: e.repo, name: "x", id: "aaaaaaaa1", home: e.home)
        try "unsaved\n".write(toFile: dir + "/u.txt", atomically: true, encoding: .utf8)
        #expect(throws: BranchError.self) { try Worktrees.remove(w) }
        #expect(e.read(dir + "/u.txt") == "unsaved\n")
        #expect(Worktrees.summary(w) == "0 commits not in the parent, 1 uncommitted file")
        try FileManager.default.removeItem(atPath: dir + "/u.txt")
        try Worktrees.remove(w)
        #expect(!FileManager.default.fileExists(atPath: w.path))
        #expect(try e.git(["branch", "--list", "trax/x"]).contains("trax/x"))
    }

    @Test func aBranchOfABranchOutlivesItsParentWorktree() throws {
        let e = try Env()
        let (w1, d1) = try Worktrees.create(from: e.repo, name: "one", id: "aaaaaaaa1", home: e.home)
        let (w2, _) = try Worktrees.create(from: d1, name: "two", id: "bbbbbbbb1", home: e.home)
        try Worktrees.remove(w1)
        try Worktrees.remove(w2)
        #expect(!FileManager.default.fileExists(atPath: w2.path))
    }

    @Test func refusesUnsuitableFolders() throws {
        let e = try Env()
        #expect(Worktrees.repository(of: e.tmp.mkdir("plain"), home: e.home) == nil)
        let empty = e.tmp.mkdir("empty"); try run("/usr/bin/git", ["init", "-q"], in: empty)
        #expect(Worktrees.repository(of: empty, home: e.home) == nil)                                   // no commit
        #expect(Worktrees.repository(of: e.repo, home: URL(fileURLWithPath: e.repo + "/sub")) == nil)   // contains home
        #expect(Worktrees.repository(of: e.repo, home: e.home)?.hasSuffix(e.repo) == true)      // git resolves /tmp to /private/tmp
    }
}

@MainActor @Suite struct BranchServiceTests {
    private struct Env {
        let tmp = TempDir()
        var home: URL { tmp.url }
        func transcript(_ id: String, _ replies: [String], extra: String? = nil) {
            var lines = replies.map { TranscriptTextTests.line("assistant", $0, "reply \($0)") }
            if let extra { lines.append(TranscriptTextTests.line("user", "x", extra)) }
            tmp.write(".claude/projects/-p/\(id).jsonl", lines.joined(separator: "\n"))
        }
    }

    /// Answers extraction requests from a script, and records what was asked.
    private final class FakeClaude: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var asked: [String] = []
        let answers: [String: String]
        init(_ a: [String: String]) { answers = a }
        @Sendable func run(_ args: [String], _ input: String, _ dir: String) async throws -> Data {
            let id = args[args.firstIndex(of: "--resume")! + 1]
            let key = args.firstIndex(of: "--resume-session-at").map { id + "@" + args[$0 + 1] } ?? id
            lock.withLock { asked.append(key) }
            return Data(#"{"is_error":false,"structured_output":{"withdrawn":[],"records":[\#(answers[key] ?? "")]}}"#.utf8)
        }
    }
    private func raw(_ id: String, _ topic: String, _ s: String) -> String {
        #"{"id":"\#(id)","kind":"fact","topic":"\#(topic)","statement":"\#(s)","rationale":"","quotes":[]}"#
    }

    @Test func forkIsSavedAndReloaded() async throws {
        let e = Env(), s = BranchService(home: e.home)
        let b = try await s.fork(session("P"), name: " -- my  idea ", intent: " why ", worktree: false)
        #expect(b.name == "my idea" && b.intent == "why" && b.parentID == "P" && b.workDir == "/p" && UUID(uuidString: b.id) != nil)
        #expect(BranchService.forkArguments(b) == ["--fork-session", "--session-id", b.id, "--name", "my idea"])
        #expect(BranchService(home: e.home).branches.map(\.id) == [b.id])
        let mode = try FileManager.default.attributesOfItem(atPath: e.home.path + "/.trax/branches.json")[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test func shellsIsolatedAndUnsavedSessionsCannotBeForked() {
        #expect(BranchService.canFork(session("P")))
        #expect(!BranchService.canFork(session(nil)) && !BranchService.canFork(session("P", isolated: true)) && !BranchService.canFork(session("P", shell: true)))
    }

    @Test func renamingAForkIsRemembered() async throws {
        let e = Env(), s = BranchService(home: e.home)
        let b = try await s.fork(session("P"), name: "first", intent: "", worktree: false)
        try s.rename(b, to: " second  name ")
        #expect(s.branches.map(\.name) == ["second name"])
        #expect(BranchIndex(BranchService(home: e.home).branches).name(of: b.id) == "second name")
    }

    @Test func anUnreadableStoreIsNotOverwritten() async throws {
        let e = Env()
        e.tmp.write(".trax/branches.json", "{ not json")
        let s = BranchService(home: e.home)
        #expect(s.loadError != nil)
        await #expect(throws: BranchError.self) { try await s.fork(session("P"), name: "x", intent: "", worktree: false) }
        #expect(try String(contentsOf: e.home.appendingPathComponent(".trax/branches.json"), encoding: .utf8) == "{ not json")
    }

    @Test func planComparesBothSidesAgainstTheForkPoint() async throws {
        let e = Env(), s = BranchService(home: e.home)
        let b = try await s.fork(session("P"), name: "x", intent: "", worktree: false)
        e.transcript("P", ["a1", "a2", "p3"]); e.transcript(b.id, ["a1", "a2", "c3"])
        let fake = FakeClaude(["P@a2": raw("new-1", "db", "sqlite"), "P": raw("new-1", "port", "80"), b.id: raw("new-1", "speed", "fast")])
        let plan = try await s.plan(b, redacting: [:], progress: { _ in }, run: fake.run)
        #expect(Set(fake.asked) == ["P@a2", "P", b.id] && fake.asked.first == "P@a2")
        #expect(plan.result.incoming.map(\.statement) == ["fast"] && plan.result.conflicts.isEmpty)
        #expect(plan.agreed.map(\.statement) == ["sqlite", "fast"])
    }

    @Test func anUnchangedParentIsNotAskedAndAnUnchangedBranchIsRefused() async throws {
        let e = Env(), s = BranchService(home: e.home)
        let b = try await s.fork(session("P"), name: "x", intent: "", worktree: false)
        e.transcript("P", ["a1"]); e.transcript(b.id, ["a1", "c2"])
        let fake = FakeClaude([:])
        _ = try await s.plan(b, redacting: [:], progress: { _ in }, run: fake.run)
        #expect(fake.asked == ["P@a1", b.id])
        e.transcript(b.id, ["a1"])
        await #expect(throws: BranchError.self) { try await s.plan(b, redacting: [:], progress: { _ in }, run: fake.run) }
    }

    @Test func aSecondMergeBuildsOnTheFirstOnlyIfTheNoteWasSent() async throws {
        let e = Env(), s = BranchService(home: e.home)
        let b = try await s.fork(session("P"), name: "x", intent: "", worktree: false)
        e.transcript("P", ["a1"]); e.transcript(b.id, ["a1", "c2"])
        let first = try await s.plan(b, redacting: [:], progress: { _ in }, run: FakeClaude([b.id: raw("new-1", "speed", "fast")]).run)
        try s.recordMerge(first)
        let merged = try #require(s.branches.first)
        #expect(merged.status == .merged && merged.lastMerge?.id == first.id)

        // Pasted but never submitted: still measured from the fork.
        let unsent = FakeClaude([b.id: raw("new-1", "speed", "fast")])
        #expect(try await s.plan(merged, redacting: [:], progress: { _ in }, run: unsent.run).result.incoming.count == 1)
        #expect(unsent.asked.contains("P@a1"))

        // Submitted: only what is new since then.
        e.transcript("P", ["a1", "p2"], extra: "note \(MergeNote.marker(first.id))")
        let sent = FakeClaude([b.id: raw("new-1", "size", "small")])
        #expect(try await s.plan(merged, redacting: [:], progress: { _ in }, run: sent.run).result.incoming.map(\.statement) == ["small"])
        #expect(!sent.asked.contains("P@a1"))
    }
}
