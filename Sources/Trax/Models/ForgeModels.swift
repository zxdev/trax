import Foundation

enum ForgeKind: String, Codable {
    case agent, skill, instruction, prompt

    var symbol: String {
        switch self {
        case .agent: "person.crop.circle"
        case .skill: "wand.and.stars"
        case .instruction: "text.alignleft"
        case .prompt: "text.bubble"
        }
    }
}

/// A git repository (cloned by Trax, or a local folder used in place) holding reusable
/// agents/, skills/, instructions/ and prompts/.
struct Forge: Identifiable, Hashable, Codable {
    var id: String { name }
    let name: String
    let source: String?     // remote URL when Trax cloned it; nil for a local folder
    let path: String
}

struct ForgeItem: Identifiable, Hashable {
    let forge: String
    let kind: ForgeKind
    let name: String
    let description: String
    let url: URL            // a file, or the skill's directory
    var id: String { "\(forge)/\(kind.rawValue)/\(name)" }
}

/// Recorded in <project>/.claude/forge.lock.json so a project knows what it loaded and from which commit.
struct ForgeLockEntry: Codable, Hashable {
    let forge: String
    let kind: ForgeKind
    let name: String
    let commit: String
    let installedAt: Date
}
