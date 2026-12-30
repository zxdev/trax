import Foundation

/// Markdown to HTML for the editor's preview. Foundation does the parsing; this only turns its blocks into tags.
/// Files come from repositories and forges the user didn't write, so text is escaped, raw HTML is cut down to `safeTags`, and
/// addresses are limited to `address`. The preview relies on this: WebKit runs handlers in, and applies no content policy to,
/// HTML that an app puts into a page.
enum MarkdownHTML {
    private static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mdx"]
    static func canPreview(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    static func body(_ source: String) -> String {
        let source = source.replacingOccurrences(of: "\r\n", with: "\n")
        let (front, rest) = frontmatter(source)
        var out = ""
        if !front.isEmpty {
            out = "<table class=\"front\">" + front.map { "<tr><th>\(escape($0))</th><td>\(escape($1))</td></tr>" }.joined() + "</table>\n"
        }
        guard let parsed = try? AttributedString(
            markdown: rest, options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible))
        else { return out + "<pre>\(escape(rest))</pre>" }
        var writer = Writer(parsed)
        return out + writer.write()
    }

    static func escape(_ s: some StringProtocol) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The leading `--- … ---` block in file order; a line that isn't `key: value` continues the value above it.
    private static func frontmatter(_ text: String) -> ([(String, String)], String) {
        let lines = text.components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return ([], text) }
        var pairs: [(String, String)] = []
        for line in lines[1..<end] {
            if let colon = line.firstIndex(of: ":"), line.first?.isLetter == true {
                pairs.append((String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
            } else if let last = pairs.indices.last {
                pairs[last].1 += "\n" + line
            } else if !line.isEmpty { return ([], text) }           // a horizontal rule, not front matter
        }
        return pairs.isEmpty ? ([], text) : (pairs, lines[(end + 1)...].joined(separator: "\n"))
    }

    // MARK: raw HTML

    private static let safeTags: Set<String> = [
        "a", "b", "blockquote", "br", "center", "code", "dd", "del", "details", "div", "dl", "dt", "em", "h1", "h2", "h3", "h4", "h5",
        "h6", "hr", "i", "img", "ins", "kbd", "li", "mark", "ol", "p", "pre", "s", "small", "span", "strong", "sub", "summary", "sup",
        "table", "tbody", "td", "th", "thead", "tr", "u", "ul",
    ]
    private static let safeAttributes: Set<String> = [
        "align", "alt", "colspan", "height", "href", "id", "name", "open", "rowspan", "src", "title", "width",
    ]

    /// The address if it is safe to put in the page, else nil. Images must be local; links may also go to the web or mail.
    static func address(_ raw: String, image: Bool) -> String? {
        let s = String(String.UnicodeScalarView(raw.unicodeScalars.filter { $0.value > 32 })).lowercased()      // browsers skip these
        if s.prefix(2).count == 2, s.prefix(2).allSatisfy({ $0 == "/" || $0 == "\\" }) { return nil }             // //host/path
        guard let end = s.firstIndex(where: { ":/\\?#".contains($0) }), s[end] == ":" else { return raw }
        return (image ? s.hasPrefix("data:image/") : ["http", "https", "mailto"].contains(s[..<end])) ? raw : nil
    }

    /// Rebuilds the tags that are allowed and drops the rest, so nothing reaches the page as it was written.
    static func sanitize(_ html: String) -> String {
        let hidden = #/<!--.*?(?:-->|$)|<(?<tag>script|style)\b.*?(?:</\k<tag>\s*>|$)/#.ignoresCase().dotMatchesNewlines()
        let tag = #/<(?<close>/?)(?<name>[a-zA-Z][a-zA-Z0-9]*)(?<attributes>(?:[^<>"']|"[^"]*"|'[^']*')*)>/#
        let attribute = #/(?<key>[a-zA-Z-]+)(?:\s*=\s*(?:"(?<double>[^"]*)"|'(?<single>[^']*)'|(?<bare>[^\s"'=<>`]+)))?/#
        // Entities such as &nbsp; are already HTML; only stray brackets need escaping.
        func text(_ s: Substring) -> String { s.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }

        let html = html.replacing(hidden, with: "")
        var out = "", at = html.startIndex
        for m in html.matches(of: tag) {
            out += text(html[at..<m.range.lowerBound])
            at = m.range.upperBound
            let name = m.name.lowercased()
            guard safeTags.contains(name) else { continue }
            if !m.close.isEmpty { out += "</\(name)>"; continue }
            out += "<" + name
            for a in m.attributes.matches(of: attribute) where safeAttributes.contains(a.key.lowercased()) {
                let value = String(a.double ?? a.single ?? a.bare ?? "")
                if ["src", "href"].contains(a.key.lowercased()) {
                    // Escaped in full, so an address can't hide behind entities.
                    guard let safe = address(value.replacingOccurrences(of: "&amp;", with: "&"), image: a.key.lowercased() == "src") else { continue }
                    out += " \(a.key.lowercased())=\"\(escape(safe))\""
                    continue
                }
                out += " \(a.key.lowercased())=\"\(text(value[...]).replacingOccurrences(of: "\"", with: "&quot;"))\""
            }
            out += ">"
        }
        return out + text(html[at...])
    }

    // MARK: blocks

    /// Every run of text says which blocks it is in, innermost first. Tags open and close where that nesting changes.
    private struct Writer {
        typealias Block = PresentationIntent.IntentType
        let text: AttributedString
        var out = ""
        var open: [Block] = []
        var columns: [PresentationIntent.TableColumn] = []
        var nextColumn = 0
        var startsItem = false              // the next text is the first of a list item, where "[x] " is a checkbox
        var headings: [Int: String] = [:]   // block identity -> its plain text, for link targets
        var slugs: [String: Int] = [:]

        init(_ text: AttributedString) {
            self.text = text
            for run in text.runs {
                guard let block = run.presentationIntent?.components.first, case .header = block.kind else { continue }
                headings[block.identity, default: ""] += String(text[run.range].characters)
            }
        }

        mutating func write() -> String {
            for run in text.runs {
                let blocks = Array((run.presentationIntent?.components ?? []).reversed())
                let shared = zip(open, blocks).prefix { $0.identity == $1.identity }.count
                while open.count > shared { close(open.removeLast()) }
                for b in blocks[shared...] { begin(b); open.append(b) }
                add(String(text[run.range].characters), run)
            }
            while let b = open.popLast() { close(b) }
            return out
        }

        private mutating func begin(_ b: Block) {
            switch b.kind {
            case .paragraph: out += "<p>"
            case .header(let level): out += "<h\(level) id=\"\(slug(headings[b.identity] ?? ""))\">"
            case .orderedList: out += "<ol>\n"
            case .unorderedList: out += "<ul>\n"
            case .listItem(let n): out += "<li value=\"\(n)\">"; startsItem = true
            case .codeBlock: out += "<pre><code>"
            case .blockQuote: out += "<blockquote>\n"
            case .thematicBreak: out += "<hr>\n"
            case .table(let c): out += "<table>\n"; columns = c
            case .tableHeaderRow, .tableRow: out += "<tr>"; nextColumn = 0
            case .tableCell(let n): fillRow(to: n); out += cell(n); nextColumn = n + 1
            @unknown default: break
            }
        }

        private mutating func close(_ b: Block) {
            switch b.kind {
            case .paragraph: out += "</p>\n"
            case .header(let level): out += "</h\(level)>\n"
            case .orderedList: out += "</ol>\n"
            case .unorderedList: out += "</ul>\n"
            case .listItem: out += "</li>\n"
            case .codeBlock: out += "</code></pre>\n"
            case .blockQuote: out += "</blockquote>\n"
            case .table: out += "</table>\n"
            case .tableHeaderRow, .tableRow: fillRow(to: columns.count); out += "</tr>\n"
            case .tableCell: out += isHeader ? "</th>" : "</td>"
            case .thematicBreak: break
            @unknown default: break
            }
        }

        private var isHeader: Bool { open.contains { $0.kind == .tableHeaderRow } }

        /// Empty cells have no text, so the parser never mentions them.
        private mutating func fillRow(to end: Int) {
            while nextColumn < end { out += cell(nextColumn) + (isHeader ? "</th>" : "</td>"); nextColumn += 1 }
        }

        private func cell(_ n: Int) -> String {
            let side = switch n < columns.count ? columns[n].alignment : .left { case .center: "center"; case .right: "right"; default: "left" }
            return "<\(isHeader ? "th" : "td") align=\"\(side)\">"
        }

        /// GitHub's rule, so `[text](#a-heading)` links written for it work here.
        private mutating func slug(_ heading: String) -> String {
            let s = String(heading.lowercased().compactMap { $0 == " " ? "-" : $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : nil })
            defer { slugs[s, default: 0] += 1 }
            return slugs[s].map { "\(s)-\($0)" } ?? s
        }

        private mutating func add(_ raw: String, _ run: AttributedString.Runs.Run) {
            let style = run.inlinePresentationIntent ?? []
            var raw = raw
            if startsItem {
                startsItem = false
                for (mark, box) in [("[ ] ", ""), ("[x] ", " checked"), ("[X] ", " checked")] where raw.hasPrefix(mark) {
                    raw.removeFirst(mark.count)
                    out += "<input type=\"checkbox\" disabled\(box)> "
                }
            }
            if open.last?.kind == .thematicBreak { return }
            if style.contains(.blockHTML) || style.contains(.inlineHTML) { out += MarkdownHTML.sanitize(raw); return }
            if style.contains(.lineBreak) { out += "<br>\n"; return }

            var html = escape(raw)
            if let image = run.imageURL {
                let src = MarkdownHTML.address(image.absoluteString, image: true).map { "src=\"\(escape($0))\" " } ?? ""
                html = "<img \(src)alt=\"\(html)\">"
            }
            if style.contains(.code) { html = "<code>\(html)</code>" }
            if style.contains(.emphasized) { html = "<em>\(html)</em>" }
            if style.contains(.stronglyEmphasized) { html = "<strong>\(html)</strong>" }
            if style.contains(.strikethrough) { html = "<del>\(html)</del>" }
            if let link = run.link.flatMap({ MarkdownHTML.address($0.absoluteString, image: false) }) { html = "<a href=\"\(escape(link))\">\(html)</a>" }
            out += html
        }
    }
}
