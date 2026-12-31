import Foundation
import Testing
@testable import Trax

/// A fake home with Claude Code's layout.
private struct Home {
    let tmp = TempDir()
    var claude: ClaudeNotes { ClaudeNotes(home: tmp.url) }

    static func line(_ type: String, _ uuid: String, _ content: Any, cwd: String = "/work/app", extra: [String: Any] = [:]) -> String {
        var o: [String: Any] = ["type": type, "uuid": uuid, "cwd": cwd, "message": ["role": type, "content": content] as [String: Any]]
        o.merge(extra) { $1 }
        return String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]), as: UTF8.self)
    }

    /// `age` in minutes; bigger is older.
    @discardableResult
    func session(_ id: String, _ lines: [String], dir: String = "-work-app", age: Double = 0) -> URL {
        let u = tmp.write(".claude/projects/\(dir)/\(id).jsonl", lines.joined(separator: "\n") + "\n")
        let d = Date(timeIntervalSince1970: 1_800_000_000 - age * 60)
        try? FileManager.default.setAttributes([.creationDate: d, .modificationDate: d], ofItemAtPath: u.path)
        return u
    }
}

@Suite struct TranscriptTalkTests {
    private func parse(_ lines: [String]) -> ClaudeNotes.Talk { ClaudeNotes.parse(Data(lines.joined(separator: "\n").utf8)) }

    @Test func keepsWhatWasSaidAndNothingElse() {
        let t = parse([
            Home.line("user", "1", "<system-reminder>hidden rules</system-reminder>\nPlease fix the socket<system-reminder>more"),
            Home.line("assistant", "2", [["type": "thinking", "thinking": "private"], ["type": "text", "text": "The socket is closed early."],
                                         ["type": "tool_use", "name": "Bash", "input": ["command": "cat secrets.md"]]]),
            Home.line("user", "3", [["type": "tool_result", "tool_use_id": "x", "content": "tool output"]]),
            Home.line("user", "4", "meta", extra: ["isMeta": true]), Home.line("assistant", "5", "aside", extra: ["isSidechain": true]),
            Home.line("user", "6", "summary", extra: ["isCompactSummary": true]),
            #"{"type":"api-request-blob","message":{"content":"system prompt"}}"#, "{broken",
        ])
        #expect(t.messages.map(\.text) == ["Please fix the socket", "The socket is closed early."])
        #expect(t.title == "Please fix the socket" && t.wrote.isEmpty)
    }

    @Test func titlesPreferTheUsersThenClaudesThenTheFirstPrompt() {
        let ask = Home.line("user", "1", String(repeating: "long ", count: 30))
        let ai = #"{"type":"ai-title","aiTitle":"Given","sessionId":"s"}"#, own = #"{"type":"custom-title","customTitle":"Mine","sessionId":"s"}"#
        #expect(parse([ask]).title?.count == 60)
        #expect(parse([ask, ai]).title == "Given")
        #expect(parse([own, ask, ai]).title == "Mine")
        // Someone writing about the record type isn't one.
        #expect(parse([Home.line("user", "1", #"what is "type":"tool_result" and "custom-title","?"#)]).messages.count == 1)
    }

    @Test func notesWhichMarkdownWasWritten() {
        func use(_ tool: String, _ path: String) -> [String: Any] { ["type": "tool_use", "name": tool, "input": ["file_path": path]] }
        #expect(parse([Home.line("assistant", "1", [use("Write", "/a.md"), use("Edit", "/b.md"), use("Read", "/c.md"), use("Write", "/d.swift")])]).wrote == ["/a.md", "/b.md"])
    }
}

