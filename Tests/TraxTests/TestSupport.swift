import Foundation

/// A throwaway directory removed when the value goes away.
final class TempDir {
    let url: URL
    var path: String { url.path }
    init() {
        // Resolve symlinks so paths compare equal to what the code under test sees (/var -> /private/var).
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        url = base.appendingPathComponent("trax-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ name: String, _ text: String) -> URL {
        let f = url.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: f, atomically: true, encoding: .utf8)
        return f
    }
    func mkdir(_ name: String) -> String {
        let d = url.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.path
    }
}

/// Preferences for one test, kept in a throwaway directory. A plain suite name would leave a file in
/// ~/Library/Preferences on every run; a path as the suite name puts it where it can be removed.
final class TempDefaults: UserDefaults, @unchecked Sendable {
    private let dir: TempDir
    init() {
        dir = TempDir()
        super.init(suiteName: dir.url.appendingPathComponent("defaults").path)!
    }
}

/// Runs a command and returns its trimmed stdout; throws on a non-zero exit.
@discardableResult
func run(_ tool: String, _ args: [String], in dir: String? = nil) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
    let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
    try p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw NSError(domain: "run", code: Int(p.terminationStatus)) }
    return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
