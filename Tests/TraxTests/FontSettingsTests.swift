import Foundation
import Testing
@testable import Trax

@MainActor @Suite struct FontSettingsTests {
    private func defaults() -> UserDefaults { TempDefaults() }

    @Test func startsAtTheDefaultSize() {
        let f = FontSettings(defaults: defaults())
        #expect(f.terminal == 13 && f.editor == 13)
    }

    @Test func panesHaveSeparateSizes() {
        let f = FontSettings(defaults: defaults())
        f.bump(.terminal, by: 3); f.bump(.editor, by: -2)
        #expect(f.terminal == 16 && f.editor == 11)
        f.reset(.terminal)
        #expect(f.terminal == 13 && f.editor == 11)
    }

    @Test func clampsToTheRange() {
        let f = FontSettings(defaults: defaults())
        f.bump(.terminal, by: 1_000); f.bump(.editor, by: -1_000)
        #expect(f.terminal == FontSettings.range.upperBound && f.editor == FontSettings.range.lowerBound)
    }

    @Test func persistsAndIgnoresCorruptStoredValues() {
        let d = defaults()
        FontSettings(defaults: d).bump(.editor, by: 5)
        #expect(FontSettings(defaults: d).editor == 18)
        d.set(9_999.0, forKey: "trax.fontSize.terminal")
        #expect(FontSettings(defaults: d).terminal == FontSettings.range.upperBound)
    }
}
