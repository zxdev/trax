// TraxPTYDaemon — one daemon per Claude session.
//
//   TraxPTYDaemon --daemon <sessionId> <projectPath> [options]     (kUsage lists them)
//
// Owns the PTY that `claude` runs in, so the session survives the Trax UI
// quitting. Any number of UI clients can attach to (and detach from) the Unix
// socket at ~/.trax/sockets/<sessionId>.sock (mode 0600).
//
// Wire format, both directions: [type:1][length:4 big-endian][payload]
//   daemon -> client   0x01 PTY output      0x03 child exited (payload: 1 byte status)
//   client -> daemon   0x01 keyboard input  0x02 resize (cols:u16 BE, rows:u16 BE)
// A new client first receives the recent-output ring buffer so it can repaint.

import Foundation
import Darwin

// MARK: - Arguments

let kUsage = "usage: TraxPTYDaemon --daemon <sessionId> <projectPath> [--agent <name>] [--resume <id>] [--shell] [--isolated <sandboxDir>] [--source <project>] [--claude-arg <arg>]… [--scrub-env]\n"

let argv = CommandLine.arguments

/// All an isolated session's claude inherits. Applied twice: before the login shell, and again after it, because the
/// user's profile can export cloud keys and tokens. TRAX_SECRET_* are the secrets the user allowed.
func minimalEnvironment(_ env: [String: String], also extra: Set<String> = []) -> [String: String] {
    let keep = extra.union(["HOME", "USER", "LOGNAME", "SHELL", "PATH", "TERM", "COLORTERM", "LANG", "TMPDIR", "TZ"])
    return env.filter { keep.contains($0.key) || $0.key.hasPrefix("LC_") || $0.key.hasPrefix("TRAX_SECRET_") }
}

/// Secrets arrive as TRAX_SECRET_<NAME> (never as arguments, which `ps` shows) and reach claude as <NAME>.
func namingSecrets(_ env: [String: String]) -> [String: String] {
    let forbidden: Set<String> = ["PATH", "HOME", "SHELL", "USER", "LOGNAME", "TERM", "TMPDIR", "IFS", "PWD"]
    let prefix = "TRAX_SECRET_"
    var out = env
    for (key, value) in env where key.hasPrefix(prefix) {
        let name = String(key.dropFirst(prefix.count)), up = name.uppercased()
        if !name.isEmpty, !forbidden.contains(up), !up.hasPrefix("DYLD_"), !up.hasPrefix("LD_") { out[name] = value }
        out[key] = nil
    }
    return out
}

// `--exec-minimal <program> <args…>`: the login shell of an isolated session ends in this. PATH is the shell's.
if argv.count >= 3, argv[1] == "--exec-minimal" {
    let old = ProcessInfo.processInfo.environment
    let new = namingSecrets(minimalEnvironment(old, also: ["PWD"]))
    for key in old.keys where new[key] == nil { unsetenv(key) }
    for (key, value) in new { setenv(key, value, 1) }
    var cArgs: [UnsafeMutablePointer<CChar>?] = argv.dropFirst(2).map { strdup($0) }
    cArgs.append(nil)
    execvp(argv[2], cArgs)
    perror(argv[2])
    exit(127)
}

// `--exec <program> <args…>`: how the daemon launches its child. posix_spawn can put the child in a new session but
// can't give that session a controlling terminal, and without one Ctrl-C, resizing and hang-up never reach it.
if argv.count >= 3, argv[1] == "--exec" {
    _ = ioctl(STDIN_FILENO, UInt(TIOCSCTTY), 0)
    // The daemon ignores these, and an ignored signal stays ignored across exec.
    signal(SIGHUP, SIG_DFL)
    signal(SIGPIPE, SIG_DFL)
    var cArgs: [UnsafeMutablePointer<CChar>?] = argv.dropFirst(2).map { strdup($0) }
    cArgs.append(nil)
    execv(argv[2], cArgs)
    perror(argv[2])
    exit(127)
}

