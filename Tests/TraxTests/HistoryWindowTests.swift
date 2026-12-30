import Foundation
import Testing
@testable import Trax

@Suite struct HistoryWindowTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func cutoffsAreRelativeToNow() {
        #expect(HistoryWindow.day.cutoff(now: now) == now.addingTimeInterval(-86_400))
        #expect(HistoryWindow.week.cutoff(now: now) == now.addingTimeInterval(-7 * 86_400))
        #expect(HistoryWindow.month.cutoff(now: now) == now.addingTimeInterval(-30 * 86_400))
    }

    @Test func allHasNoLimitAndNoneHidesEverything() {
        #expect(HistoryWindow.all.cutoff(now: now) == nil)
        // Any real file date is older than the cutoff, so nothing passes the `>=` test.
        #expect(Date() < HistoryWindow.none.cutoff(now: now)!)
    }

    @Test func storedValueRoundTripsAndFallsBackToTheDefault() {
        let d = TempDefaults()
        #expect(HistoryWindow.stored(in: d) == .default)
        d.set("month", forKey: "trax.historyWindow")
        #expect(HistoryWindow.stored(in: d) == .month)
        d.set("garbage", forKey: "trax.historyWindow")
        #expect(HistoryWindow.stored(in: d) == .default)
    }
}
