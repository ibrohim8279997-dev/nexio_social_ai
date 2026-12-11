import Foundation

/// Injected so tests can move time. Everything stores epoch milliseconds, as the Android app does.
public struct NexioClock: Sendable {
    public var nowMillis: @Sendable () -> Int64
    public var calendar: Calendar

    public init(calendar: Calendar = .current, nowMillis: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.nowMillis = nowMillis
        self.calendar = calendar
    }

    public static let system = NexioClock()

    public func now() -> Int64 { nowMillis() }

    /// yyyy-MM of the current month.
    public func currentYearMonth() -> YearMonth {
        let d = Date(timeIntervalSince1970: Double(nowMillis()) / 1000)
        let c = calendar.dateComponents([.year, .month], from: d)
        return YearMonth(year: c.year!, month: c.month!)
    }

    public func monthStartMillis() -> Int64 {
        currentYearMonth().startMillis(calendar: calendar)
    }
}

public struct YearMonth: Hashable, Sendable, CustomStringConvertible, Comparable {
    public let year: Int
    public let month: Int

    public init(year: Int, month: Int) { self.year = year; self.month = month }

    public init?(_ text: String) {
        let p = text.split(separator: "-")
        guard p.count == 2, let y = Int(p[0]), let m = Int(p[1]), (1...12).contains(m) else { return nil }
        self.init(year: y, month: m)
    }

    public var description: String { String(format: "%04d-%02d", year, month) }

    public static func < (a: YearMonth, b: YearMonth) -> Bool { (a.year, a.month) < (b.year, b.month) }

    public func lengthOfMonth(calendar: Calendar = .current) -> Int {
        let date = calendar.date(from: DateComponents(year: year, month: month, day: 1))!
        return calendar.range(of: .day, in: .month, for: date)!.count
    }

    public func startMillis(calendar: Calendar) -> Int64 {
        let date = calendar.date(from: DateComponents(year: year, month: month, day: 1))!
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    /// Day `day` of this month at `hour:minute` in the calendar's zone, as epoch millis.
    public func millis(day: Int, hour: Int, minute: Int, calendar: Calendar) -> Int64 {
        let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        return Int64(date.timeIntervalSince1970 * 1000)
    }
}