@Suite struct ClaudeNotesTests {
    @Test func aForkKeepsOnlyItsOwnMessagesAndLinksToItsParent() throws {
        let h = Home(), shared = [Home.line("user", "u1", "about replication quorum"), Home.line("assistant", "a1", "quorum replication explained")]
        h.session("parent", shared + [Home.line("assistant", "a2", "parent continues")], age: 60)
        h.session("child", shared + [Home.line("assistant", "c2", "child explores")], age: 5)
        h.session("copy", shared, age: 1)                                                   // forked, nothing said yet
        let lib = h.claude.read(ClaudeScope(memories: false))
        #expect(lib.sources.map(\.parts) == [["about replication quorum", "quorum replication explained", "parent continues"], ["child explores"]])
        let ix = ConceptIndex(lib.sources)
        #expect(ix.related(toNote: 1).first?.isLink == true && ix.related(toNote: 1).first?.id == 0)
        #expect(ix.notes[0].name != ix.notes[1].name)                                       // both open with the same words
    }

    @Test func memoriesLinkToTheSessionThatWroteThemEitherWay() throws {
        let h = Home(), id = "11111111-2222-4333-8444-555555555555", dir = h.tmp.path + "/.claude/projects/-work-app/memory"
        h.tmp.write(".claude/projects/-work-app/memory/MEMORY.md", "- [Testing](feedback_testing.md)\n")
        h.tmp.write(".claude/projects/-work-app/memory/feedback_testing.md", "---\nname: testing\ndescription: prefers table tests\nmetadata:\n  originSessionId: \(id)\n---\nUse table tests.")
        h.tmp.write(".claude/projects/-work-app/memory/project_plan.md", "Ship in March.")
        h.session(id, [Home.line("user", "1", "write tests")], age: 9)
        h.session("other", [Home.line("assistant", "2", [["type": "text", "text": "saved"], ["type": "tool_use", "name": "Write", "input": ["file_path": dir + "/project_plan.md"]]])])
        let ix = ConceptIndex(h.claude.read(ClaudeScope()).sources)
        func links(_ n: String) -> Set<String> {
            let i = ix.notes.firstIndex { $0.name == n }!
            return Set(ix.related(toNote: i).filter(\.isLink).map { ix.notes[$0.id].name })
        }
        #expect(links("feedback_testing") == ["app/MEMORY", "write tests"])
        #expect(links("project_plan") == ["Session other"])
        #expect(ix.passageText.contains("prefers table tests"))                             // the description counts
        #expect(ClaudeNotes.origin("---\na: b\n---\noriginSessionId: \(id)") == nil)       // only in the front matter
    }

    @Test func scopeSelectsKindsAndProject() {
        let h = Home(), app = h.tmp.mkdir("app")
        h.session("a", [Home.line("user", "1", "alpha", cwd: app)], dir: "-app")
        h.session("b", [Home.line("user", "2", "beta", cwd: "/work/other")], dir: "-other")
        h.tmp.write("app/CLAUDE.md", "app rules"); h.tmp.write("app/.claude/rules/x.md", "a rule"); h.tmp.write("app/README.md", "not a memory")
        h.tmp.write(".claude/CLAUDE.md", "my rules"); h.tmp.write(".claude/agent-memory/reviewer/MEMORY.md", "agent notes"); h.tmp.write(".claude/plugins/p/README.md", "no")
        let all = h.claude.read(ClaudeScope())
        #expect(all.projects == ["/work/other", app].sorted())
        #expect(Set(ConceptIndex(all.sources).notes.map(\.name)) == ["alpha", "beta", "app/CLAUDE", "x", "user/CLAUDE", "user/MEMORY"])
        #expect(Set(ConceptIndex(h.claude.read(ClaudeScope(project: app)).sources).notes.map(\.name)) == ["alpha", "app/CLAUDE", "x", "user/CLAUDE"])
        #expect(h.claude.read(ClaudeScope(sessions: false)).sources.allSatisfy { $0.kind == .memory })
        #expect(h.claude.read(ClaudeScope(memories: false)).sources.allSatisfy { $0.kind.isSession })
    }

