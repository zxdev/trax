import Foundation

/// Text files that belong to the user, which must not be lost on the way to being rewritten.
enum TextFile {
    /// Nil when there is no file. Any other failure (not UTF-8, no permission) throws: taking it for empty and
    /// writing would destroy it.
    static func read(_ url: URL) throws -> String? {
        do { return try String(contentsOf: url, encoding: .utf8) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// Writes through a symlink, so a CLAUDE.md that links to another file stays a link.
    static func write(_ text: String, to url: URL) throws {
        // By hand: resolvingSymlinksInPath() leaves a link whose target doesn't exist yet, and writing would replace it.
        var target = url
        for _ in 0..<32 {
            guard let next = try? FileManager.default.destinationOfSymbolicLink(atPath: target.path) else { break }
            target = URL(fileURLWithPath: next, relativeTo: target.deletingLastPathComponent()).standardizedFileURL
        }
        try text.write(to: target, atomically: true, encoding: .utf8)
    }
}
