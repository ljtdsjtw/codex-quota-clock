import Foundation

enum ArchiveTests {
    static func run() throws {
        var count = 0
        func check(_ ok: Bool, _ line: Int = #line) {
            precondition(ok, "ArchiveTests.swift line \(line)")
            count += 1
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("QuotaTest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        WidgetData.fixtureRoot = root
        defer {
            WidgetData.fixtureRoot = nil
            try? FileManager.default.removeItem(at: root)
        }
        let t = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60 - 7200)
        let reset = t.timeIntervalSince1970 + 24 * 3600
        let a = "private-user-a", b = "private-user-b"
        let writer = QuotaArchive(), guardWriter = QuotaArchive()
        func sample(_ owner: String?, _ used: Double?, end: Double? = nil) -> Snapshot {
            let week = used.map { QuotaWindow(usedPercent: $0, windowDurationMins: 10080, resetsAt: end ?? reset) }
            return Snapshot(accountId: owner, rateLimits: Limit(planType: "prolite", primary: week, secondary: nil),
                            rateLimitsByLimitId: nil)
        }
        func date(_ minute: Int) -> Date { t.addingTimeInterval(Double(minute * 60)) }
        func write(_ index: Int, _ source: Snapshot, background: Bool = false) -> QuotaArchive.Publication {
            let p = (background ? guardWriter : writer).publish(source, at: date(index), fromGuard: background)
            check(p.problem == nil)
            return p
        }

        check(WidgetData.load() == nil)
        let first = write(0, sample(a, 15.5))
        check(first.history.points.count == 1 && first.history.owner?.count == 64)
        let second = write(1, sample(a, 16))
        check(second.history.points.count == 2)
        var cached = WidgetData.load()!
        check(cached.owner == second.history.owner && cached.owner != a)
        check(QuotaArchive.restoredHistory(cached).points.count == 2)
        cached.owner = "unrelated"
        check(!second.history.matches(cached))
        check(QuotaArchive.restoredHistory(cached).points.isEmpty)
        cached.owner = nil
        check(second.history.matches(cached)) // pre-tag cache
        check(!second.history.matches(WidgetData(week: cached.week, synced: t, monthly: 10)))
        check(!second.history.matches(WidgetData(week: sample(a, 17).week, synced: date(1), monthly: 10)))
        check(!second.history.matches(WidgetData(week: sample(a, 16, end: reset + 1).week, synced: date(1), monthly: 10)))
        for file in ["week.json", "history.json"] {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            check(!text.contains(a) && !text.contains("accountId"))
        }

        let next = write(2, sample(a, 17), background: true)
        check(next.history.points.count == 3 && WidgetData.load()?.fromGuard == true)
        check(write(1, sample(b, 20)).superseded)
        check(write(2, sample(b, 20)).superseded)
        check(WidgetData.load()?.synced == date(2))
        let cancelled = writer.publish(sample(a, 17), at: date(3), fromGuard: false) { false }
        check(cancelled.superseded && WidgetData.load()?.synced == date(2))
        check(write(3, sample(a, 18)).history.points.count == 4)
        check(write(4, sample(b, 18)).history.points.count == 1)
        check(write(5, sample(b, 20), background: true).history.points.count == 2)
        try QuotaArchive.updateMonthly(188)
        check(WidgetData.load()?.monthly == 188)
        check(QuotaArchive.restoredHistory(WidgetData.load()!).points.count == 2)
        check(write(6, sample(b, nil)).history.points.isEmpty)
        check(QuotaArchive.restoredHistory(WidgetData.load()!).points.isEmpty)
        check(write(7, sample(b, 21)).history.points.count == 1)
        check(write(8, sample(nil, 21)).history.owner == nil)
        check(QuotaArchive.restoredHistory(WidgetData.load()!).points.isEmpty)
        check(write(9, sample(b, 22)).history.points.count == 1)
        let corrupted = WidgetData.load()!.historyPatch!.file
        try Data("bad json".utf8).write(to: root.appendingPathComponent(corrupted), options: .atomic)
        check(QuotaArchive.restoredHistory(WidgetData.load()!).points.isEmpty)
        check(write(10, sample(b, 23), background: true).history.points.count == 1)
        let cachedBeforeError = WidgetData.load()!
        WidgetData.fixtureRoot = nil
        let error = writer.publish(sample(a, 25), at: date(11), fromGuard: false)
        check(error.problem != nil && error.history.points.isEmpty)
        WidgetData.fixtureRoot = root
        check(WidgetData.load()?.synced == cachedBeforeError.synced)
        // Simulate an interrupted two-file commit. An orphaned history head
        // must neither be displayed nor become the next account's baseline.
        try JSONEncoder().encode(first.history).write(to: root.appendingPathComponent(cachedBeforeError.historyPatch!.file), options: .atomic)
        let cold = QuotaArchive()
        check(QuotaArchive.restoredHistory(cachedBeforeError).points.isEmpty)
        check(cold.publish(sample(b, 30), at: date(11), fromGuard: false).history.points.count == 1)
        let changedPlan = Snapshot(accountId: b, rateLimits: Limit(planType: "plus",
            primary: sample(b, 31).week, secondary: nil), rateLimitsByLimitId: nil)
        let segmented = write(12, changedPlan)
        check(segmented.history.points.count == 1 && segmented.changes.isEmpty)
        check(write(13, changedPlan, background: true).history.points.count == 2)
        check(write(14, sample(b, 32)).history.points.count == 1)
        print("\(count) archive checks passed")
    }
}