    @Test func worktreesAndSandboxesCountAsTheirProject() throws {
        let h = Home(), sb = Sandbox(id: "s1", source: "/work/app", dir: h.tmp.path + "/.trax/sandboxes/s1")
        h.tmp.write(".trax/sandboxes/s1/meta.json", String(decoding: try JSONEncoder().encode(sb), as: UTF8.self))
        h.session("iso", [Home.line("user", "1", "x", cwd: sb.work)], dir: "-sb")
        h.session("tree", [Home.line("user", "2", "y", cwd: "/wt/b/sub")], dir: "-wt")
        let b = SessionBranch(id: "tree", name: "try it", intent: "", parentID: "p", projectPath: "/work/app", workDir: "/wt/b",
                              worktree: WorktreeInfo(repo: "/work/app", path: "/wt/b", gitBranch: "trax/b"), createdAt: Date())
        let lib = h.claude.read(ClaudeScope(memories: false), branches: BranchIndex([b]))
        #expect(lib.projects == ["/work/app"] && Set(lib.sources.compactMap(\.name)) == ["x", "try it"])
        let renamed = h.claude.read(ClaudeScope(memories: false), branches: BranchIndex([b], names: ["iso": "My name"]))
        #expect(Set(renamed.sources.compactMap(\.name)) == ["My name", "try it"])
    }

    @Test func storedSecretsAreNeverIndexed() {
        let h = Home()
        h.session("a", [Home.line("user", "1", "token hunter2secret here"), Home.line("user", "2", "hunter2secret again"), Home.line("user", "3", "hunter2secret")])
        let ix = ConceptIndex(h.claude.read(ClaudeScope(), redacting: ["TOKEN": "hunter2secret"]).sources)
        #expect(!(ix.passageText + ix.terms.map(\.label) + ix.notes.map(\.name)).contains { $0.contains("hunter2") })
    }

    @Test func rereadingSeesWhatWasAdded() {
        let h = Home(), c = h.claude
        h.session("a", [Home.line("user", "1", "one")], age: 5)
        #expect(c.read(ClaudeScope()).sources[0].parts == ["one"])
        h.session("a", [Home.line("user", "1", "one"), Home.line("user", "2", "two")], age: 1)
        #expect(c.read(ClaudeScope()).sources[0].parts == ["one", "two"])
        #expect(ClaudeNotes(home: h.tmp.url.appendingPathComponent("nowhere")).read(ClaudeScope()).sources.isEmpty)
    }
}

@MainActor @Suite struct GraphOfSessionsTests {
    private func settle(until done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(done())
    }

    @Test func findRelatedOpensTheMapWithTheSessionSelected() async throws {
        let h = Home(), about = "replication quorum conflict. quorum replication. conflict resolution"
        h.session("a", [Home.line("user", "1", "first"), Home.line("assistant", "2", about)], age: 9)
        h.session("b", [Home.line("user", "3", "second"), Home.line("assistant", "4", about)], dir: "-work-other", age: 5)
        h.session("c", [Home.line("user", "5", "sourdough"), Home.line("assistant", "6", "flour and oven")], age: 1)
        let m = GraphModel(defaults: TempDefaults(), home: h.tmp.url)
        m.show(session: "a")
        try await settle { !m.map.positions.isEmpty }
        #expect(m.mode == .notes && m.selection.map(m.name(of:)) == "first" && m.title == "Sessions and Memories")
        #expect(m.graph.nodes.map(\.label).sorted() == ["first", "second"])

        m.show(session: "b")                                                // already loaded: selects, and re-reads quietly
        #expect(m.selection.map(m.name(of:)) == "second")
        try await settle { !m.busy && !m.map.positions.isEmpty }
        #expect(m.selection.map(m.name(of:)) == "second")

        m.show(session: "missing")
        try await settle { !m.busy }
        #expect(m.selection == nil)
        m.open(.claude(ClaudeScope())); m.show(session: "zzz")              // still reading: starts again with that one wanted
        try await settle { m.notice != nil }
        #expect(!m.busy && m.index != nil)
    }
}
