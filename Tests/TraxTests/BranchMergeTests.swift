import Foundation
import Testing
@testable import Trax

private func rec(_ id: String, _ statement: String, topic: String = "t", kind: RecordKind = .decision, why: String = "",
                 quotes: [String] = []) -> MergeRecord {
    MergeRecord(id: id, kind: kind, topic: topic, statement: statement, rationale: why,
                sources: quotes.map { SourceRef(sessionID: "s", quote: $0) })
}
private func side(_ r: [MergeRecord], withdrawn: Set<String> = []) -> ExtractedState { ExtractedState(records: r, withdrawn: withdrawn) }
private func sampleBranch(worktree: WorktreeInfo? = nil) -> SessionBranch {
    SessionBranch(id: "child", name: "try-x", intent: "is x faster", parentID: "parent", projectPath: "/p", workDir: "/p",
                  worktree: worktree, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
}

@Suite struct ThreeWayMergeTests {
    let base = [rec("1", "use sqlite", topic: "storage"), rec("2", "port 80", topic: "port")]

    @Test func recordsNobodyMentionsAreNeverDeleted() {
        // A model that forgets a record must not remove it.
        #expect(ThreeWayMerge.merge(base: base, parent: side([]), branch: side([])).isEmpty)
        #expect(ClaudeExtractor.fullState(base: base, side([])) == base)
    }

    @Test func onlyTheBranchsOwnChangesAreIncoming() {
        let r = ThreeWayMerge.merge(base: base, parent: side([rec("2", "port 81", topic: "port")]),
                                    branch: side([rec("1", "use flat files", topic: "storage"), rec("n", "3x faster", topic: "speed", kind: .fact)]))
        #expect(r.incoming.map(\.statement) == ["use flat files", "3x faster"])
        #expect(r.conflicts.isEmpty && r.withdrawn.isEmpty)
    }

    @Test func differentEditsConflictAndIdenticalOnesDoNot() {
        let a = rec("1", "use lmdb", topic: "storage"), b = rec("1", "use flat files", topic: "storage")
        let r = ThreeWayMerge.merge(base: base, parent: side([a]), branch: side([b]))
        #expect(r.conflicts.map(\.reason) == [.bothChanged])
        #expect(r.conflicts[0].base == base[0] && r.conflicts[0].parent == [a] && r.conflicts[0].branch == [b])
        #expect(ThreeWayMerge.merge(base: base, parent: side([a]), branch: side([a])).isEmpty)
    }

    @Test func withdrawalsPropagateUnlessTheOtherSideChangedIt() {
        #expect(ThreeWayMerge.merge(base: base, parent: side([]), branch: side([], withdrawn: ["1"])).withdrawn == [base[0]])
        let edited = rec("1", "use lmdb", topic: "storage")
        #expect(ThreeWayMerge.merge(base: base, parent: side([edited]), branch: side([], withdrawn: ["1"])).conflicts.map(\.reason) == [.changedAndWithdrawn])
        #expect(ThreeWayMerge.merge(base: base, parent: side([], withdrawn: ["1"]), branch: side([edited])).conflicts.map(\.reason) == [.changedAndWithdrawn])
        #expect(ThreeWayMerge.merge(base: base, parent: side([], withdrawn: ["1"]), branch: side([])).isEmpty)
    }

    @Test func newRecordsOnOneTopicConflict() {
        let r = ThreeWayMerge.merge(base: [], parent: side([rec("a", "retry 3 times", topic: "Retry Policy")]),
                                    branch: side([rec("b", "retry 5 times", topic: "retry-policy"), rec("c", "x", topic: "retry-policy", kind: .fact)]))
        #expect(r.conflicts.count == 1 && r.conflicts[0].reason == .sameTopic)
        #expect(r.incoming.map(\.id) == ["c"])                  // same topic, different kind
        #expect(ThreeWayMerge.merge(base: [], parent: side([rec("a", "same")]), branch: side([rec("b", "same")])).isEmpty)
    }

    @Test func severalNewRecordsOnATopicAreAllKept() {
        let r = ThreeWayMerge.merge(base: [], parent: side([]), branch: side([rec("a", "one"), rec("b", "two"), rec("c", "three")]))
        #expect(r.incoming.map(\.statement) == ["one", "two", "three"])
    }
}

@Suite struct TranscriptTextTests {
    static func line(_ type: String, _ uuid: String, _ content: Any, sidechain: Bool = false) -> String {
        let o: [String: Any] = ["type": type, "uuid": uuid, "isSidechain": sidechain, "cwd": "/p", "message": ["role": type, "content": content] as [String: Any]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }
    private func text(_ lines: [String]) -> TranscriptText { TranscriptText(jsonl: Data(lines.joined(separator: "\n").utf8)) }

    @Test func forkPointIsTheNewestSharedReply() {
        let shared = [Self.line("user", "u1", "hi"), Self.line("assistant", "a1", "one"), Self.line("user", "u2", "go"), Self.line("assistant", "a2", "two")]
        let parent = text(shared + [Self.line("assistant", "p3", "parent only")])
        let child = text(shared + [Self.line("assistant", "c3", "child only")])
        #expect(TranscriptText.forkPoint(parent: parent, branch: child) == "a2")
        #expect(TranscriptText.forkPoint(parent: parent, branch: text([Self.line("assistant", "z", "x")])) == nil)
    }

    @Test func quotesAreMatchedAcrossWhitespaceAndInsideToolResults() {
        let t = text([Self.line("assistant", "a", [["type": "text", "text": "We chose\n  SQLite because it is simple."]]),
                      Self.line("user", "b", [["type": "tool_result", "content": [["type": "text", "text": "p99 = 4ms"]]]]),
                      Self.line("assistant", "s", "a subagent said this", sidechain: true), "{broken"])
        #expect(t.contains("chose SQLite because"))
        #expect(t.contains("p99 = 4ms"))
        #expect(!t.contains("We chose Postgres") && !t.contains("  ") && !t.contains("a subagent said this"))
    }
}

@Suite struct ClaudeExtractorTests {
    private let transcript = TranscriptText(jsonl: Data(TranscriptTextTests.line("assistant", "a", "the token is hunter2secret, use sqlite").utf8))
    private func output(_ records: String, withdrawn: String = "[]") -> Data {
        Data("Welcome to zsh\n{\"is_error\":false,\"result\":\"\",\"structured_output\":{\"records\":\(records),\"withdrawn\":\(withdrawn)}}\n".utf8)
    }
    private func raw(_ id: String, _ s: String, quote: String) -> String {
        #"{"id":"\#(id)","kind":"decision","topic":"t","statement":"\#(s)","rationale":"","quotes":["\#(quote)"]}"#
    }

    @Test func schemaIsValidJSON() throws {
        let o = try #require(JSONSerialization.jsonObject(with: Data(ClaudeExtractor.schema.utf8)) as? [String: Any])
        #expect(o["required"] as? [String] == ["records", "withdrawn"])
    }

    @Test func extractionCannotWriteToTheSession() {
        let a = ClaudeExtractor.arguments(sessionID: "S", upTo: "M")
        #expect(a.contains("--fork-session") && a.contains("--no-session-persistence"))
        #expect(a[a.firstIndex(of: "--resume-session-at")! + 1] == "M")
        #expect(a[a.firstIndex(of: "--tools")! + 1] == "")
        #expect(!ClaudeExtractor.arguments(sessionID: "S", upTo: nil).contains("--resume-session-at"))
    }

    @Test func inventedQuotesAreDroppedAndSecretsRedacted() throws {
        let out = output("[\(raw("new-1", "auth with hunter2secret", quote: "the token is hunter2secret")),\(raw("new-2", "b", quote: "never said"))]")
        let s = try ClaudeExtractor.decode(out, sessionID: "S", base: [], transcript: transcript, redacting: ["TOK": "hunter2secret"])
        #expect(s.records.map(\.statement) == ["auth with «TOK»", "b"])
        #expect(s.records[0].sources == [SourceRef(sessionID: "S", quote: "the token is «TOK»")])
        #expect(s.records[1].sources.isEmpty)
    }

    @Test func onlyKnownIDsAreInheritedAndOnlyOnce() throws {
        let base = [rec("k", "old"), rec("w", "gone")]
        let out = output("[\(raw("k", "one", quote: "")),\(raw("k", "two", quote: "")),\(raw("made-up", "three", quote: ""))]", withdrawn: #"["w","k","nope"]"#)
        let s = try ClaudeExtractor.decode(out, sessionID: "S", base: base, transcript: transcript)
        #expect(s.records[0].id == "k" && s.records[1].id != "k" && s.records[2].id != "made-up")
        #expect(Set(s.records.map(\.id)).count == 3)
        #expect(s.withdrawn == ["w"])           // "k" was also returned, so it stands
    }

    @Test func failuresAreReported() {
        for bad in ["", "no json here", #"{"is_error":true,"result":"Not logged in"}"#, #"{"is_error":false,"result":"hi"}"#] {
            #expect(throws: BranchError.self) { try ClaudeExtractor.decode(Data(bad.utf8), sessionID: "S", base: [], transcript: transcript) }
        }
    }
}

@Suite struct MergeNoteTests {
    @Test func refusesWhileAConflictIsOpen() throws {
        let c = MergeConflict(id: "c", reason: .bothChanged, base: rec("c", "0"), parent: [rec("c", "mine")], branch: [rec("c", "theirs")])
        let r = MergeResult(conflicts: [c])
        for open in [[:], ["c": .unresolved], ["c": .custom("  ")]] as [[String: ConflictChoice]] {
            #expect(throws: BranchError.self) { try MergeNote.render(r, choices: open, excluded: [], branch: sampleBranch(), mergeID: "m") }
        }
        let take = try MergeNote.render(r, choices: ["c": .takeBranch], excluded: [], branch: sampleBranch(), mergeID: "m")
        #expect(take.contains("- [t] theirs") && take.contains("replaces yours"))
        let own = try MergeNote.render(r, choices: ["c": .custom("both, by size")], excluded: [], branch: sampleBranch(), mergeID: "m")
        #expect(own.contains("Settled as: both, by size"))
    }

    @Test func carriesProvenanceAndSkipsUntickedRecords() throws {
        let r = MergeResult(incoming: [rec("a", "keep", why: "w", quotes: ["said so"]), rec("b", "unticked"), rec("d", "unsourced")])
        let w = WorktreeInfo(repo: "/r", path: "/w", gitBranch: "trax/try-x")
        let n = try MergeNote.render(r, choices: [:], excluded: ["b"], branch: sampleBranch(worktree: w), mergeID: "m1")
        #expect(n.contains("trax-merge:m1") && n.contains("> said so") && n.contains("Why: w"))
        #expect(!n.contains("- [t] unticked") && n.contains("treat as unverified"))
        #expect(n.contains("trax/try-x") && n.contains("NOT been merged"))
    }

    @Test func pastedTextCannotEndThePasteEarly() {
        #expect(UnixSocket.pasteable("a\u{1b}[201~\rrm -rf\n\tb\u{9b}c\r\nd é🙂") == "a[201~rm -rf\n\tbc\nd é🙂")
    }
}
