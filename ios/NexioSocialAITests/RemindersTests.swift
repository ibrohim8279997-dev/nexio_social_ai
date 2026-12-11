import Testing
import Foundation
import NexioDomain
@testable import NexioUI

struct ReminderPlanTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func item(_ id: Int64, _ status: ContentStatus, at seconds: Double?) -> ContentItem {
        var i = ContentItem(title: "Post \(id)", createdAt: 0, updatedAt: 0)
        i.id = id; i.status = status
        i.scheduledAt = seconds.map { Int64($0 * 1000) }
        return i
    }

    @Test func onlyFutureScheduledPostsGetAReminder() {
        let items = [item(1, .scheduled, at: 1_000_100), item(2, .scheduled, at: 999_000), item(3, .approved, at: 1_000_200),
                     item(4, .draft, at: 1_000_300), item(5, .published, at: 1_000_400), item(6, .scheduled, at: nil)]
        let plan = ReminderPlan.desired(items, now: now)
        #expect(plan.map(\.id) == ["post-1"])
    }

    @Test func remindersAreOrderedByTimeAndCappedBelowTheSystemLimit() {
        let items = (1...100).map { item(Int64($0), .scheduled, at: 1_000_000 + Double(101 - $0) * 60) }
        let plan = ReminderPlan.desired(items, now: now)
        #expect(plan.count == ReminderPlan.limit)
        #expect(plan.first?.id == "post-100")          // the nearest first
        #expect(plan == plan.sorted { $0.date < $1.date })
        #expect(ReminderPlan.limit < 64)               // iOS keeps at most 64 pending notifications
    }

    @Test func aPostWithNoDateOrNoStatusChangeProducesNothing() {
        #expect(ReminderPlan.desired([], now: now).isEmpty)
        #expect(ReminderPlan.desired([item(1, .scheduled, at: nil)], now: now).isEmpty)
    }

    @Test func movingAPostMovesItsReminderBecauseTheIdentifierIsStable() {
        let before = ReminderPlan.desired([item(7, .scheduled, at: 1_000_500)], now: now)
        let after = ReminderPlan.desired([item(7, .scheduled, at: 1_009_000)], now: now)
        #expect(before.first?.id == after.first?.id)
        #expect(before.first?.date != after.first?.date)
    }
}
