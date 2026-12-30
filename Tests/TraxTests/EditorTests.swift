import Foundation
import Testing
@testable import Trax

@MainActor @Suite struct EditorTests {
    @Test func aFileThatCannotBeReadIsNotOpenedAsEmpty() throws {
        let t = TempDir(), f = t.url.appendingPathComponent("latin1.txt")
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: f)
        #expect(throws: (any Error).self) { try EditorDoc(url: f) }
        #expect(try EditorDoc(url: t.url.appendingPathComponent("new.md")).text == "")
    }

    @Test func savingNeverDiscardsWhatSomeoneElseWrote() throws {
        let t = TempDir(), f = t.write("a.md", "one")
        let doc = try EditorDoc(url: f)
        t.write("a.md", "one\ntwo")
        #expect(doc.save() && doc.text == "one\ntwo")                      // nothing of yours: reads instead of writing
        doc.text = "mine"; doc.isDirty = true
        t.write("a.md", "theirs")
        #expect(!doc.save(overwriting: { _ in false }))
        #expect(try String(contentsOf: f, encoding: .utf8) == "theirs")
        #expect(doc.save(overwriting: { _ in true }))
        #expect(try String(contentsOf: f, encoding: .utf8) == "mine")
    }

    @Test func savingThroughALinkKeepsTheLink() throws {
        let t = TempDir(), real = t.write("AGENTS.md", "old"), link = t.url.appendingPathComponent("CLAUDE.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let doc = try EditorDoc(url: link)
        doc.text = "new"; doc.isDirty = true
        #expect(doc.save())
        #expect(try String(contentsOf: real, encoding: .utf8) == "new")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
    }

    @Test func savingThroughALinkToAMissingFileCreatesIt() throws {
        let t = TempDir(), link = t.url.appendingPathComponent("CLAUDE.md")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "AGENTS.md")
        try TextFile.write("x", to: link)
        #expect(try String(contentsOf: t.url.appendingPathComponent("AGENTS.md"), encoding: .utf8) == "x")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "AGENTS.md")
    }

    @Test func secretsCutOffInATitleOrAMessageAreStillRedacted() {
        let secret = "sk-ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789", secrets = ["KEY": secret]
        #expect(TranscriptExporter.redactTitle("use " + secret.prefix(20), secrets) == "use «KEY»")
        let line = #"{"type":"user","uuid":"1","message":{"role":"user","content":"please use this deploy key for the run: \#(secret) thanks"}}"#
        let talk = ClaudeNotes.parse(Data(line.utf8), redacting: secrets)
        #expect(talk.title?.contains("sk-") == false && !talk.messages[0].text.contains("sk-"))
    }
}
