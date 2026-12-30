import Testing
@testable import Trax

@Suite struct TokenUsageTests {
    @Test func totalsAndFreshExcludeCacheReads() {
        let u = TokenUsage(input: 10, output: 20, cacheRead: 1_000_000, cacheWrite: 5)
        #expect(u.total == 1_000_035)
        #expect(u.fresh == 35)        // cache reads re-count the same context every turn, so they're left out
    }

    @Test func addsFieldwise() {
        let s = TokenUsage(input: 1, output: 2, cacheRead: 3, cacheWrite: 4) + TokenUsage(input: 10, output: 20, cacheRead: 30, cacheWrite: 40)
        #expect(s == TokenUsage(input: 11, output: 22, cacheRead: 33, cacheWrite: 44))
    }

    @Test(arguments: [(0, "0"), (999, "999"), (1_000, "1.0k"), (12_345, "12.3k"), (999_999, "1000.0k"), (1_000_000, "1.00M"), (2_310_000, "2.31M")])
    func compactFormatting(n: Int, expected: String) {
        #expect(TokenUsage.compact(n) == expected)
    }
}
