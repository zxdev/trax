import Foundation

/// The words of one Markdown file, grouped into passages (paragraphs, list items, headings, table rows), plus its links.
/// Code blocks, URLs, HTML and images are left out: they would drown the prose.
struct MarkdownText {
    struct Word: Hashable {
        var text: String
        /// Written as a [[link]] or #tag, so the author has already said it's a concept.
        var marked = false
    }
    struct Passage {
        /// Runs of adjacent words. Punctuation ends a run, so a phrase can't span a full stop.
        var runs: [[Word]] = []
        var text = ""
    }

    private(set) var passages: [Passage] = []
    private(set) var wikiLinks: [String] = []       // [[target]], without |alias or #heading
    private(set) var fileLinks: [String] = []       // [text](path), as written

    mutating func addLinks(of other: MarkdownText) { wikiLinks += other.wikiLinks; fileLinks += other.fileLinks }

    init(_ source: String) {
        var lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) {
            readTags(lines[(lines.startIndex + 1)..<end])
            lines = lines[(end + 1)...]
        }
        var paragraph: [Substring] = [], fence: String?
        func flush(_ s: inout MarkdownText) {
            if !paragraph.isEmpty { s.add(paragraph.joined(separator: " ")); paragraph = [] }
        }
        for line in lines {
            let t = line.drop { $0 == " " || $0 == "\t" }
            if let f = fence {
                if t.hasPrefix(f) { fence = nil }
                continue
            }
            if t.hasPrefix("```") || t.hasPrefix("~~~") { flush(&self); fence = String(t.prefix { $0 == t.first }); continue }
            if t.isEmpty { flush(&self); continue }
            let isItem = t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ") || t.first!.isNumber && t.drop(while: \.isNumber).hasPrefix(". ")
            if t.hasPrefix("# ") || t.hasPrefix("##") || t.hasPrefix("|") {
                flush(&self); add(String(t.drop { $0 == "#" || $0 == " " }))
            } else {
                if isItem { flush(&self) }
                paragraph.append(t.hasPrefix(">") ? t.drop { $0 == ">" || $0 == " " } : t)
            }
        }
        flush(&self)
    }

    /// `tags: [a, b]`, `tags: a, b` and the indented list form.
    private mutating func readTags(_ front: ArraySlice<Substring>) {
        var inTags = false, tags: [String] = []
        for line in front {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("tags:") || t.hasPrefix("tag:") {
                inTags = true
                tags += t.drop { $0 != ":" }.dropFirst().split { ",[]".contains($0) }.map(String.init)
            } else if inTags, t.hasPrefix("- ") { tags.append(String(t.dropFirst(2))) }
            else { inTags = false }
        }
        let clean = tags.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'#")) }.filter { !$0.isEmpty }
        if !clean.isEmpty { passages.append(Passage(runs: clean.map { [Word(text: $0, marked: true)] }, text: "tags: " + clean.joined(separator: ", "))) }
    }

    // MARK: inline text

    private static func isWord(_ c: Unicode.Scalar) -> Bool {
        if c.isASCII { return c.properties.isAlphabetic || (48...57).contains(c.value) }
        // Chinese, Japanese, Thai, Lao, Khmer and Burmese don't put spaces between words, so a "word" would be a sentence.
        switch c.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF, 0x3400...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: return false
        default: break
        }
        if c.properties.isAlphabetic || c.properties.numericType != nil { return true }
        switch c.properties.generalCategory { case .nonspacingMark, .spacingMark: return true; default: return false }
    }

    private mutating func add(_ raw: String) {
        let s = Array(raw.unicodeScalars)
        var p = Passage(), run: [Word] = [], plain = String.UnicodeScalarView(), i = 0
        func string(_ r: Range<Int>) -> String { var v = String.UnicodeScalarView(); v.append(contentsOf: s[r]); return String(v) }
        func find(_ what: String, from: Int, within: Int = 2_000) -> Int? {
            let w = Array(what.unicodeScalars)
            var j = from
            while j + w.count <= s.count, j - from < within { if s[j] == w[0], s[j..<(j + w.count)].elementsEqual(w) { return j }; j += 1 }
            return nil
        }
        func at(_ what: String, _ j: Int) -> Bool {
            var k = j
            for u in what.unicodeScalars { guard k < s.count, s[k] == u else { return false }; k += 1 }
            return true
        }
        func endRun() { if !run.isEmpty { p.runs.append(run); run = [] } }
        /// The end of a (…) that may itself contain balanced parentheses.
        func closing(_ open: Int) -> Int? {
            var depth = 0
            for j in open..<min(s.count, open + 2_000) {
                if s[j] == "(" { depth += 1 } else if s[j] == ")" { depth -= 1; if depth == 0 { return j } }
            }
            return nil
        }

        while i < s.count {
            let c = s[i]
            if c == "`" {
                var n = 0
                while i + n < s.count, s[i + n] == "`" { n += 1 }
                if let e = find(String(repeating: "`", count: n), from: i + n) {
                    let code = string((i + n)..<e)
                    plain.append(contentsOf: code.unicodeScalars)
                    // `SessionStore` is a concept; `ls -la | wc` isn't.
                    if code.count <= 60, code.allSatisfy({ $0.isLetter || $0.isNumber || "_.-".contains($0) }) { run.append(Word(text: code)) } else { endRun() }
                    i = e + n
                } else { i += n }
            } else if at("![[", i), let e = find("]]", from: i) { endRun(); i = e + 2 }
            else if at("![", i), let m = find("](", from: i), let e = closing(m + 1) { endRun(); i = e + 1 }
            else if at("[[", i), let e = find("]]", from: i) {
                let inner = string((i + 2)..<e).split(separator: "|", maxSplits: 1)
                let target = (inner.first ?? "").split(separator: "#", omittingEmptySubsequences: false).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
                if !target.isEmpty {
                    wikiLinks.append(target)
                    var name = target.split(separator: "/").last.map(String.init) ?? target
                    if name.lowercased().hasSuffix(".md") { name.removeLast(3) }
                    endRun(); p.runs.append([Word(text: name, marked: true)])
                }
                plain.append(contentsOf: String(inner.last ?? "").unicodeScalars)
                i = e + 2
            } else if at("](", i), let e = closing(i + 1) {
                let dest = string((i + 2)..<e).trimmingCharacters(in: .whitespaces)
                if !dest.isEmpty { fileLinks.append(dest) }
                i = e + 1
            } else if c == "<", i + 1 < s.count, s[i + 1] == "/" || s[i + 1] == "!" || s[i + 1].properties.isAlphabetic, let e = find(">", from: i, within: 500) { i = e + 1 }
            else if at("http://", i) || at("https://", i) {
                while i < s.count, !s[i].properties.isWhitespace, s[i] != ")", s[i] != "]", s[i] != ">" { i += 1 }
                endRun()
            } else if c == "#", i == 0 || s[i - 1].properties.isWhitespace, i + 1 < s.count, s[i + 1].properties.isAlphabetic {
                var j = i + 1
                while j < s.count, Self.isWord(s[j]) || s[j] == "-" || s[j] == "_" || s[j] == "/" { j += 1 }
                let tag = string((i + 1)..<j)
                endRun(); p.runs.append([Word(text: tag, marked: true)])
                plain.append(contentsOf: s[i..<j]); i = j
            } else if Self.isWord(c) {
                var j = i + 1
                while j < s.count {
                    if Self.isWord(s[j]) { j += 1 }
                    else if j + 1 < s.count, "'’-_.".unicodeScalars.contains(s[j]), Self.isWord(s[j + 1]) { j += 2 }
                    else { break }
                }
                run.append(Word(text: string(i..<j)))
                plain.append(contentsOf: s[i..<j]); i = j
            } else {
                // Emphasis marks and brackets sit inside a phrase; other punctuation ends it.
                if !c.properties.isWhitespace && !"*_~=[]".unicodeScalars.contains(c) { endRun() }
                if !"*[]|".unicodeScalars.contains(c) { plain.append(c) }
                i += 1
            }
        }
        endRun()
        guard !p.runs.isEmpty else { return }
        p.text = String(plain).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        passages.append(p)
    }
}
