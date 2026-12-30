import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The rendered side of the editor. It shows what `MarkdownHTML` made of the text, and images stored on this Mac. Two things
/// keep a document from reaching the network: `MarkdownHTML` writes no web images, handlers or scripts, and the view blocks
/// every request. A Content-Security-Policy would add nothing, because WebKit ignores it for HTML an app inserts.
struct MarkdownPreview: NSViewRepresentable {
    let text: String
    let file: URL
    let fontSize: Double
    let openFile: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(file: file) }

    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.openFile = openFile
        context.coordinator.show(text, fontSize, in: view)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.update?.cancel() }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let page: URL           // the file's address in the page, which relative links and images start from
        var openFile: ((URL) -> Void)?
        var update: Task<Void, Never>?
        private var shown: (text: String, size: Double)?
        private var html = ""
        private var mayLoad = false     // only the page itself may load; links go through `follow`
        private var loaded = false

        init(file: URL) { page = LocalImages.address(of: file) }

        func makeView() -> WKWebView {
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            config.websiteDataStore = .nonPersistent()
            config.setURLSchemeHandler(LocalImages(), forURLScheme: LocalImages.scheme)
            let view = WKWebView(frame: .zero, configuration: config)
            view.underPageBackgroundColor = .textBackgroundColor
            view.navigationDelegate = self
            Task { [weak self] in
                // Without the block nothing is shown, rather than shown unprotected.
                guard let rules = try? await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "trax-preview", encodedContentRuleList: Self.noNetwork) else { return }
                view.configuration.userContentController.add(rules)
                self?.load(view)
            }
            return view
        }

        private func load(_ view: WKWebView) {
            mayLoad = true; loaded = false
            view.loadHTMLString(Self.page, baseURL: page)
        }

        func show(_ text: String, _ size: Double, in view: WKWebView) {
            guard shown?.text != text || shown?.size != size else { return }
            let typing = shown != nil && shown?.text != text
            shown = (text, size)
            update?.cancel()
            update = Task { [weak self, weak view] in
                if typing { try? await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled else { return }
                let html = await Task.detached(priority: .userInitiated) { MarkdownHTML.body(text) }.value
                guard !Task.isCancelled, let self, let view else { return }
                self.html = html
                if self.loaded { self.fill(view) }
            }
        }

        /// Replaces the content in place, which keeps the scroll position.
        private func fill(_ view: WKWebView) {
            view.callAsyncJavaScript(
                "document.documentElement.style.fontSize = size + 'px'; document.body.innerHTML = html",
                arguments: ["html": html.isEmpty ? "<p class=\"empty\">Nothing to preview yet.</p>" : html, "size": shown?.size ?? 13],
                in: nil, in: .defaultClient)
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { loaded = true; fill(view) }
        func webViewWebContentProcessDidTerminate(_ view: WKWebView) { load(view) }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if mayLoad, action.navigationType == .other { mayLoad = false; return .allow }
            guard action.navigationType == .linkActivated else { return .cancel }
            if url.fragment != nil, LocalImages.file(at: url) == LocalImages.file(at: page) { return .allow }     // a heading in this file
            follow(url)
            return .cancel
        }

        /// Never opens a local file with its own app: a document could point at a program.
        private func follow(_ url: URL) {
            if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) { NSWorkspace.shared.open(url); return }
            guard let file = LocalImages.file(at: url) else { return }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder) else {
                let alert = NSAlert()
                alert.messageText = "\(file.lastPathComponent) isn't there"
                alert.informativeText = "The link points to \(file.path)."
                alert.runModal()
                return
            }
            let isText = file.pathExtension.isEmpty || UTType(filenameExtension: file.pathExtension)?.conforms(to: .text) == true
                || MarkdownHTML.canPreview(file)
            if isText, !isFolder.boolValue { openFile?(file) } else { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }

        /// One rule per scheme: the patterns can't contain alternatives.
        static let noNetwork = "[" + ["http", "ws", "ftp"].map {
            #"{"trigger": {"url-filter": "^\#($0)"}, "action": {"type": "block"}}"#
        }.joined(separator: ",") + "]"

        private static let page = """
            <!DOCTYPE html><html><head><meta charset="utf-8">
            <style>
            :root { color-scheme: light dark; --fg: #1f2328; --bg: #ffffff; --soft: #59636e; --line: #d1d9e0; --fill: #818b981f; --link: #0969da }
            @media (prefers-color-scheme: dark) { :root { --fg: #d4d4d4; --bg: #1e1e1e; --soft: #9198a1; --line: #3d444d; --fill: #656c7633; --link: #4daafc } }
            body { font: 1rem/1.6 -apple-system, sans-serif; color: var(--fg); background: var(--bg); margin: 0; padding: 14px 22px 40px; overflow-wrap: break-word }
            body > :first-child { margin-top: 0 }
            h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.6em 0 .7em; font-weight: 600 }
            h1 { font-size: 2em } h2 { font-size: 1.5em } h3 { font-size: 1.25em } h4 { font-size: 1em } h5 { font-size: .9em } h6 { font-size: .85em; color: var(--soft) }
            h1, h2 { padding-bottom: .3em; border-bottom: 1px solid var(--line) }
            p, ul, ol, pre, table, blockquote, details { margin: 0 0 1em }
            ul, ol { padding-left: 2em } li { margin: .25em 0 }
            li > p { margin: 0 } li > p + p, li > p + pre, li > pre + p { margin-top: .7em } li > ul, li > ol { margin: 0 }
            li:has(> p > input:first-child) { list-style: none } li > p > input:first-child { margin: 0 .4em 0 -1.5em; vertical-align: -.1em }
            a { color: var(--link); text-decoration: none } a:hover { text-decoration: underline }
            code, pre, kbd { font-family: ui-monospace, Menlo, monospace; font-size: .88em }
            code { background: var(--fill); padding: .2em .4em; border-radius: 5px }
            td code { white-space: nowrap }
            pre { background: var(--fill); padding: 12px 14px; border-radius: 6px; overflow-x: auto; line-height: 1.45 }
            pre code { background: none; padding: 0; font-size: 1em }
            kbd { border: 1px solid var(--line); border-radius: 5px; padding: .1em .4em }
            blockquote { border-left: .25em solid var(--line); padding: 0 1em; color: var(--soft) } blockquote > :last-child { margin-bottom: 0 }
            table { border-collapse: collapse; display: block; overflow-x: auto; width: max-content; max-width: 100% }
            th, td { border: 1px solid var(--line); padding: 5px 12px; vertical-align: top } th { font-weight: 600 }
            .front { font-size: .88em; color: var(--soft) } .front th { text-align: left } .front td { white-space: pre-wrap }
            hr { border: 0; border-top: 1px solid var(--line); margin: 1.6em 0 } img { max-width: 100%; height: auto } .empty { color: var(--soft) }
            </style></head><body></body></html>
            """
    }
}

/// Gives the page the images a document refers to, read from disk, and nothing else.
private final class LocalImages: NSObject, WKURLSchemeHandler {
    static let scheme = "trax-doc"

    static func address(of file: URL) -> URL {
        var c = URLComponents()
        c.scheme = scheme; c.host = "local"; c.path = file.path
        return c.url!
    }

    static func file(at address: URL) -> URL? {
        address.scheme == scheme ? URL(fileURLWithPath: address.path).standardizedFileURL : nil
    }

    func webView(_ view: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = Self.file(at: url),
              let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image), let mime = type.preferredMIMEType,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ view: WKWebView, stop task: WKURLSchemeTask) {}
}
