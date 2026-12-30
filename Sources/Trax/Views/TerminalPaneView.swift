import SwiftUI
import SwiftTerm
import Darwin

/// Hosts the terminal inset from the pane's edges so text isn't hard against the border. The terminal's own frame is
/// the inset area, so the column/row count the PTY is told about matches what is actually visible.
final class TerminalContainer: NSView {
    static let inset = NSEdgeInsets(top: 6, left: 12, bottom: 4, right: 10)
    /// Lines of history kept per terminal (SwiftTerm's own default is 500).
    static let scrollbackLines = 4000
    let terminal: TerminalView = {
        var options = TerminalOptions.default
        options.scrollback = TerminalContainer.scrollbackLines
        return TerminalView(frame: .zero, font: nil, options: options)
    }()
    /// Set for the visible tab so it takes the keyboard as soon as it is in a window.
    var wantsFocus = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        terminal.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminal)
        let i = Self.inset
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: leadingAnchor, constant: i.left),
            terminal.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -i.right),
            terminal.topAnchor.constraint(equalTo: topAnchor, constant: i.top),
            terminal.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -i.bottom),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// One explicit colour for the terminal and its margin. (SwiftTerm's `nativeBackgroundColor` default is not the
    /// black it draws, so reading it back gave a white margin around a black terminal.)
    static let background = NSColor.black

    override func layout() {
        super.layout()
        terminal.nativeBackgroundColor = Self.background
        layer?.backgroundColor = Self.background.cgColor
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus, let window { DispatchQueue.main.async { window.makeFirstResponder(self.terminal) } }
    }

    /// Clicking the margin focuses the terminal too.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(terminal) }
}

/// Attaches a SwiftTerm view to a session's PTY daemon over its Unix socket.
/// Frames: [type:1][len:4 BE][payload]. See Sources/TraxPTYDaemon/main.swift.
struct TerminalPaneView: NSViewRepresentable {
    let socketPath: String
    var isActive = true
    var fontSize: Double = 13

    func makeNSView(context: Context) -> TerminalContainer {
        let container = TerminalContainer()
        container.wantsFocus = isActive
        let terminal = container.terminal
        terminal.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        terminal.terminalDelegate = context.coordinator
        context.coordinator.terminalView = terminal
        context.coordinator.connect(path: socketPath)
        DispatchQueue.main.async { terminal.window?.makeFirstResponder(terminal) }
        return container
    }

    func updateNSView(_ container: TerminalContainer, context: Context) {
        let nsView = container.terminal
        container.wantsFocus = isActive
        // Changing the font re-lays out the grid; SwiftTerm then reports the new cols/rows and the daemon resizes the PTY.
        if abs(nsView.font.pointSize - fontSize) > 0.01 {
            nsView.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }
        // Hidden tabs stay connected; the visible one takes the keyboard.
        if isActive, nsView.window?.firstResponder !== nsView { DispatchQueue.main.async { nsView.window?.makeFirstResponder(nsView) } }
    }

    static func dismantleNSView(_ container: TerminalContainer, coordinator: Coordinator) {
        coordinator.disconnect()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, TerminalViewDelegate {
        weak var terminalView: TerminalView?
        private var socketFD: Int32 = -1
        private let writeLock = NSLock()
        private var lastSize = (cols: 0, rows: 0)   // layout may precede the connection


        // MARK: socket

        func connect(path: String) {
            guard let fd = UnixSocket.connect(path: path) else {
                terminalView?.feed(text: "\r\n[trax] could not connect to session socket\r\n")
                return
            }
            socketFD = fd

            // Tell the daemon our size so claude lays out for this window.
            if lastSize.cols > 0 { sendResize(cols: lastSize.cols, rows: lastSize.rows) }

            Thread.detachNewThread { [weak self] in
                var header = [UInt8](repeating: 0, count: 5)
                while Self.readExact(fd: fd, into: &header, count: 5) {
                    let len = Int(UInt32(header[1]) << 24 | UInt32(header[2]) << 16 | UInt32(header[3]) << 8 | UInt32(header[4]))
                    guard len <= 16 << 20 else { break }
                    var payload = [UInt8](repeating: 0, count: len)
                    if len > 0, !Self.readExact(fd: fd, into: &payload, count: len) { break }
                    let type = header[0]
                    DispatchQueue.main.async {
                        guard let self, self.socketFD == fd, let view = self.terminalView else { return }
                        if type == 0x01 {
                            view.feed(byteArray: payload[...])
                        } else if type == 0x03 {
                            view.feed(text: "\r\n[trax] session ended (exit \(payload.first ?? 0))\r\n")
                        }
                    }
                }
                // Only this thread closes the descriptor, also after disconnect() or once the view is gone.
                DispatchQueue.main.async { [weak self] in
                    if self?.socketFD == fd { self?.socketFD = -1 }
                    close(fd)
                }
            }
        }

        func disconnect() {
            let fd = socketFD
            socketFD = -1
            if fd >= 0 {
                shutdown(fd, SHUT_RDWR)   // wakes the reader thread; it exits on EOF
            }
        }

        nonisolated private static func readExact(fd: Int32, into buffer: inout [UInt8], count: Int) -> Bool {
            var offset = 0
            while offset < count {
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress!.advanced(by: offset), count - offset) }
                if n > 0 { offset += n; continue }
                if n < 0 && errno == EINTR { continue }
                return false
            }
            return true
        }

        private func writeAll(_ bytes: [UInt8]) {
            let fd = socketFD
            guard fd >= 0 else { return }
            writeLock.lock(); defer { writeLock.unlock() }
            UnixSocket.writeAll(fd, bytes)
        }

        private func sendResize(cols: Int, rows: Int) {
            let c = UInt16(clamping: cols), r = UInt16(clamping: rows)
            writeAll(UnixSocket.frame(0x02, [UInt8(c >> 8), UInt8(c & 0xff), UInt8(r >> 8), UInt8(r & 0xff)]))
        }

        // MARK: TerminalViewDelegate

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            // In pieces: the daemon hangs up on a frame over 1 MB, which a large paste would be.
            for start in stride(from: data.startIndex, to: data.endIndex, by: 64 << 10) {
                writeAll(UnixSocket.frame(0x01, Array(data[start..<min(start + (64 << 10), data.endIndex)])))
            }
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            lastSize = (newCols, newRows)
            sendResize(cols: newCols, rows: newRows)
        }

        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
        }
        func bell(source: TerminalView) { NSSound.beep() }
        func clipboardCopy(source: TerminalView, content: Data) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(content, forType: .string)
        }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
