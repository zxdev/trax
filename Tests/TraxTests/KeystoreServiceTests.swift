import Foundation
import Testing
@testable import Trax

/// These use the real macOS Keychain under a dedicated test service name, and delete what they create.
@MainActor @Suite(.serialized) struct KeystoreServiceTests {
    private static let service = "com.trax.keystore.unittest"

    private func store(_ tmp: TempDir) -> KeystoreService {
        KeystoreService(service: Self.service, home: tmp.url)
    }
    private func cleanup(_ k: KeystoreService) { for s in k.secrets { try? k.delete(s.name) } }

    @Test(arguments: ["PATH", "path", "HOME", "DYLD_INSERT_LIBRARIES", "LD_PRELOAD", "TRAX_X", "1ABC", "A B", "A-B", "", "TERM", "TMPDIR"])
    func rejectsDangerousOrMalformedNames(name: String) { #expect(!KeystoreService.isValidName(name)) }

    @Test(arguments: ["ANTHROPIC_API_KEY", "GITHUB_TOKEN", "my_key2", "_X"])
    func acceptsOrdinaryNames(name: String) { #expect(KeystoreService.isValidName(name)) }

    @Test func valuesNeverReachTheMetadataFile() throws {
        let t = TempDir(); let k = store(t); defer { cleanup(k) }
        try k.save(name: "ZT_A", value: "s3cr3t-value-12345", note: "n", projects: [], allowIsolated: false)
        let file = t.url.appendingPathComponent(".trax/keystore.json")
        let json = try String(contentsOf: file, encoding: .utf8)
        #expect(!json.contains("s3cr3t-value-12345") && json.contains("ZT_A"))
        let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
        #expect(k.reveal("ZT_A") == "s3cr3t-value-12345")
    }

    @Test func scopingToProjectsAndIsolation() throws {
        let t = TempDir(); let k = store(t); defer { cleanup(k) }
        try k.save(name: "ZT_ALL", value: "v1", note: "", projects: [], allowIsolated: false)
        try k.save(name: "ZT_SCOPED", value: "v2", note: "", projects: ["/p/a"], allowIsolated: true)
        try k.save(name: "ZT_ISO", value: "v3", note: "", projects: [], allowIsolated: true)
        #expect(Set(k.env(for: "/p/a", isolated: false).keys) == ["ZT_ALL", "ZT_SCOPED", "ZT_ISO"])
        #expect(Set(k.env(for: "/p/b", isolated: false).keys) == ["ZT_ALL", "ZT_ISO"])
        #expect(Set(k.env(for: "/p/a", isolated: true).keys) == ["ZT_SCOPED", "ZT_ISO"])      // isolated: only allowIsolated ones
        #expect(Set(k.env(for: "/p/b", isolated: true).keys) == ["ZT_ISO"])                   // both rules apply together
    }

    @Test func metadataUpdateKeepsTheValueAndMissingSecretsFail() throws {
        let t = TempDir(); let k = store(t); defer { cleanup(k) }
        try k.save(name: "ZT_M", value: "orig", note: "a", projects: [], allowIsolated: false)
        try k.save(name: "ZT_M", value: nil, note: "b", projects: ["/x"], allowIsolated: true)
        #expect(k.reveal("ZT_M") == "orig" && k.secrets.first?.note == "b")
        #expect(throws: KeystoreError.self) { try k.save(name: "ZT_NOPE", value: nil, note: "", projects: [], allowIsolated: false) }
        #expect(k.reveal("ZT_NOPE") == nil && !k.secrets.contains { $0.name == "ZT_NOPE" })
        try k.save(name: "ZT_M", value: "new", note: "b", projects: [], allowIsolated: false)
        #expect(k.reveal("ZT_M") == "new")
    }

    @Test func invalidNameIsRefusedBeforeTouchingTheKeychain() throws {
        let t = TempDir(); let k = store(t)
        #expect(throws: KeystoreError.self) { try k.save(name: "DYLD_INSERT_LIBRARIES", value: "x", note: "", projects: [], allowIsolated: false) }
        #expect(k.reveal("DYLD_INSERT_LIBRARIES") == nil)
    }

    @Test func aFreshInstanceRestoresEverythingAndDeleteCleansUp() throws {
        let t = TempDir(); let k = store(t); defer { cleanup(k) }
        try k.save(name: "ZT_R", value: "persisted", note: "", projects: [], allowIsolated: false)
        let again = store(t)
        #expect(again.secrets.map(\.name) == ["ZT_R"] && again.reveal("ZT_R") == "persisted")
        try again.delete("ZT_R")
        #expect(again.reveal("ZT_R") == nil && again.secrets.isEmpty)
    }
}
