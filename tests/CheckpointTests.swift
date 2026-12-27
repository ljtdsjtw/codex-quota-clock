import Foundation

enum CheckpointTests {
    static func run() throws {
        var count = 0
        func check(_ condition: Bool, _ line: Int = #line) {
            precondition(condition, "CheckpointTests.swift line \(line)")
            count += 1
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("QuotaStore-" + UUID().uuidString)
        let fs = FileManager.default
        try fs.createDirectory(at: root, withIntermediateDirectories: false)
        WidgetData.fixtureRoot = root
        defer {
            WidgetData.fixtureRoot = nil
            try? fs.removeItem(at: root)
        }
        let base = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-86400 - 600)
        let end = base.timeIntervalSince1970 + 3 * 86400
        func date(_ i: Int) -> Date { base.addingTimeInterval(Double(30 * i)) }
        func input(_ i: Int, _ owner: String? = "demo") -> Snapshot {
            let offset = [0.0, 24.0, -31.0, 32.0][i % 4]
            let w = QuotaWindow(usedPercent: 20 + Double(i) / 10, windowDurationMins: 10080,
                                resetsAt: end + offset)
            return Snapshot(accountId: owner, rateLimits: Limit(primary: w, secondary: nil), rateLimitsByLimitId: nil)
        }
        // Start from a pre-tag widget cache and an older history file.
        var reference = WeekHistory(reset: end, owner: WeekHistory.key("demo"), points: [
            Observation(date: date(0), fraction: 0.2)])
        try JSONEncoder().encode(reference).write(to: root.appendingPathComponent("history.json"))
        try WidgetData(week: input(0).week, synced: date(0), monthly: 500).save()
        check(QuotaArchive.restoredHistory(WidgetData.load()!).points == reference.points)
        let readers = [QuotaArchive(), QuotaArchive()]
        var previous = WidgetData.load()!
        var slots = [Bool]()
        for i in 1...450 {
            let sample = input(i)
            reference.append(week: sample.week!, account: sample.accountId, at: date(i))
            let result = readers[i % 2].publish(sample, at: date(i), fromGuard: i % 2 == 1)
            let cache = WidgetData.load()!
            let restored = QuotaArchive.restoredHistory(cache)
            let patch = cache.historyPatch!
            check(result.problem == nil && !result.superseded)
            check(result.history.points == reference.points && restored.points == reference.points)
            check(restored.anchorReset == reference.anchorReset && restored.reset == reference.reset)
            check(patch.suffix.count <= HistoryPatch.limit)
            if patch.suffix.isEmpty {
                slots.append(patch.alternate)
                // The old week still resolves after the new checkpoint was written.
                check(QuotaArchive.restoredHistory(previous).matches(previous))
            }
            previous = cache
        }
        check(slots == [true, false, true])
        let original = WidgetData.load()!
        let patch = original.historyPatch!
        check(patch.suffix.count > 3)
        var bad = original
        let point = Observation(date: patch.head.date.addingTimeInterval(-30), fraction: patch.head.fraction)
        bad.historyPatch = HistoryPatch(alternate: patch.alternate, baseCount: patch.baseCount, head: point)
        check(QuotaArchive.restoredHistory(bad).points.isEmpty)
        bad = original
        bad.historyPatch?.suffix[1] = point
        check(QuotaArchive.restoredHistory(bad).points.isEmpty)
        bad = original
        bad.historyPatch?.suffix.append(contentsOf: Array(repeating: point, count: HistoryPatch.limit + 1))
        check(QuotaArchive.restoredHistory(bad).points.isEmpty)
        bad = original
        bad.owner = "foreign"
        check(QuotaArchive.restoredHistory(bad).points.isEmpty)
        try QuotaArchive.updateMonthly(188)
        check(QuotaArchive.restoredHistory(WidgetData.load()!).points == reference.points)

        // Stage an account change, then simulate a crash before week.json is replaced.
        var different = WeekHistory()
        different.append(week: input(451).week!, account: "second", at: date(451))
        let unused = try different.stage(after: original, previousCount: reference.points.count)!
        check(unused.alternate != patch.alternate)
        check(QuotaArchive.restoredHistory(WidgetData.load()!).points == reference.points)
        let failedFile = root.appendingPathComponent(unused.file)
        try fs.removeItem(at: failedFile)
        try fs.createDirectory(at: failedFile, withIntermediateDirectories: false)
        let writer = QuotaArchive()
        let failure = writer.publish(input(451, "second"), at: date(451), fromGuard: false)
        check(failure.problem != nil && failure.history.points.count == 1)
        check(QuotaArchive.restoredHistory(WidgetData.load()!).points.isEmpty)
        try fs.removeItem(at: failedFile)
        let recovered = writer.publish(input(452, "second"), at: date(452), fromGuard: false)
        check(recovered.problem == nil && recovered.history.points.count == 2)
        check(QuotaArchive.restoredHistory(WidgetData.load()!).points == recovered.history.points)
        check(WidgetData.load()?.owner == WeekHistory.key("second"))
        check(writer.publish(input(453, nil), at: date(453), fromGuard: true).history.owner == nil)
        check(WidgetData.load()?.historyPatch == nil && WidgetData.load()?.owner == nil)
        check(writer.publish(input(454), at: date(454), fromGuard: true).history.points.count == 1)
        print("\(count) checkpoint checks passed")
    }
}
