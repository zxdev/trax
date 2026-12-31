import Foundation
import Testing
@testable import Trax

/// A state file that is there but can't be read must be left alone: treating it as empty means the next save wipes it.
/// Nothing here reaches the Keychain, because every call is refused before it gets that far.
@MainActor @Suite struct UnreadableStoreTests {
    private static let damaged = "[{\"name\": \"API_KEY\", \"proj"

    @Test func aDamagedKeystoreIsReportedAndNeverOverwritten() throws {
        let t = TempDir()
        let file = t.write(".trax/keystore.json", Self.damaged)
        let k = KeystoreService(service: "com.trax.keystore.unittest", home: t.url)
        #expect(k.loadError?.contains("keystore.json") == true)
        #expect(throws: KeystoreError.self) { try k.save(name: "ZT_NEW", value: nil, note: "", projects: [], allowIsolated: false) }
        #expect(throws: KeystoreError.self) { try k.delete("ZT_NEW") }
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.damaged)
    }

    /// Without the names there is nothing to redact, and an export would carry secrets in the clear.
    @Test func aDamagedKeystoreRefusesToSupplyValuesForRedaction() {
        let t = TempDir()
        t.write(".trax/keystore.json", Self.damaged)
        let k = KeystoreService(service: "com.trax.keystore.unittest", home: t.url)
        #expect(throws: KeystoreError.self) { _ = try k.allValues() }
    }

    @Test func aMissingKeystoreIsJustEmpty() throws {
        let k = KeystoreService(service: "com.trax.keystore.unittest", home: TempDir().url)
        #expect(k.loadError == nil && k.secrets.isEmpty)
        #expect(try k.allValues().isEmpty)
    }

    @Test func aDamagedNameListIsReportedAndNeverOverwritten() throws {
        let t = TempDir()
        let file = t.write(".trax/names.json", Self.damaged)
        var n = SessionNames(home: t.url)
        #expect(n.loadError?.contains("names.json") == true)
        #expect(throws: SessionNames.Unreadable.self) { try n.set("x", for: ["a"]) }
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.damaged)
    }

    @Test func aDamagedForgeListIsReportedAndNeverOverwritten() async throws {
        let t = TempDir()
        let file = t.write("home/.trax/forges.json", Self.damaged)
        let forge = t.mkdir("forge")
        let f = ForgeService(home: t.url.appendingPathComponent("home"))
        #expect(f.loadError?.contains("forges.json") == true)
        await #expect(throws: ForgeError.self) { try await f.add(source: forge) }
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.damaged)
        #expect(f.forges.isEmpty)
    }

    @Test func aDamagedForgeLockStopsLoadingAndIsNeverOverwritten() async throws {
        let t = TempDir()
        t.write("forge/agents/a.md", "Body\n")
        let project = t.mkdir("proj"), home = t.mkdir("home")
        let lock = t.write("proj/.claude/forge.lock.json", Self.damaged)
        let f = ForgeService(home: URL(fileURLWithPath: home))
        try await f.add(source: t.path + "/forge")
        let item = try #require(f.items.first)
        await #expect(throws: ForgeError.self) { try await f.install(item, into: project) }
        #expect(!FileManager.default.fileExists(atPath: project + "/.claude/agents/a.md"))       // refused before copying
        let entry = ForgeLockEntry(forge: "forge", kind: .agent, name: "a", commit: "local", installedAt: Date())
        #expect(throws: ForgeError.self) { try f.uninstall(entry, from: project) }
        #expect(try String(contentsOf: lock, encoding: .utf8) == Self.damaged)
    }
}
