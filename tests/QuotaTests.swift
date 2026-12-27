import Foundation

enum QuotaTests {
    static func run() throws {
        var checks = 0
        func check(_ condition: Bool, _ line: Int = #line) {
            precondition(condition, "QuotaTests.swift line \(line)")
            checks += 1
        }
        let now = Date(timeIntervalSince1970: 1800000000)
        let reset = now.addingTimeInterval(302400)
        let week = QuotaWindow(usedPercent: 22, windowDurationMins: 10080, resetsAt: reset.timeIntervalSince1970)
        let short = QuotaWindow(usedPercent: 96, windowDurationMins: 300, resetsAt: 1800000600)
        func sample(_ primary: QuotaWindow?, _ secondary: QuotaWindow?) throws -> Snapshot {
            let limit = Limit(primary: primary, secondary: secondary)
            let snapshot = Snapshot(accountId: nil, rateLimits: limit, rateLimitsByLimitId: nil)
            return try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(snapshot))
        }
        check(try sample(short, week).week == week)
        check(try sample(week, short).week == week)
        check(try sample(nil, week).week == week)
        check(try sample(short, nil).week == nil)
        let foreign = Limit(limitId: "other", primary: week, secondary: nil)
        check(Snapshot(accountId: nil, rateLimits: foreign, rateLimitsByLimitId: nil).week == nil)
        check(Snapshot(accountId: nil, rateLimits: foreign, rateLimitsByLimitId:
            ["codex": Limit(primary: short, secondary: nil)]).week == nil)
        let pace = week.progress(at: now)!
        check(pace.quotaLeft == 0.78 && pace.timeLeft == 0.5)
        check(pace.comparison == "比均匀进度多 28 个百分点")
        check(Pace(duration: 1, remaining: 0.5, used: 0.78).comparison == "比均匀进度少 28 个百分点")
        check(Pace(duration: 1, remaining: 0.5, used: 0.5).comparison == "与均匀进度持平")
        check(week.progress(at: reset) == nil)
        check(WeekStatus(week: week, synced: now, at: reset) == .expired)
        check(WeekStatus(week: nil, synced: now, at: now) == .missing)
        check(WeekStatus(week: nil, synced: nil, at: now) == .empty)
        check(WeekStatus(week: short, synced: now, at: now) == .invalid)
        check(WeekStatus(week: week, synced: now, at: now.addingTimeInterval(1799)) == .available)
        check(WeekStatus(week: week, synced: now, at: now.addingTimeInterval(1800)) == .outdated)
        for invalid in [QuotaWindow(usedPercent: 101, windowDurationMins: 10080, resetsAt: 1800001000),
                        QuotaWindow(usedPercent: -1, windowDurationMins: 10080, resetsAt: 1800001000),
                        QuotaWindow(usedPercent: 0, windowDurationMins: 10080, resetsAt: nil)] {
            check(invalid.progress(at: now) == nil)
            check(WeekStatus(week: invalid, synced: now, at: now) == .invalid)
        }
        func cache(_ offset: Double) -> WidgetData {
            WidgetData(week: week, synced: now.addingTimeInterval(offset), monthly: 690, fromGuard: true)
        }
        check(!cache(-60).isNewer(than: now, at: now))
        check(!cache(0).isNewer(than: now, at: now))
        check(!cache(1).isNewer(than: nil, at: now))
        check(cache(0).isNewer(than: now.addingTimeInterval(-1), at: now))
        check(cache(0).isNewer(than: now.addingTimeInterval(10), at: now))
        let dates = Provider.dates(for: cache(0), now: now)
        check(dates == Set(dates).sorted() && dates.count == 8)
        check(dates.contains(reset) && dates.contains(now.addingTimeInterval(1800)))
        check(Provider.dates(for: cache(0), now: reset) == [reset])
        let last = now.addingTimeInterval(-60)
        let error = GuardReport(phase: nil, checked_at: nil, error: "fixture", display_error: nil, last_error_at: 1800000000)
        var sync = BackgroundSync(requested: now, priorError: error.last_error_at)
        sync.receive(report: error, synced: last, at: now)
        check(sync.requested != nil && sync.failure == nil)
        sync.receive(report: nil, synced: last, at: now.addingTimeInterval(40))
        check(sync.requested == nil && sync.failure != nil)
        sync.requested = now.addingTimeInterval(41)
        sync.receive(report: error, synced: now.addingTimeInterval(42), at: now.addingTimeInterval(42))
        check(sync.requested == nil && sync.failure == nil)
        sync = BackgroundSync(requested: now)
        sync.receive(report: error, synced: last, at: now)
        check(sync.requested == nil && sync.failure == "fixture")
        sync.receive(report: error, synced: now.addingTimeInterval(2), at: now.addingTimeInterval(2))
        check(sync.failure == nil)
        let history = WeekHistory(reset: week.resetsAt, owner: "A", points: [
            Observation(date: now.addingTimeInterval(-6 * 3600), fraction: 0.11),
            Observation(date: now.addingTimeInterval(-4 * 3600), fraction: 0.17),
            Observation(date: now, fraction: 0.22)])
        check(history.recentUsage(through: now, week: week)?.label == "近 5 小时 · 周已用增加 5–11 个百分点")
        let one = WeekHistory(reset: week.resetsAt, owner: "A", points: [history.points.last!])
        check(one.recentUsage(through: now, week: week) == nil)
        let same = WeekHistory(reset: week.resetsAt, owner: "A", points: [
            Observation(date: now.addingTimeInterval(-18000), fraction: 0.19), history.points.last!])
        check(same.recentUsage(through: now, week: week)?.label == "近 5 小时 · 周已用增加 3 个百分点")
        let two = WeekHistory(reset: week.resetsAt, owner: "A", points: Array(history.points.suffix(2)))
        check(two.recentUsage(through: now, week: week)?.label == "已观测 4 小时 · 周已用增加 5 个百分点")
        check(two.recentUsage(through: now, week: week, stale: true)?.period == "上次观测 4 小时")
        check(same.recentUsage(through: now, week: week, stale: true)?.period == "上次同步前 5 小时")
        var anonymous = same
        anonymous.owner = nil
        check(anonymous.recentUsage(through: now, week: week) == nil)
        var cross = two
        cross.reset = now.timeIntervalSince1970 + 604800 - 4*3600
        let crossWeek = QuotaWindow(usedPercent: 22, windowDurationMins: 10080, resetsAt: cross.reset)
        check(cross.recentUsage(through: now, week: crossWeek)?.label == "重置后 · 本周期已用 22%")
        check(cross.recentUsage(through: now, week: crossWeek, stale: true)?.period == "上次同步")
        let movement = WeekHistory.RecentUsage.movement
        check(movement(0, 0) == "周读数未变")
        check(movement(0, 0.00001) == "周已用增加不足 0.1 个百分点")
        check(movement(0.0007, 0.0007) == "周已用增加不足 0.1 个百分点")
        check(movement(0.001, 0.001) == "周已用增加 0.1 个百分点")
        check(movement(0.99999, 0.99999) == "周已用增加超过 99.9 个百分点")
        check(movement(1, 1) == "周已用增加 100 个百分点")
        check(movement(0.0419, 0.0501) == "周已用增加 4.1–5.1 个百分点")
        check(movement(0, 0.23) == "周已用增加 0–23 个百分点")
        let otherQuota = QuotaWindow(usedPercent: 91, windowDurationMins: 10080, resetsAt: week.resetsAt)
        check(two.recentUsage(through: now, week: otherQuota) == nil)
        let clock = week.feeClock(monthly: 690)!
        check(WeeklyUsageTrace(points: history.points, clock: clock, connectGaps: false).curve.isEmpty)
        check(!WeeklyUsageTrace(points: history.points, clock: clock, connectGaps: true).gapEstimates.isEmpty)
        check(history.recentUsage(through: now, week: short) == nil)
        let nextWeek = QuotaWindow(usedPercent: 1, windowDurationMins: 10080, resetsAt: reset.timeIntervalSince1970 + 604800)
        check(WeekStatus(week: nextWeek, synced: reset, at: reset) == .available)
        check(history.recentUsage(through: reset, week: nextWeek) == nil)
        check(durationText(7200) == "2 小时" && durationText(0) == "0 分钟")
        check(durationText(.infinity) == "—" && durationText(.nan) == "—")
        check(pct(0.0) == "0%" && pct(0.0001) == "<0.1%" && pct(0.001) == "0.1%")
        check(pct(1.0) == "100%" && pct(0.9999) == ">99.9%" && pct(0.999) == "99.9%")
        check(pct(.nan) == "—" && pct(.infinity) == "—")
        print("\(checks) quota checks passed")
    }
}
