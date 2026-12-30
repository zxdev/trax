import Foundation
import AppKit
import WebKit

/// Text sizes for the terminal and the editor, remembered across launches.
@MainActor
final class FontSettings: ObservableObject {
    static let range: ClosedRange<Double> = 8...36
    static let defaultSize = 13.0

    @Published private(set) var terminal: Double
    @Published private(set) var editor: Double

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load(_ key: String) -> Double {
            let v = defaults.double(forKey: key)
            return v == 0 ? FontSettings.defaultSize : min(max(v, FontSettings.range.lowerBound), FontSettings.range.upperBound)
        }
        terminal = load("trax.fontSize.terminal")
        editor = load("trax.fontSize.editor")
    }

    enum Target { case terminal, editor }

    /// The pane that has the keyboard: a text view or the preview means the editor, anything else (the terminal) means the terminal.
    static func focusedTarget() -> Target {
        let focus = NSApp.keyWindow?.firstResponder
        return focus is NSTextView || focus is WKWebView ? .editor : .terminal
    }

    func bump(_ target: Target? = nil, by step: Double) {
        set(target ?? Self.focusedTarget(), (current(target ?? Self.focusedTarget()) + step))
    }

    func reset(_ target: Target? = nil) { set(target ?? Self.focusedTarget(), Self.defaultSize) }

    func current(_ t: Target) -> Double { t == .terminal ? terminal : editor }

    private func set(_ t: Target, _ value: Double) {
        let v = min(max(value, Self.range.lowerBound), Self.range.upperBound)
        switch t {
        case .terminal: terminal = v; defaults.set(v, forKey: "trax.fontSize.terminal")
        case .editor: editor = v; defaults.set(v, forKey: "trax.fontSize.editor")
        }
    }
}
