import Foundation
import Testing
@testable import Trax

@Suite struct TranscriptExporterTests {
    private let secret = "tok_LIVE_9f8e7d6c5b"

    private func sample(_ t: TempDir) -> URL {
        let lines = [
            #"{"type":"mode","mode":"normal","sessionId":"abcd1234-0000"}"#,
            #"{"type":"user","isMeta":true,"message":{"role":"user","content":"<local-command-caveat>ignore me</local-command-caveat>"},"sessionId":"abcd1234-0000","timestamp":"2026-11-26T10:00:00Z"}"#,
            #"{"type":"user","message":{"role":"user","content":"Deploy using token \#(secret)"},"cwd":"/p","sessionId":"abcd1234-0000","timestamp":"2026-11-26T10:00:01Z"}"#,
            #"{"type":"user","message":{"role":"user","content":"<system-reminder>hidden wrapper</system-reminder>"},"timestamp":"2026-11-26T10:00:02Z"}"#,
            #"{"type":"assistant","message":{"id":"m1","role":"assistant","content":[{"type":"text","text":"Using \#(secret) now."},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"curl -H 'Authorization: \#(secret)' https://x"}}]},"timestamp":"2026-11-26T10:00:03Z"}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"HTTP 200 key=\#(secret)"}]},"timestamp":"2026-11-26T10:00:04Z"}"#,
            #"{"type":"api-request-blob","message":{"role":"user","content":[{"type":"text","text":"Codebase and user instructions: PRIVATE CLAUDE.md"}]}}"#,
            #"{"type":"attachment","attachment":{"text":"Codebase and user instructions: PRIVATE"}}"#,
        ]
        return t.write("t.jsonl", lines.joined(separator: "\n") + "\n")
    }

    @Test func redactsSecretsEverywhere() throws {
        let t = TempDir()
        let md = try TranscriptExporter.export(transcript: sample(t), title: "Deploy test!", to: t.url.appendingPathComponent("out"),
                                               redacting: ["DEPLOY_TOKEN": secret])
        let text = try String(contentsOf: md, encoding: .utf8)
        let raw = try String(contentsOf: md.deletingPathExtension().appendingPathExtension("jsonl"), encoding: .utf8)
        #expect(!text.contains(secret) && !raw.contains(secret))
        #expect(text.components(separatedBy: "«DEPLOY_TOKEN»").count - 1 >= 4)   // user text, assistant text, tool call, tool result
    }

    @Test func redactsSecretsThatAreEscapedOrCut() throws {
        let t = TempDir()
        let slashes = "wJalr/K7MDENG/bPxRfiCY", quoted = "pa\"ss\\word9", long = "sk-live-" + String(repeating: "0123456789", count: 4)
        let records: [[String: Any]] = [
            ["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Bash", "input": ["a": slashes, "b": quoted]]]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "content": String(repeating: "x", count: 780) + long]]]],
        ]
        let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        let md = try TranscriptExporter.export(transcript: t.write("s.jsonl", lines.joined(separator: "\n")), title: "s",
                                               to: t.url.appendingPathComponent("out"), redacting: ["A": slashes, "B": quoted, "C": long])
        let both = try String(contentsOf: md, encoding: .utf8) + String(contentsOf: md.deletingPathExtension().appendingPathExtension("jsonl"), encoding: .utf8)
        #expect(!both.contains("K7MDENG") && !both.contains("word9") && !both.contains("sk-live-"))
    }

    @Test func readableOutputHasSectionsAndSkipsWrappers() throws {
        let t = TempDir()
        let md = try TranscriptExporter.markdown(from: sample(t), title: "T")
        #expect(md.contains("## 🧑 User") && md.contains("## 🤖 Assistant"))
        #expect(md.contains("Tool call — Bash") && md.contains("Tool result"))
        #expect(!md.contains("ignore me") && !md.contains("hidden wrapper"))
        #expect(md.contains("abcd1234-0000") && md.contains("/p") && md.contains("2026-11-26T10:00:05Z") == false)
        #expect(md.contains("2026-11-26T10:00:04Z"))
    }

    @Test func rawCopyKeepsOnlyConversationRecords() throws {
        // api-request-blob / attachment records embed the full system prompt and CLAUDE.md files.
        let t = TempDir()
        let md = try TranscriptExporter.export(transcript: sample(t), title: "x", to: t.url.appendingPathComponent("o"))
        let raw = try String(contentsOf: md.deletingPathExtension().appendingPathExtension("jsonl"), encoding: .utf8)
        #expect(!raw.contains("PRIVATE"))
        #expect(!raw.contains("api-request") && !raw.contains("attachment"))
        #expect(raw.contains("Deploy using token"))
    }

    @Test func tinySecretsAreNotReplaced() {
        // A 2-character "secret" would mangle ordinary text.
        #expect(TranscriptExporter.redact("a b c ab", ["SHORT": "ab"]) == "a b c ab")
    }

    @Test func longestSecretWinsWhenOneContainsAnother() {
        let out = TranscriptExporter.redact("key=abcdefgh1234", ["A": "abcd", "B": "abcdefgh1234"])
        #expect(out == "key=«B»")
    }

    @Test func outputFilesAreOwnerOnlyAndNamedSafely() throws {
        let t = TempDir()
        let md = try TranscriptExporter.export(transcript: sample(t), title: "../../evil title!", to: t.url.appendingPathComponent("o"))
        #expect(md.deletingLastPathComponent().path == t.url.appendingPathComponent("o").path)   // stays inside the folder
        for u in [md, md.deletingPathExtension().appendingPathExtension("jsonl")] {
            let mode = (try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? NSNumber)?.intValue
            #expect(mode == 0o600)
        }
    }
}
