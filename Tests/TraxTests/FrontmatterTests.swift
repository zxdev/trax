import Testing
@testable import Trax

@Suite struct FrontmatterTests {
    @Test func splitsKeysAndBody() {
        let (front, body) = Frontmatter.split("---\nname: a\ndescription: Reviews code\n---\n\nBody text\n")
        #expect(front["name"] == "a")
        #expect(front["description"] == "Reviews code")
        #expect(body == "Body text")
    }

    @Test func noFrontmatterReturnsWholeText() {
        let (front, body) = Frontmatter.split("# Just a doc\n---\nnot front matter\n")
        #expect(front.isEmpty)
        #expect(body.hasPrefix("# Just a doc"))
    }

    @Test func stripsQuotesAndIgnoresIndentedLines() {
        let (front, _) = Frontmatter.split("---\ndescription: \"quoted value\"\n  nested: ignored\n---\nx")
        #expect(front["description"] == "quoted value")
        #expect(front["nested"] == nil)
    }

    @Test func unterminatedBlockIsNotFrontmatter() {
        let (front, _) = Frontmatter.split("---\nname: a\nno closing fence")
        #expect(front.isEmpty)
    }
}