guard argv.count >= 4, argv[1] == "--daemon" else {
    fputs(kUsage, stderr)
    exit(2)
}
let sessionId = argv[2]
let projectPath = argv[3]
var agentName: String?
var resumeId: String?
var isolatedDir: String?         // this session is an isolated one (sandbox directory), for the UI
var sourceProject: String?       // the real project an isolated copy was made from
var extraClaudeArgs: [String] = []
var runShell = false             // a plain login shell instead of claude
var scrubEnv = false             // pass claude only a minimal environment
var argIndex = 4
while argIndex < argv.count {
    switch argv[argIndex] {
    case "--agent" where argIndex + 1 < argv.count:
        agentName = argv[argIndex + 1]; argIndex += 2
    case "--resume" where argIndex + 1 < argv.count:
        resumeId = argv[argIndex + 1]; argIndex += 2
    case "--isolated" where argIndex + 1 < argv.count:
        isolatedDir = argv[argIndex + 1]; argIndex += 2
    case "--claude-arg" where argIndex + 1 < argv.count:
        extraClaudeArgs.append(argv[argIndex + 1]); argIndex += 2
    case "--shell":
        runShell = true; argIndex += 1
    case "--source" where argIndex + 1 < argv.count:
        sourceProject = argv[argIndex + 1]; argIndex += 2
    case "--scrub-env":
        scrubEnv = true; argIndex += 1
    default:
        fputs(kUsage, stderr)
        exit(2)
    }
}
// The id becomes a filename; refuse anything that could escape the sockets dir.
guard !sessionId.isEmpty, !sessionId.contains("/"), !sessionId.hasPrefix(".") else {
    fputs("invalid session id\n", stderr)
    exit(2)
}

// MARK: - Paths and signals

let socketsDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".trax/sockets", isDirectory: true)
let socketPath = socketsDir.appendingPathComponent("\(sessionId).sock").path
let metaPath = socketsDir.appendingPathComponent("\(sessionId).json").path

try? FileManager.default.createDirectory(
    at: socketsDir, withIntermediateDirectories: true,
    attributes: [.posixPermissions: 0o700])
chmod(socketsDir.path, 0o700)

var stopRequested: Int32 = 0
signal(SIGPIPE, SIG_IGN)
signal(SIGHUP, SIG_IGN)
signal(SIGTERM) { _ in stopRequested = 1 }
signal(SIGINT) { _ in stopRequested = 1 }
_ = setsid()   // detach from the UI's session; harmless if already a leader

func cleanup() {
    unlink(socketPath)
    unlink(metaPath)
}

// MARK: - PTY + child

var master: Int32 = -1
var childPID: pid_t = 0

