import Testing
import Foundation
import NexioDomain
import NexioStore
@testable import NexioUI

struct InsightsSummaryTests {
    private func rec(_ media: String?, _ metric: String, _ value: Double, at: Int64) -> AnalyticsRecord {
        AnalyticsRecord(mediaId: media, metric: metric, value: value, capturedAt: at)
    }
    private let day: Int64 = 86_400_000

    @Test func onlyTheNewestReadingOfEachPostAndMetricCounts() {
        let records = [rec("a", "reach", 100, at: 1 * day), rec("a", "reach", 150, at: 2 * day), rec("b", "reach", 40, at: 1 * day), rec("a", "likes", 9, at: 2 * day)]
        let latest = InsightsSummary.latest(records, since: 0)
        #expect(latest.count == 3)
        let totals = Dictionary(uniqueKeysWithValues: InsightsSummary.totals(latest).map { ($0.metric, $0.total) })
        #expect(totals["reach"] == 190)      // 150 + 40, the older 100 is not added again
        #expect(totals["likes"] == 9)
    }

    @Test func readingsOutsideThePeriodAreIgnored() {
        let records = [rec("a", "reach", 100, at: 1 * day), rec("a", "reach", 120, at: 10 * day)]
        #expect(InsightsSummary.latest(records, since: 5 * day).map(\.value) == [120])
        #expect(InsightsSummary.latest(records, since: 11 * day).isEmpty)
    }

    @Test func noReadingsGiveNoNumbersNotZeros() {
        #expect(InsightsSummary.totals([]).isEmpty)
        #expect(InsightsSummary.perPost([], metric: "reach").isEmpty)
        #expect(InsightsSummary.daily([], metric: "reach").isEmpty)
    }

    @Test func postsAreRankedByTheChosenMetric() {
        let latest = InsightsSummary.latest([rec("a", "reach", 10, at: 1), rec("b", "reach", 30, at: 1), rec("c", "reach", 20, at: 1), rec("b", "likes", 99, at: 1)], since: 0)
        #expect(InsightsSummary.perPost(latest, metric: "reach").map(\.mediaId) == ["b", "c", "a"])
    }

    @Test func theDailySeriesCarriesEachPostsLastValueForward() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let start = Int64(cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12))!.timeIntervalSince1970 * 1000)
        let records = [rec("a", "reach", 100, at: start), rec("b", "reach", 50, at: start), rec("a", "reach", 160, at: start + 2 * day)]
        let series = InsightsSummary.daily(records, metric: "reach", calendar: cal)
        #expect(series.count == 2)                        // readings exist on two different days
        #expect(series[0].total == 150)                   // a 100 + b 50
        #expect(series[1].total == 210)                   // a 160 + b still 50
    }

    @Test func metricNamesAreReadable() {
        #expect(InsightsSummary.label("total_interactions") == "Total interactions")
        #expect(InsightsSummary.label("reach") == "Reach")
    }

    @Test func storedReadingsComeBackOldestFirstAndHonourTheStartTime() async throws {
        let repo = SqlInstagramRepository(try NexioDatabase.inMemory())
        try await repo.saveAnalytics([rec("a", "reach", 1, at: 300), rec("a", "reach", 2, at: 100), rec("b", "views", 3, at: 200)])
        let all = try #require(await first(repo.observeAnalytics(since: 0)))
        #expect(all.map(\.capturedAt) == [100, 200, 300])
        let recent = try #require(await first(repo.observeAnalytics(since: 200)))
        #expect(recent.map(\.capturedAt) == [200, 300])
    }
}
