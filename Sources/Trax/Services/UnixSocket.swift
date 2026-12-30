import Foundation
import Darwin

/// Client side of the PTY daemon protocol: frames are [type:1][length:4 big-endian][payload].
enum UnixSocket {
    static func connect(path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < capacity else { close(fd); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            _ = path.withCString { strncpy(raw.baseAddress!.assumingMemoryBound(to: CChar.self), $0, capacity - 1) }
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { close(fd); return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    static func frame(_ type: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let n = UInt32(payload.count)
        return [type, UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] + payload
    }

    @discardableResult
    static func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress!.advanced(by: offset), bytes.count - offset) }
            if n > 0 { offset += n; continue }
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            return false
        }
        return true
    }

    /// Types `text` into a live session as a bracketed paste (so newlines don't submit the prompt).
    /// The text is NOT submitted; the user reviews it and presses Return.
    static func paste(_ text: String, toSocket path: String) -> Bool {
        guard let fd = connect(path: path) else { return false }
        let bytes = Array("\u{1b}[200~".utf8) + Array(pasteable(text).utf8) + Array("\u{1b}[201~".utf8)
        let sent = writeAll(fd, frame(0x01, bytes))
        // Daemons started by an older Trax throw away input that arrives together with the hang-up, so give them time to read it first.
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { close(fd) }
        return sent
    }

    /// Drops control characters other than newline and tab. An embedded "end of paste" sequence would otherwise let the
    /// rest of the text act as keystrokes, including Return.
    static func pasteable(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for u in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars
        where u == "\n" || u == "\t" || !(u.value < 0x20 || (0x7f...0x9f).contains(u.value)) { out.append(u) }
        return String(out)
    }
}
