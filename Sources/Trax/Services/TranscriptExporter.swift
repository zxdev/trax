import Foundation

/// Turns a Claude transcript (.jsonl) into readable Markdown. Known secret values are redacted from the output.
enum TranscriptExporter {
    static func redact(_ text: String, _ secrets: [String: String]) -> String {
        var out = text
        // Longest first so a secret that contains another isn't half-replaced.
        for (name, value) in secrets.sorted(by: { $0.value.count > $1.value.count }) where value.count >= 4 {
            for form in [value] + jsonForms(of: value) { out = out.replacingOccurrences(of: form, with: "«\(name)»") }
        }
        return out
    }

    /// A session's title is cut to length before it gets here, so it may end in the first part of a secret.
    static func redactTitle(_ title: String, _ secrets: [String: String]) -> String {
        var out = redact(title, secrets)
        for (name, value) in secrets where value.count >= 4 {
            if let n = stride(from: min(value.count - 1, out.count), through: 4, by: -1).first(where: { out.hasSuffix(value.prefix($0)) }) {
                out = out.dropLast(n) + "«\(name)»"
            }
        }
        return out
    }

    /// How a value reads inside a JSON string, with "/" escaped and not: transcripts and tool arguments are JSON.
    private static func jsonForms(of value: String) -> [String] {
        let options: [JSONSerialization.WritingOptions] = [[.fragmentsAllowed], [.fragmentsAllowed, .withoutEscapingSlashes]]
        return options.compactMap { o in
            (try? JSONSerialization.data(withJSONObject: value, options: o)).map { String(String(decoding: $0, as: UTF8.self).dropFirst().dropLast()) }
        }.filter { $0 != value }
    }

    private static func clip(_ s: String, _ n: Int) -> String { s.count <= n ? s : String(s.prefix(n)) + " …(\(s.count - n) more chars)" }

    static func markdown(from jsonl: URL, title: String, redacting secrets: [String: String] = [:]) throws -> String {
        let raw = try String(contentsOf: jsonl, encoding: .utf8)
        var md = "# \(title)\n\n"
        var cwd: String?, sessionId: String?, first: String?, last: String?
        var body = ""

        for line in raw.split(separator: "\n") {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            cwd = cwd ?? obj["cwd"] as? String
            sessionId = sessionId ?? obj["sessionId"] as? String
            if let ts = obj["timestamp"] as? String { first = first ?? ts; last = ts }
            let type = obj["type"] as? String
            // Only real conversation turns. Other records (api-request-blob = the full system prompt and CLAUDE.md,
            // attachments, queue operations…) are bookkeeping and may hold private instructions.
            guard type == "user" || type == "assistant",
                  let message = obj["message"] as? [String: Any], obj["isMeta"] as? Bool != true else { continue }

            var blocks: [[String: Any]] = []
            if let s = message["content"] as? String { blocks = [["type": "text", "text": s]] }
            else if let arr = message["content"] as? [[String: Any]] { blocks = arr }

            for b in blocks {
                switch b["type"] as? String {
                case "text":
                    let t = (b["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty, !t.hasPrefix("<") else { continue }   // skip system-reminder / command wrappers
                    body += (type == "user" ? "## 🧑 User\n\n" : "## 🤖 Assistant\n\n") + t + "\n\n"
                case "tool_use":
                    let name = b["name"] as? String ?? "tool"
                    var arg = ""
                    if let input = b["input"] as? [String: Any],
                       let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]) {
                        arg = String(decoding: data, as: UTF8.self)
                    }
                    body += "**Tool call — \(name)**\n\n```json\n\(clip(redact(arg, secrets), 600))\n```\n\n"
                case "tool_result":
                    var text = ""
                    if let s = b["content"] as? String { text = s }
                    else if let arr = b["content"] as? [[String: Any]] { text = arr.compactMap { $0["text"] as? String }.joined(separator: "\n") }
                    body += "**Tool result**\n\n```\n\(clip(redact(text, secrets), 800))\n```\n\n"
                default: break
                }
            }
        }
        md += "- **Session:** \(sessionId ?? "?")\n- **Directory:** \(cwd ?? "?")\n- **From:** \(first ?? "?")  **to:** \(last ?? "?")\n\n---\n\n"
        return redact(md + body, secrets)
    }

    /// Writes `<name>.md` (readable) and `<name>.jsonl` (raw, redacted) into `folder`; returns the markdown URL.
    @discardableResult
    static func export(transcript: URL, title: String, to folder: URL, redacting secrets: [String: String] = [:]) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let title = redactTitle(title, secrets)
        let slug = String(title.map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let stem = "\(slug.isEmpty ? "session" : slug)-\(transcript.deletingPathExtension().lastPathComponent.prefix(8))"
        let md = folder.appendingPathComponent(stem + ".md"), raw = folder.appendingPathComponent(stem + ".jsonl")
        try markdown(from: transcript, title: title, redacting: secrets).write(to: md, atomically: true, encoding: .utf8)
        // Whitelist: the raw copy keeps only conversation records. Everything else (api-request snapshots, attachments,
        // queue operations…) is bookkeeping and can embed the full system prompt or the user's CLAUDE.md files.
        let keep: Set<String> = ["user", "assistant", "summary"]
        let original = try String(contentsOf: transcript, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .filter { line in
                guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                      let t = o["type"] as? String else { return false }
                return keep.contains(t)
            }
            .joined(separator: "\n") + "\n"
        try redact(original, secrets).write(to: raw, atomically: true, encoding: .utf8)
        for u in [md, raw] { chmod(u.path, 0o600) }
        return md
    }
}
