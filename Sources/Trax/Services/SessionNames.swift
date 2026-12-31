import Foundation

/// Names given with Rename…, by `ClaudeSession.nameKey`. They are Trax's own labels: the session is never told.
struct SessionNames {
    private(set) var byKey: [String: String] = [:]
    /// Set if names.json exists but can't be read. Nothing is saved then, so the file isn't overwritten.
    private(set) var loadError: String?
    private let file: URL

    struct Unreadable: LocalizedError { let errorDescription: String? }

    init(home: URL) {
        file = home.appendingPathComponent(".trax/names.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do { byKey = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file)) }
        catch { loadError = "~/.trax/names.json can't be read, so sessions can't be renamed until it's repaired or moved away." }
    }

    /// `nil` takes the name away.
    mutating func set(_ name: String?, for keys: [String]) throws {
        var new = byKey
        for k in keys { new[k] = name }
        guard new != byKey else { return }
        if let loadError { throw Unreadable(errorDescription: loadError) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(new).write(to: file, options: .atomic)
        chmod(file.path, 0o600)
        byKey = new
    }
}
