import Foundation

/// Everything about a secret except its value (the value lives only in the macOS Keychain).
struct SecretMeta: Identifiable, Hashable, Codable {
    var id: String { name }
    let name: String            // the environment variable name
    var note: String
    /// Project paths that receive it. Empty means every project.
    var projects: [String]
    /// Whether isolated (sandboxed) sessions may receive it. Off by default: isolated means "no secrets unless granted".
    var allowIsolated: Bool
    let createdAt: Date

    var scopeLabel: String { projects.isEmpty ? "All projects" : "\(projects.count) project\(projects.count == 1 ? "" : "s")" }
}
