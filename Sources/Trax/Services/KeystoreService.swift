import Foundation
import Combine
import Security

enum KeystoreError: LocalizedError {
    case badName(String), keychain(OSStatus), missing(String), store(String)
    var errorDescription: String? {
        switch self {
        case .badName(let n): "“\(n)” isn't allowed as a secret name. Use letters, digits and underscores, and don't override PATH, HOME, SHELL, USER, TERM, TMPDIR a DYLD_/LD_ variable, or start with TRAX_."
        case .keychain(let s): "Keychain error \(s): \((SecCopyErrorMessageString(s, nil) as String?) ?? "unknown")"
        case .missing(let n): "No secret named \(n)."
        case .store(let m): m
        }
    }
}

/// Thin wrapper over generic-password Keychain items. The service name namespaces Trax's items.
struct KeychainStore {
    let service: String

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func set(_ value: String, for account: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(account)
            add[kSecValueData as String] = data
            let s = SecItemAdd(add as CFDictionary, nil)
            guard s == errSecSuccess else { throw KeystoreError.keychain(s) }
        } else if status != errSecSuccess {
            throw KeystoreError.keychain(status)
        }
    }

    func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

@MainActor
final class KeystoreService: ObservableObject {
    @Published private(set) var secrets: [SecretMeta] = []
    /// Set if keystore.json exists but can't be read. Nothing is saved then, so the file isn't overwritten.
    @Published private(set) var loadError: String?

    private let keychain: KeychainStore
    private let file: URL

    init(service: String = "com.trax.keystore",
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        keychain = KeychainStore(service: service)
        file = home.appendingPathComponent(".trax/keystore.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        do { secrets = try dec.decode([SecretMeta].self, from: Data(contentsOf: file)).sorted { $0.name < $1.name } }
        catch { loadError = "~/.trax/keystore.json can't be read, so secrets are off until it's repaired or moved away. Their values are still in your Keychain." }
    }

    nonisolated static func isValidName(_ n: String) -> Bool {
        guard !n.isEmpty, n.count <= 64, n.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else { return false }
        let up = n.uppercased()
        if up.hasPrefix("DYLD_") || up.hasPrefix("LD_") || up.hasPrefix("TRAX_") { return false }
        return !["PATH", "HOME", "SHELL", "USER", "LOGNAME", "TERM", "TMPDIR", "IFS", "PWD"].contains(up)
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(secrets).write(to: file, options: .atomic)
        chmod(file.path, 0o600)
    }

    /// Creates or updates a secret. Pass `value: nil` to change only the metadata of an existing one.
    func save(name: String, value: String?, note: String, projects: [String], allowIsolated: Bool) throws {
        if let loadError { throw KeystoreError.store(loadError) }
        guard Self.isValidName(name) else { throw KeystoreError.badName(name) }
        if let value { try keychain.set(value, for: name) }
        else if keychain.get(name) == nil { throw KeystoreError.missing(name) }
        let created = secrets.first { $0.name == name }?.createdAt ?? Date()
        secrets.removeAll { $0.name == name }
        secrets.append(SecretMeta(name: name, note: note, projects: projects, allowIsolated: allowIsolated, createdAt: created))
        secrets.sort { $0.name < $1.name }
        try persist()
    }

    func delete(_ name: String) throws {
        if let loadError { throw KeystoreError.store(loadError) }
        keychain.delete(name)
        secrets.removeAll { $0.name == name }
        try persist()
    }

    /// Only for an explicit "Reveal" by the user.
    func reveal(_ name: String) -> String? { keychain.get(name) }

    /// Every stored value, for redacting transcripts before they leave the machine. Throws if the names are unknown:
    /// an empty answer would let every secret through.
    func allValues() throws -> [String: String] {
        if let loadError { throw KeystoreError.store(loadError) }
        return Dictionary(uniqueKeysWithValues: secrets.compactMap { s in keychain.get(s.name).map { (s.name, $0) } })
    }

    /// The environment to inject into a session. Isolated sessions get only secrets flagged allowIsolated.
    func env(for project: String, isolated: Bool) -> [String: String] {
        var out: [String: String] = [:]
        for s in secrets {
            if isolated && !s.allowIsolated { continue }
            if !s.projects.isEmpty && !s.projects.contains(project) { continue }
            if let v = keychain.get(s.name) { out[s.name] = v }
        }
        return out
    }
}
