import Foundation
import NexioDomain

/// Arithmetic behind the Insights screen. Every number comes from a stored reading; nothing is estimated or filled in.
enum InsightsSummary {
    /// The newest reading of each (post, metric) pair inside the range. Readings are snapshots, so adding all of
    /// them would count the same post several times.
    static func latest(_ records: [AnalyticsRecord], since: Int64) -> [AnalyticsRecord] {
        var newest: [String: AnalyticsRecord] = [:]
        for r in records where r.capturedAt >= since {
            let key = "\(r.mediaId ?? "")|\(r.metric)"
            if let old = newest[key], old.capturedAt >= r.capturedAt { continue }
            newest[key] = r
        }
        return Array(newest.values)
    }

    static func totals(_ latest: [AnalyticsRecord]) -> [(metric: String, total: Double)] {
        Dictionary(grouping: latest, by: \.metric).map { (metric: $0.key, total: $0.value.reduce(0) { $0 + $1.value }) }
            .sorted { $0.total != $1.total ? $0.total > $1.total : $0.metric < $1.metric }
    }

    static func perPost(_ latest: [AnalyticsRecord], metric: String) -> [(mediaId: String, value: Double)] {
        latest.filter { $0.metric == metric }.compactMap { r in r.mediaId.map { (mediaId: $0, value: r.value) } }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.mediaId < $1.mediaId }
    }

    /// For each day with a reading: the sum, over posts, of each post's newest reading up to the end of that day.
    /// A line needs at least two days to mean anything.
    static func daily(_ records: [AnalyticsRecord], metric: String, calendar: Calendar = .current) -> [(day: Date, total: Double)] {
        let rows = records.filter { $0.metric == metric && $0.mediaId != nil }.sorted { $0.capturedAt < $1.capturedAt }
        let days = Set(rows.map { calendar.startOfDay(for: Date(timeIntervalSince1970: Double($0.capturedAt) / 1000)) }).sorted()
        return days.map { day in
            let end = Int64((calendar.date(byAdding: .day, value: 1, to: day) ?? day).timeIntervalSince1970 * 1000)
            var lastPerPost: [String: Double] = [:]
            for r in rows where r.capturedAt < end { lastPerPost[r.mediaId!] = r.value }
            return (day: day, total: lastPerPost.values.reduce(0, +))
        }
    }

    /// "total_interactions" -> "Total interactions".
    static func label(_ metric: String) -> String {
        let words = metric.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
