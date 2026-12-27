import Foundation

struct DailyFixture {
    static let midnight = ISO8601DateFormatter().date(from: "2026-12-25T00:00:00+08:00")!
    static let end = midnight.timeIntervalSince1970 + 3 * 86400
    var history = WeekHistory()
    var week: QuotaWindow?
    var stamp: Date?
    var account: String? = "A"

    mutating func add(_ seconds: Double, _ value: Double, _ reset: Double = end,
                      owner: String? = "A", minutes: Int = 10080) {
        let date = Self.midnight.addingTimeInterval(seconds)
        let window = QuotaWindow(usedPercent: value, windowDurationMins: minutes, resetsAt: reset)
        week = window
        account = owner
        stamp = date
        history.append(week: window, account: owner, at: date)
    }

    func result(_ time: Date? = nil, calendar: Calendar = .current) -> DailyQuota {
        history.dailyUsage(week: week, synced: stamp, account: account,
                           at: time ?? stamp ?? Self.midnight, calendar: calendar)
    }

    static func run() throws {
        var checks = 0
        func check(_ ok: Bool, line: Int = #line) {
            precondition(ok, "DailyTests.swift line \(line)")
            checks += 1
        }
        func measure(_ value: DailyQuota, _ low: Double, _ high: Double, _ basis: DailyQuota.Basis,
                     _ from: Double, _ to: Double, line: Int = #line) {
            guard case let .usage(l, h, start, stop, b) = value else {
                fatalError("line \(line): \(value)")
            }
            check(abs(l - low) < 1e-8 && abs(h - high) < 1e-8 && b == basis &&
                  start == midnight.addingTimeInterval(from) && stop == midnight.addingTimeInterval(to), line: line)
        }
        let two = 14.0 * 3600
        var exact = Self()
        check(exact.result() == .empty)
        exact.add(-600, 29)
        check(exact.result(midnight) == .empty)
        exact.add(0, 30)
        check(exact.result() == .first(midnight))
        exact.add(20, 30.1)
        exact.add(40, 30.5)
        check(exact.history.points.count == 3)
        measure(exact.result(), 0.5, 0.5, .day, 0, 40)
        exact.add(two, 35)
        measure(exact.result(), 5, 5, .day, 0, two)
        check(exact.result(midnight.addingTimeInterval(86400)) == .empty)
        check(exact.result(midnight.addingTimeInterval(two - 1)) == .unavailable)
        check(exact.result(Date(timeIntervalSince1970: end)) == .awaitingWeek)
        var cached = exact
        cached.history = try JSONDecoder().decode(WeekHistory.self, from: JSONEncoder().encode(exact.history))
        cached.account = nil
        check(cached.result() == exact.result())
        cached.account = "B"
        check(cached.result() == .unknownOwner)
        cached.account = nil
        cached.stamp = cached.stamp?.addingTimeInterval(1)
        check(cached.result() == .unavailable)
        cached = exact
        cached.week = QuotaWindow(usedPercent: 36, windowDurationMins: 10080, resetsAt: end)
        check(cached.result() == .unavailable)
        cached.week = QuotaWindow(usedPercent: 35, windowDurationMins: 10080, resetsAt: end + 1)
        check(cached.result() == .unavailable)
        var repeated = exact
        repeated.add(two, 35)
        check(repeated.result() == exact.result())
        let validCache = WidgetData(week: exact.week, synced: exact.stamp!, monthly: 0, owner: exact.history.owner)
        check(exact.history.matches(validCache))
        var wrongCache = validCache
        wrongCache.owner = "other"
        check(!exact.history.matches(wrongCache))
        let oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(exact.history)) as! [String: Any]
        let oldHistory = try JSONDecoder().decode(WeekHistory.self, from: JSONSerialization.data(
            withJSONObject: oldJSON.filter { ["points", "owner", "reset"].contains($0.key) }))
        check(oldHistory.anchorReset == nil && oldHistory.matches(validCache))
        var retry = BackgroundSync(requested: exact.stamp!, priorError: exact.stamp!.timeIntervalSince1970 - 2)
        let failure = GuardReport(phase: nil, checked_at: nil, error: "offline", display_error: nil,
                                  last_error_at: exact.stamp!.timeIntervalSince1970 - 2)
        retry.receive(report: failure, synced: exact.stamp!.addingTimeInterval(-5), at: exact.stamp!)
        check(retry.requested != nil && retry.failure == nil)
        retry.receive(report: nil, synced: exact.stamp!.addingTimeInterval(-5), at: exact.stamp!.addingTimeInterval(41))
        check(retry.requested == nil && retry.failure != nil)
        retry.requested = exact.stamp!.addingTimeInterval(45)
        repeated.add(two + 60, 36)
        retry.receive(report: nil, synced: repeated.stamp, at: repeated.stamp!)
        check(retry.requested == nil && retry.failure == nil)
        measure(repeated.result(), 6, 6, .day, 0, two + 60)
        var range = Self()
        range.add(-600, 29)
        range.add(600, 31)
        check(range.result() == .first(midnight.addingTimeInterval(600)))
        range.add(620, 32)
        range.add(two, 35)
        measure(range.result(), 4, 6, .day, 0, two)
        var flat = Self()
        flat.add(-600, 31)
        flat.add(600, 31)
        flat.add(two, 31)
        measure(flat.result(), 0, 0, .day, 0, two)
        var partial = Self()
        partial.add(600, 31)
        partial.add(610, 31.5)
        partial.add(two, 35)
        measure(partial.result(), 4, 4, .observed, 600, two)
        let nine = midnight.timeIntervalSince1970 + 9 * 3600
        var reset = Self()
        reset.add(32100, 96, nine)
        check(reset.result(Date(timeIntervalSince1970: nine)) == .awaitingWeek)
        reset.add(33000, 2, nine + 604800)
        check(reset.result() == .first(midnight.addingTimeInterval(33000)))
        reset.add(two, 7, nine + 604800)
        measure(reset.result(), 5, 5, .afterReset, 33000, two)
        var drifted = Self()
        drifted.add(0, 30)
        drifted.add(600, 32, end + 100)
        drifted.add(two, 35, end - 100)
        measure(drifted.result(), 5, 5, .day, 0, two)
        drifted.add(two + 30, 36, end - 301)
        check(drifted.history.points.count == 1)
        var edge = Self()
        edge.add(32100, 5, nine)
        edge.add(32405, 6, nine + 90)
        check(edge.history.points.count == 1)
        var changed = exact
        changed.add(two + 10, 40, owner: "B")
        check(changed.history.points.count == 1)
        changed.add(two + 40, 45, owner: "B")
        measure(changed.result(), 5, 5, .observed, two + 10, two + 40)
        changed.add(two + 80, 46)
        check(changed.history.points.count == 1)
        for key: String? in [nil, "", " "] {
            changed.add(two + 90, 50, owner: key)
            changed.add(two + 120, 55, owner: key)
            check(changed.result() == .unknownOwner)
        }
        for value in [Double.nan, Double.infinity, -1, 101] {
            var invalid = exact
            invalid.add(two + 60, value)
            check(invalid.result() == .unavailable && invalid.history.points.isEmpty)
        }
        var short = exact
        short.add(two + 60, 36, minutes: 300)
        check(short.result() == .unavailable && short.history.points.isEmpty)
        var rollback = exact
        rollback.add(two + 60, 3)
        check(rollback.history.points.count == 1)
        rollback.add(two + 120, 4)
        measure(rollback.result(), 1, 1, .observed, two + 60, two + 120)
        rollback.add(two + 30, 5)
        check(rollback.history.points.count == 1)
        var corrupt = exact
        corrupt.history.points.insert(Observation(date: midnight.addingTimeInterval(100), fraction: 0.75),
                                      at: corrupt.history.points.count - 1)
        check(corrupt.result() == .first(midnight.addingTimeInterval(two)))
        check(DailyQuota.amount(3.999999999999999, 6.000000000000001) == "4–6")
        check(DailyQuota.amount(0, 0) == "0")
        check(DailyQuota.amount(0.00001, 0.00001) == "<0.0001")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (ymd, length) in [("2026-03-08T00:00:00-08:00", 23), ("2026-11-01T00:00:00-07:00", 25)] {
            let start = ISO8601DateFormatter().date(from: ymd)!
            let stop = cal.date(byAdding: .day, value: 1, to: start)!
            check(stop.timeIntervalSince(start) == Double(length * 3600))
            var x = Self()
            for (date, v) in [(start, 20.0), (stop.addingTimeInterval(-10), 25.0)] {
                let w = QuotaWindow(usedPercent: v, windowDurationMins: 10080, resetsAt: stop.timeIntervalSince1970 + 600)
                x.history.append(week: w, account: x.account, at: date, calendar: cal)
                x.week = w
                x.stamp = date
            }
            measure(x.result(calendar: cal), 5, 5, .day, start.timeIntervalSince(midnight), stop.timeIntervalSince(midnight) - 10)
            check(x.result(stop, calendar: cal) == .empty)
            if length == 25 {
                let label = DailyQuota.interval(start.addingTimeInterval(5400), start.addingTimeInterval(9000), calendar: cal)
                check(label.contains("GMT-7") && label.contains("GMT-8"))
            }
        }
        print("\(checks) daily quota checks passed")
    }
}