func spawnChildInPTY(cols: UInt16, rows: UInt16) {
    var slave: Int32 = -1
    var win = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
    guard openpty(&master, &slave, nil, nil, &win) == 0 else {
        perror("openpty")
        exit(1)
    }
    _ = fcntl(master, F_SETFD, FD_CLOEXEC)
    _ = fcntl(slave, F_SETFD, FD_CLOEXEC)
    _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
    let slaveName = String(cString: ttyname(slave))

    var fileActions: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&fileActions)
    defer { posix_spawn_file_actions_destroy(&fileActions) }
    // The child opens the tty in a fresh session, then `--exec` makes it the controlling terminal.
    posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, slaveName, O_RDWR, 0)
    posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDOUT_FILENO)
    posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDERR_FILENO)
    posix_spawn_file_actions_addchdir_np(&fileActions, projectPath)

    var attrs: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attrs)
    defer { posix_spawnattr_destroy(&attrs) }
    posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETSID))

    var env = ProcessInfo.processInfo.environment
    if scrubEnv { env = minimalEnvironment(env) }
    // If Trax itself was started from inside a Claude Code session, its environment carries that
    // session's markers; claude would then think it is a child session and not save its transcript.
    let sessionVars: Set<String> = [
        "CLAUDECODE", "CLAUDE_AGENT_SDK_VERSION", "CLAUDE_PID", "CLAUDE_EFFORT",
        "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_EXECPATH", "CLAUDE_CODE_EMIT_STARTUP_TIMING",
        "CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING", "CLAUDE_CODE_ENABLE_TASKS",
        "CLAUDE_CODE_QUESTION_PREVIEW_FORMAT", "CLAUDE_CODE_STARTUP_FAILURE_RESULTS",
    ]
    let sessionPrefixes = ["CLAUDE_CODE_CHILD_", "CLAUDE_CODE_MESSAGING_", "CLAUDE_CODE_SESSION_"]
    for key in Array(env.keys) where sessionVars.contains(key) || sessionPrefixes.contains(where: key.hasPrefix) {
        env[key] = nil
    }
    let minimalClaude = scrubEnv && !runShell          // its secrets are named by --exec-minimal, after the shell
    if !minimalClaude { env = namingSecrets(env) }
    env["TERM"] = "xterm-256color"
    env["COLORTERM"] = "truecolor"
    let home = NSHomeDirectory()
    let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
    env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
    var cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") }
    cEnv.append(nil)

    var claudeArgs: [String] = []
    if let agentName, !agentName.isEmpty { claudeArgs += ["--agent", agentName] }
    if let resumeId, !resumeId.isEmpty { claudeArgs += ["--resume", resumeId] }
    claudeArgs += extraClaudeArgs
    let shell = env["SHELL"] ?? "/bin/zsh"
    // Login shell so PATH/aliases match the user's terminal; args pass as "$@", never re-parsed. --shell runs an interactive shell instead of claude.
    let program = Bundle.main.executablePath ?? argv[0]
    let argvList = runShell ? [shell, "-l", "-i"]
        : minimalClaude ? [shell, "-l", "-c", "exec \"$0\" --exec-minimal claude \"$@\"", program] + claudeArgs
        : [shell, "-l", "-c", "exec claude \"$@\"", "claude"] + claudeArgs
    var cArgs: [UnsafeMutablePointer<CChar>?] = ([program, "--exec"] + argvList).map { strdup($0) }
    cArgs.append(nil)
    defer {
        for p in cArgs { free(p) }
        for p in cEnv { free(p) }
    }

    var pid: pid_t = 0
    let status = posix_spawn(&pid, program, &fileActions, &attrs, cArgs, cEnv)
    close(slave)
    guard status == 0 else {
        fputs("posix_spawn \(program): \(String(cString: strerror(status)))\n", stderr)
        cleanup()
        exit(1)
    }
    childPID = pid
}

func setWindowSize(cols: UInt16, rows: UInt16) {
    var ws = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
    _ = ioctl(master, TIOCSWINSZ, &ws)
}

func currentWindowSize() -> (cols: UInt16, rows: UInt16) {
    var ws = winsize()
    _ = ioctl(master, TIOCGWINSZ, &ws)
    return (ws.ws_col, ws.ws_row)
}

// MARK: - Listening socket (0600)

func makeListener() -> Int32 {
    unlink(socketPath)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { perror("socket"); exit(1) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: addr.sun_path)
    guard socketPath.utf8.count < capacity else {
        fputs("socket path too long (\(socketPath.utf8.count) >= \(capacity))\n", stderr)
        exit(1)
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        _ = socketPath.withCString { strncpy(raw.baseAddress!.assumingMemoryBound(to: CChar.self), $0, capacity - 1) }
    }

    let oldMask = umask(0o177)          // socket is created 0600
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    umask(oldMask)
    guard rc == 0 else { perror("bind"); exit(1) }
    chmod(socketPath, 0o600)
    guard listen(fd, 8) == 0 else { perror("listen"); exit(1) }
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    return fd
}

// MARK: - Clients

struct Client {
    var fd: Int32
    var inbuf: [UInt8] = []
    var outbuf: [UInt8] = []
    var awaitingFirstResize = true
}

var clients: [Client] = []
var ring: [UInt8] = []
let ringLimit = 256 * 1024
let outLimit = 4 * 1024 * 1024

func frame(_ type: UInt8, _ payload: ArraySlice<UInt8>) -> [UInt8] {
    let n = UInt32(payload.count)
    return [type, UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] + payload
}

