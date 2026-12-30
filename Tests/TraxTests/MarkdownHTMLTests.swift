import Foundation
import Testing
import WebKit
@testable import Trax

@Suite struct MarkdownHTMLTests {
    private func html(_ s: String) -> String { MarkdownHTML.body(s).replacingOccurrences(of: "\n", with: "") }

    @Test func blocksBecomeTheirTags() {
        #expect(html("# A *b*\n\nx  \ny") == "<h1 id=\"a-b\">A <em>b</em></h1><p>x<br>y</p>")
        #expect(html("> q\n\n---") == "<blockquote><p>q</p></blockquote><hr>")
        #expect(html("```swift\nif a < b {}\n```") == "<pre><code>if a &lt; b {}</code></pre>")
        #expect(html("**b** `c` ~~d~~ [l](x.md) ![alt](i.png)")
            == "<p><strong>b</strong> <code>c</code> <del>d</del> <a href=\"x.md\">l</a> <img src=\"i.png\" alt=\"alt\"></p>")
    }

    @Test func listsNestAndKeepTheirNumbers() {
        #expect(html("- a\n  1. b\n- c")
            == "<ul><li value=\"1\"><p>a</p><ol><li value=\"1\"><p>b</p></li></ol></li><li value=\"2\"><p>c</p></li></ul>")
        #expect(html("3. x\n4. y").contains("<li value=\"3\"><p>x</p></li><li value=\"4\">"))
        #expect(html("- [ ] a\n- [x] b\n- c [x] d") == "<ul><li value=\"1\"><p><input type=\"checkbox\" disabled> a</p></li>"
            + "<li value=\"2\"><p><input type=\"checkbox\" disabled checked> b</p></li><li value=\"3\"><p>c [x] d</p></li></ul>")
    }

    @Test func emptyTableCellsKeepTheirPlace() {
        #expect(html("| A | B | C |\n|---|--:|:-:|\n| 1 | | 3 |\n| | 2 | |")
            == "<table><tr><th align=\"left\">A</th><th align=\"right\">B</th><th align=\"center\">C</th></tr>"
            + "<tr><td align=\"left\">1</td><td align=\"right\"></td><td align=\"center\">3</td></tr>"
            + "<tr><td align=\"left\"></td><td align=\"right\">2</td><td align=\"center\"></td></tr></table>")
        #expect(html("| | |\n|---|---|\n| a | b |").contains("<td align=\"left\">a</td><td align=\"left\">b</td>"))
    }

    @Test func repeatedHeadingsGetDifferentTargets() {
        let h = html("## Set up & run\n\n## Set up & run")
        #expect(h.contains("id=\"set-up--run\"") && h.contains("id=\"set-up--run-1\""))
    }

    @Test func frontmatterIsATableInFileOrder() {
        #expect(html("---\nname: x\ntools:\n  - <a>\n---\nHi")
            == "<table class=\"front\"><tr><th>name</th><td>x</td></tr><tr><th>tools</th><td>  - &lt;a&gt;</td></tr></table><p>Hi</p>")
        #expect(html("---\n\ntext\n\n---").hasPrefix("<hr>"))
        #expect(html("---\nname: x") .contains("name: x"))
        #expect(html("---\r\nname: x\r\n---\r\nHi").contains("<th>name</th>"))
    }

    /// A file can come from a repository the user didn't write.
    @Test func onlyHarmlessHTMLSurvives() {
        #expect(html("<p align=\"center\"><img src='a.png' width=128 onerror=\"x()\"></p>") == "<p align=\"center\"><img src=\"a.png\" width=\"128\"></p>")
        for bad in ["<script>x()</script>", "<style>p{}</style>", "<iframe src=\"https://e.com\"></iframe>", "<link rel=\"preconnect\" href=\"//e.com\">",
                    "<meta http-equiv=\"refresh\" content=\"0;url=//e.com\">", "<form action=\"//e.com\"><input></form>", "<base href=\"//e.com\">",
                    "<svg onload=\"x()\"></svg>", "<!-- <b>x</b> -->", "<SCRIPT\n>x()", "text <script>x()</script>"] {
            let h = html(bad)
            #expect(h.range(of: "<(?!/?(p|b)>)", options: .regularExpression) == nil, "\(bad) -> \(h)")
        }
        #expect(MarkdownHTML.sanitize("<b title='\"><i>'>") == "<b title=\"&quot;&gt;&lt;i&gt;\">")
        #expect(MarkdownHTML.sanitize("a < b <img src=x") == "a &lt; b &lt;img src=x")
        #expect(html("`<script>` & \"q\"") == "<p><code>&lt;script&gt;</code> &amp; &quot;q&quot;</p>")
        #expect(html("![\"><b>](i.png)").contains("alt=\"&quot;&gt;"))
    }

    @Test func addressesCannotReachTheNetworkOrRunCode() {
        for local in ["a.png", "../x/a b.png", "/a.png", "x/y:z.png", "#top"] { #expect(MarkdownHTML.address(local, image: true) == local) }
        #expect(MarkdownHTML.address("data:image/png;base64,AA", image: true) != nil && MarkdownHTML.address("https://e.com?a=1&b=2", image: false) != nil)
        for bad in ["https://e.com/a.png", "HTTP:x", "//e.com/a.png", "/\\e.com/a.png", "ht\ttps://e.com", " https://e.com", "file:///a.png", "trax-doc://local/a.png",
                    "data:text/html,x"] { #expect(MarkdownHTML.address(bad, image: true) == nil, "\(bad)") }
        for bad in ["javascript:x()", "java\nscript:x()", "file:///Applications/X.app", "data:text/html,x", "x-apple:y"] {
            #expect(MarkdownHTML.address(bad, image: false) == nil, "\(bad)")
        }
        #expect(html("![logo](https://e.com/a.png)") == "<p><img alt=\"logo\"></p>")
        #expect(html("[x](javascript:alert(1))") == "<p>x</p>")
        #expect(html("<p><img src=\"https://e.com/a.png\" alt=\"x\"></p>") == "<p><img alt=\"x\"></p>")
        #expect(MarkdownHTML.sanitize("<a href=\"java&#115;cript:x()\">y</a>") == "<a href=\"java&amp;#115;cript:x()\">y</a>")
        #expect(MarkdownHTML.sanitize("<img src=\"&#104;ttps://e.com\">") == "<img src=\"&amp;#104;ttps://e.com\">")
    }

    /// If WebKit rejects the rules the preview stays empty.
    @MainActor @Test func theNetworkBlockCompiles() async throws {
        let folder = TempDir(), store = try #require(WKContentRuleListStore(url: folder.url))
        let rules = try await store.compileContentRuleList(forIdentifier: "t", encodedContentRuleList: MarkdownPreview.Coordinator.noNetwork)
        #expect(rules != nil)
    }

    @Test func oddInputDoesNotFail() {
        #expect(html("") == "" && html("\n\n") == "")
        #expect(html("é 日本 👩‍👩‍👧").contains("日本 👩‍👩‍👧"))
        #expect(html(String(repeating: "> ", count: 60) + "deep").contains("deep"))
    }

    @MainActor @Test func theChosenViewIsRemembered() throws {
        let name = "trax-tests-\(UUID().uuidString)", d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        #expect(EditorTabs(defaults: d).mode == .edit)
        EditorTabs(defaults: d).mode = .preview
        #expect(EditorTabs(defaults: d).mode == .preview)
        #expect(MarkdownHTML.canPreview(URL(fileURLWithPath: "/a/README.MD")) && !MarkdownHTML.canPreview(URL(fileURLWithPath: "/a/x.json")))
    }
}
