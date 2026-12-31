import Foundation
import Testing
@testable import Trax

@Suite struct TranscriptIndexTests {
    private func line(_ obj: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    @Test func countsUsagePerMessageNotPerChunk() {
        let t = TempDir()
        // The same API message is written once per content block with the same id: only the last counts.
        let f = t.write("s.jsonl", [
            line(["type": "assistant", "message": ["id": "m1", "usage": ["input_tokens": 1, "output_tokens": 5]], "cwd": "/p"]),
            line(["type": "assistant", "message": ["id": "m1", "usage": ["input_tokens": 1, "output_tokens": 50, "cache_read_input_tokens": 100]]]),
            line(["type": "assistant", "message": ["id": "m2", "usage": ["input_tokens": 2, "output_tokens": 7, "cache_creation_input_tokens": 9]]]),
        ].joined(separator: "\n") + "\n")
        let info = TranscriptIndex().info(for: f)
        #expect(info.usage == TokenUsage(input: 3, output: 57, cacheRead: 100, cacheWrite: 9))
        #expect(info.cwd == "/p")
    }

    @Test func readsOnlyAppendedBytesAndWaitsForPartialLines() throws {
        let t = TempDir()
        let f = t.write("s.jsonl", line(["type": "assistant", "message": ["id": "a", "usage": ["output_tokens": 10]]]) + "\n")
        let index = TranscriptIndex()
        #expect(index.info(for: f).usage.output == 10)

        // Append half of a second record: it must not be counted (or crash) until its newline arrives.
        let second = line(["type": "assistant", "message": ["id": "b", "usage": ["output_tokens": 5]]])
        let h = try FileHandle(forWritingTo: f); try h.seekToEnd()
        try h.write(contentsOf: Data(second.prefix(20).utf8))
        #expect(index.info(for: f).usage.output == 10)
        try h.write(contentsOf: Data((String(second.dropFirst(20)) + "\n").utf8)); try h.close()
        #expect(index.info(for: f).usage.output == 15)
        #expect(index.info(for: f).usage.output == 15)      // idempotent
    }

    @Test func restartsWhenTheFileShrinks() {
        let t = TempDir()
        let f = t.write("s.jsonl", line(["type": "assistant", "message": ["id": "a", "usage": ["output_tokens": 100]]]) + "\n")
        let index = TranscriptIndex()
        #expect(index.info(for: f).usage.output == 100)
        t.write("s.jsonl", line(["type": "assistant", "message": ["id": "z", "usage": ["output_tokens": 7]]]) + "\n")
        #expect(index.info(for: f).usage.output == 7)
    }

    @Test func tracksSubagentRunsThroughCompletionAndFailure() {
        let t = TempDir()
        func agent(_ id: String, _ type: String) -> String {
            line(["type": "assistant", "message": ["id": "m\(id)", "content": [["type": "tool_use", "id": id, "name": "Agent", "input": ["subagent_type": type, "description": "d"]]]]])
        }
        let f = t.write("s.jsonl", [
            agent("t1", "reviewer"),                                    // finishes in the foreground
            line(["type": "user", "toolUseResult": ["status": "completed", "totalTokens": 1234],
                  "message": ["content": [["type": "tool_result", "tool_use_id": "t1"]]]]),
            agent("t2", "builder"),                                     // background launch: stays active...
            line(["type": "user", "toolUseResult": ["status": "async_launched"],
                  "message": ["content": [["type": "tool_result", "tool_use_id": "t2"]]]]),
            agent("t3", "builder"),                                     // ...and one that fails
            line(["type": "user", "toolUseResult": ["status": "async_launched"],
                  "message": ["content": [["type": "tool_result", "tool_use_id": "t3"]]]]),
            // background completion arrives later as a task-notification user message
            line(["type": "user", "message": ["content": "<task-notification>\n<tool-use-id>t3</tool-use-id>\n<status>failed</status>\n</task-notification>"]]),
        ].joined(separator: "\n") + "\n")
        let runs = Dictionary(uniqueKeysWithValues: TranscriptIndex().info(for: f).runs.map { ($0.id, $0) })
        #expect(runs["t1"]?.status == .complete)
        #expect(runs["t1"]?.tokens == 1234)
        #expect(runs["t1"]?.type == "reviewer")
        #expect(runs["t2"]?.status == .active)
        #expect(runs["t3"]?.status == .failed)
    }

    @Test func titleIsFirstRealUserMessage() {
        let t = TempDir()
        let f = t.write("s.jsonl", [
            line(["type": "user", "isMeta": true, "message": ["content": "meta, skipped"]]),
            line(["type": "user", "message": ["content": "<system-reminder>wrapper</system-reminder>"]]),
            line(["type": "user", "message": ["content": "Fix the login bug\nand more detail"]]),
            line(["type": "user", "message": ["content": "a later message"]]),
        ].joined(separator: "\n") + "\n")
        #expect(TranscriptIndex().info(for: f).title == "Fix the login bug")
    }

    @Test func titlesPreferARenameThenClaudesThenTheFirstPrompt() throws {
        let t = TempDir()
        func own(_ s: String) -> String { line(["type": "custom-title", "customTitle": s, "sessionId": "s"]) }
        func ai(_ s: String) -> String { line(["type": "ai-title", "aiTitle": s, "sessionId": "s"]) }
        let f = t.write("s.jsonl", line(["type": "user", "message": ["content": "Fix the login bug"]]) + "\n")
        let index = TranscriptIndex()
        #expect(index.info(for: f).title == "Fix the login bug")

        // Each record is appended to a file already read once, as in a running session.
        func title(after record: String) throws -> String? {
            let h = try FileHandle(forWritingTo: f); try h.seekToEnd()
            try h.write(contentsOf: Data((record + "\n").utf8)); try h.close()
            return index.info(for: f).title
        }
        #expect(try title(after: ai("Login fix")) == "Login fix")
        #expect(try title(after: own("Mine")) == "Mine")
        #expect(try title(after: ai("Claude's newer title")) == "Mine")
        #expect(try title(after: own("Renamed again")) == "Renamed again")
        #expect(try title(after: own(" ")) == "Claude's newer title")
        #expect(TranscriptIndex().info(for: f).title == "Claude's newer title")     // same when read in one go
    }

    @Test func ignoresGarbageLines() {
        let t = TempDir()
        let f = t.write("s.jsonl", "not json\n{\"truncated\":\n" + line(["type": "assistant", "message": ["id": "a", "usage": ["output_tokens": 3]]]) + "\n")
        #expect(TranscriptIndex().info(for: f).usage.output == 3)
    }
}