func flush(_ index: Int) {
    while !clients[index].outbuf.isEmpty {
        let n = clients[index].outbuf.withUnsafeBytes { write(clients[index].fd, $0.baseAddress, $0.count) }
        if n > 0 {
            clients[index].outbuf.removeFirst(n)
        } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
            return
        } else {
            clients[index].outbuf.removeAll()
            closeClient(index)               // reaped by dropDeadClients()
            return
        }
    }
}

func enqueue(_ index: Int, _ bytes: [UInt8]) {
    guard clients[index].fd >= 0 else { return }
    if clients[index].outbuf.count + bytes.count > outLimit {
        closeClient(index)                   // too slow; drop rather than buffer forever
        return
    }
    clients[index].outbuf += bytes
    flush(index)
}

func broadcast(_ bytes: [UInt8]) {
    let f = frame(0x01, bytes[...])
    for i in clients.indices { enqueue(i, f) }
}

func dropDeadClients() {
    clients.removeAll { $0.fd < 0 }
}

func closeClient(_ index: Int) {
    if clients[index].fd >= 0 { close(clients[index].fd) }
    clients[index].fd = -1
}

func acceptClients(_ listener: Int32) {
    while true {
        let fd = accept(listener, nil, nil)
        if fd < 0 { return }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        clients.append(Client(fd: fd))
        if !ring.isEmpty { enqueue(clients.count - 1, frame(0x01, ring[...])) }
    }
}

// Keyboard input waits here until the program takes it. Writing in a loop instead would stop the daemon reading
// output, and a program that echoes while it reads would then stall, losing the rest of a large paste.
var inputQueue: [UInt8] = []

func flushInput() {
    while !inputQueue.isEmpty {
        let n = inputQueue.withUnsafeBytes { write(master, $0.baseAddress, $0.count) }
        if n > 0 { inputQueue.removeFirst(n) }
        else if n < 0 && errno == EINTR { continue }
        else { if n < 0 && errno != EAGAIN { inputQueue.removeAll() }; return }
    }
}

func handleFrame(clientIndex: Int, type: UInt8, payload: ArraySlice<UInt8>) {
    switch type {
    case 0x01:
        guard spawned else { return }
        guard inputQueue.count + payload.count <= outLimit else { return }
        inputQueue += payload
        flushInput()
    case 0x02 where payload.count == 4:
        let b = Array(payload)
        let cols = UInt16(b[0]) << 8 | UInt16(b[1])
        let rows = UInt16(b[2]) << 8 | UInt16(b[3])
        guard cols > 0, rows > 1 else { return }
        if !spawned {
            pendingCols = cols; pendingRows = rows; sizeKnown = true
            clients[clientIndex].awaitingFirstResize = false
            return
        }
        // A freshly attached client has just replayed raw history; if the size is
        // unchanged there'd be no SIGWINCH, so nudge it to make claude repaint.
        if clients[clientIndex].awaitingFirstResize, currentWindowSize() == (cols, rows) {
            setWindowSize(cols: cols, rows: rows - 1)
        }
        clients[clientIndex].awaitingFirstResize = false
        setWindowSize(cols: cols, rows: rows)
    default:
        break
    }
}

func readClient(_ index: Int) {
    var buf = [UInt8](repeating: 0, count: 16 * 1024)
    var hungUp = false
    while true {
        let n = read(clients[index].fd, &buf, buf.count)
        if n > 0 { clients[index].inbuf += buf[0..<n]; continue }
        if n < 0 && (errno == EAGAIN || errno == EINTR) { break }
        hungUp = true                         // EOF or hard error; what it sent before that still counts
        break
    }
    while clients[index].inbuf.count >= 5 {
        let h = clients[index].inbuf
        let len = Int(UInt32(h[1]) << 24 | UInt32(h[2]) << 16 | UInt32(h[3]) << 8 | UInt32(h[4]))
        if len > 1 << 20 { closeClient(index); return }
        guard h.count >= 5 + len else { break }
        handleFrame(clientIndex: index, type: h[0], payload: h[5..<(5 + len)])
        clients[index].inbuf.removeFirst(5 + len)
    }
    if hungUp { closeClient(index) }
}

