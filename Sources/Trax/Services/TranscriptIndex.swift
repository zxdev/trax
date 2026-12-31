import Foundation

/// What we learned from one Claude transcript (~/.claude/projects/<dir>/<uuid>.jsonl).
struct TranscriptInfo {
    var cwd: String?
    var title: String?
    var usage = TokenUsage()
    var runs: [SubagentRun] = []
}

/// Incrementally parses transcript files: each refresh reads only the bytes appended
/// since the last one, so polling every couple of seconds stays cheap even for large files.
/// Not thread-safe; use from a single queue.
final class TranscriptIndex: @unchecked Sendable {
    private struct FileState {
        var offset: UInt64 = 0
        var tail = Data()
        var usageByMessage: [String: TokenUsage] = [:]   // streamed chunks repeat a message id; keep the last
        var runs: [String: SubagentRun] = [:]
        var runOrder: [String] = []
        var cwd: String?
        var renamed: String?                             // the user's /rename
        var generated: String?                           // Claude's own title for the session
        var firstPrompt: String?

        var title: String? {
            [renamed, generated, firstPrompt].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        }
    }

    private var files: [String: FileState] = [:]

    func info(for url: URL) -> TranscriptInfo {
        update(url)
        guard let st = files[url.path] else { return TranscriptInfo() }
        var usage = TokenUsage()
        for u in st.usageByMessage.values { usage = usage + u }
        return TranscriptInfo(cwd: st.cwd, title: st.title, usage: usage,
                              runs: st.runOrder.compactMap { st.runs[$0] })
    }

    func forget(except live: Set<String>) {
        files = files.filter { live.contains($0.key) }
    }

    private func update(_ url: URL) {
        var st = files[url.path] ?? FileState()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < st.offset { st = FileState() }          // truncated or replaced: start over
        guard size > st.offset else { files[url.path] = st; return }

        try? handle.seek(toOffset: st.offset)
        let chunk = (try? handle.readToEnd()) ?? Data()
        st.offset += UInt64(chunk.count)

        var buffer = st.tail
        buffer.append(chunk)
        var start = buffer.startIndex
        while let nl = buffer[start...].firstIndex(of: 0x0A) {
            let line = buffer[start..<nl]
            if !line.isEmpty { ingest(Data(line), into: &st) }
            start = buffer.index(after: nl)
        }
        st.tail = Data(buffer[start...])                  // incomplete last line, finished next time
        files[url.path] = st
    }

    private func ingest(_ line: Data, into st: inout FileState) {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        if st.cwd == nil, let cwd = obj["cwd"] as? String { st.cwd = cwd }
        let type = obj["type"] as? String
        if type == "custom-title" { st.renamed = obj["customTitle"] as? String ?? st.renamed }
        if type == "ai-title" { st.generated = obj["aiTitle"] as? String ?? st.generated }
        guard let message = obj["message"] as? [String: Any] else { return }

        if type == "assistant" {
            if let u = message["usage"] as? [String: Any] {
                let id = (message["id"] as? String) ?? (obj["uuid"] as? String) ?? UUID().uuidString
                st.usageByMessage[id] = TokenUsage(
                    input: u["input_tokens"] as? Int ?? 0,
                    output: u["output_tokens"] as? Int ?? 0,
                    cacheRead: u["cache_read_input_tokens"] as? Int ?? 0,
                    cacheWrite: u["cache_creation_input_tokens"] as? Int ?? 0)
            }
            for block in message["content"] as? [[String: Any]] ?? [] {
                guard block["type"] as? String == "tool_use",
                      let name = block["name"] as? String, name == "Agent" || name == "Task",
                      let id = block["id"] as? String, st.runs[id] == nil else { continue }
                let input = block["input"] as? [String: Any] ?? [:]
                st.runs[id] = SubagentRun(
                    id: id,
                    type: input["subagent_type"] as? String ?? "general-purpose",
                    summary: input["description"] as? String ?? "",
                    status: .active, tokens: 0)
                st.runOrder.append(id)
            }
        } else if type == "user" {
            if st.firstPrompt == nil, obj["isMeta"] as? Bool != true,
               let text = message["content"] as? String, !text.hasPrefix("<") {
                st.firstPrompt = String(text.split(separator: "\n").first?.prefix(80) ?? "")
            }
            // Background agents report completion later as a user message:
            // <task-notification><tool-use-id>…</tool-use-id><status>completed|failed</status>…
            if let text = message["content"] as? String, text.hasPrefix("<task-notification>"),
               let id = Self.tag("tool-use-id", in: text), var run = st.runs[id],
               let status = Self.tag("status", in: text) {
                run.status = status == "completed" ? .complete : .failed
                st.runs[id] = run
            }
            let result = obj["toolUseResult"] as? [String: Any]
            for block in message["content"] as? [[String: Any]] ?? [] {
                guard block["type"] as? String == "tool_result",
                      let id = block["tool_use_id"] as? String, var run = st.runs[id] else { continue }
                // Observed: foreground agents report status "completed" with totalTokens.
                // Anything else (e.g. a background launch) is treated as still running.
                let status = result?["status"] as? String
                if block["is_error"] as? Bool == true || status == "failed" || status == "error" {
                    run.status = .failed
                } else if status == "completed" || (result != nil && status == nil) {
                    run.status = .complete
                }
                run.tokens = result?["totalTokens"] as? Int ?? run.tokens
                st.runs[id] = run
            }
        }
    }

    private static func tag(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"),
              let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }
}