// MARK: - Main loop

// claude is launched only once the first client reports its terminal size (or after a short timeout), so it never
// renders at one size and is then resized: a TUI redrawn after a reflow comes out garbled.
var spawned = false
var sizeKnown = false
var pendingCols: UInt16 = 120, pendingRows: UInt16 = 36
let spawnDeadline = Date().addingTimeInterval(4)
let listener = makeListener()

var meta: [String: Any] = [
    "sessionId": sessionId,
    "pid": Int(getpid()),
    "projectPath": projectPath,
    "startedAt": Date().timeIntervalSince1970,
    "socketPath": socketPath,
]
if let isolatedDir {
    meta["isolated"] = true
    meta["sandboxDir"] = isolatedDir
    meta["sourceProject"] = sourceProject ?? projectPath
}
if runShell { meta["shell"] = true }
if let data = try? JSONSerialization.data(withJSONObject: meta) {
    FileManager.default.createFile(atPath: metaPath, contents: data, attributes: [.posixPermissions: 0o600])
}

var exitStatus: Int32 = 0
var childExited = false
var reaped = false

func reapChild() {
    var st: Int32 = 0
    if waitpid(childPID, &st, WNOHANG) == childPID {
        exitStatus = (st & 0x7f) == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f)
        childExited = true
        reaped = true
    }
}

func drainMaster() {
    var buf = [UInt8](repeating: 0, count: 32 * 1024)
    while true {
        let n = read(master, &buf, buf.count)
        if n > 0 {
            let chunk = Array(buf[0..<n])
            ring += chunk
            if ring.count > ringLimit { ring.removeFirst(ring.count - ringLimit) }
            broadcast(chunk)
        } else if n < 0 && errno == EINTR {
            continue
        } else {
            if n == 0 || (n < 0 && errno != EAGAIN) { childExited = true }
            return
        }
    }
}

while stopRequested == 0 && !childExited {
    if !spawned && (sizeKnown || Date() > spawnDeadline) {
        spawnChildInPTY(cols: pendingCols, rows: pendingRows)
        spawned = true
    }
    var pfds = [pollfd(fd: listener, events: Int16(POLLIN), revents: 0),
                pollfd(fd: spawned ? master : -1, events: Int16(inputQueue.isEmpty ? POLLIN : POLLIN | POLLOUT), revents: 0)]
    for c in clients {
        var ev = Int16(POLLIN)
        if !c.outbuf.isEmpty { ev |= Int16(POLLOUT) }
        pfds.append(pollfd(fd: c.fd, events: ev, revents: 0))
    }
    _ = poll(&pfds, nfds_t(pfds.count), spawned ? 500 : 50)

    if pfds[0].revents & Int16(POLLIN) != 0 { acceptClients(listener) }
    if pfds[1].revents & Int16(POLLIN | POLLHUP) != 0 { drainMaster() }
    if pfds[1].revents & Int16(POLLOUT) != 0 { flushInput() }
    for i in 0..<(pfds.count - 2) where i < clients.count && clients[i].fd == pfds[i + 2].fd {
        let rev = pfds[i + 2].revents
        if rev & Int16(POLLOUT) != 0 { flush(i) }
        if rev & Int16(POLLIN | POLLHUP | POLLERR) != 0 { readClient(i) }
    }
    dropDeadClients()
    if spawned { reapChild() }
}

if spawned {
    if stopRequested != 0 && !childExited { kill(childPID, SIGHUP) }
    drainMaster()
    for _ in 0..<20 where !reaped { reapChild(); if !reaped { usleep(50_000) } }
}
let exitFrame = frame(0x03, [UInt8(truncatingIfNeeded: exitStatus)][...])
for i in clients.indices { enqueue(i, exitFrame) }
usleep(100_000)
for i in clients.indices { closeClient(i) }
close(listener)
cleanup()
exit(0)
