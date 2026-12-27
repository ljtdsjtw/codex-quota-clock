import Foundation

// Measure file payload bytes, not device-level writes. The starting
// checkpoint contains six days of minute samples from a synthetic account.
enum ArchiveBench {
    static func run() throws {
        // Anchor to reproducible local times. A run crossing midnight must
        // keep the day's first reading in addition to its same-minute update.
        let start = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_736_899_200))
        try measure(from: start.addingTimeInterval(12 * 3600), midnight: nil)
        try measure(from: start.addingTimeInterval(23 * 3600), midnight: start.addingTimeInterval(24 * 3600))
    }

    private static func measure(from t: Date, midnight: Date?) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("QuotaBench-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        WidgetData.fixtureRoot = root
        defer {
            WidgetData.fixtureRoot = nil
            try? FileManager.default.removeItem(at: root)
        }
        let reset = t.addingTimeInterval(86400)
        let account = "quota-clock-bench"
        let tag = WeekHistory.key(account)
        let points = (0...8640).map { i in
            Observation(date: t.addingTimeInterval(Double(i - 8640) * 60), fraction: Double(i) / 17280)
        }
        let seed = WeekHistory(reset: reset.timeIntervalSince1970, owner: tag,
                               points: points, anchorReset: reset.timeIntervalSince1970)
        func window(_ value: Double) -> QuotaWindow {
            QuotaWindow(usedPercent: value, windowDurationMins: 10080, resetsAt: reset.timeIntervalSince1970)
        }
        try JSONEncoder().encode(seed).write(to: root.appendingPathComponent("history.json"))
        let patch = HistoryPatch(alternate: false, baseCount: points.count, head: points.last!)
        try WidgetData(week: window(50), synced: t, monthly: 300, owner: tag, historyPatch: patch).save()

        func checkpointInfo(_ path: String) -> (Int, Int) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path)
            else { return (0, 0) }
            return (attrs[.systemFileNumber] as? Int ?? 0, attrs[.size] as? Int ?? 0)
        }
        let files = ["history.json", "history-next.json", "week.json"]
        var versions = files.map(checkpointInfo)
        var totals = files.map { _ in 0 }, writes = totals
        let writer = QuotaArchive()
        var runtime: Double = 0
        let count = 240
        for i in 1...count {
            let date = t.addingTimeInterval(Double(i * 30))
            let value = window(50 + Double(i) / 120)
            let snapshot = Snapshot(accountId: account, rateLimits: Limit(primary: value, secondary: nil),
                                    rateLimitsByLimitId: nil)
            let start = ProcessInfo.processInfo.systemUptime
            let result = writer.publish(snapshot, at: date, fromGuard: false)
            runtime += ProcessInfo.processInfo.systemUptime - start
            precondition(result.problem == nil && !result.superseded && result.history.points.count >= points.count)
            for (n, file) in files.enumerated() {
                let current = checkpointInfo(file)
                if current.0 != versions[n].0 && current.1 > 0 { totals[n] += current.1; writes[n] += 1 }
                versions[n] = current
            }
        }
        let sample = WidgetData.load()!
        let restored = QuotaArchive.restoredHistory(sample)
        let expectedCount = midnight == nil ? 8761 : 8762
        precondition(restored.points.last?.fraction == 0.52 && restored.points.count == expectedCount)
        if let midnight {
            let retained = restored.points.filter { $0.date >= midnight && $0.date < midnight.addingTimeInterval(60) }
            precondition(retained.map(\.date) == [midnight, midnight.addingTimeInterval(30)])
        }
        precondition(writes[2] == count && totals.reduce(0, +) > 0)
        print("archive bench: \(count) polls, \(restored.points.count) points, \(writes[0] + writes[1]) checkpoints,",
              "\(totals.reduce(0, +)) bytes, \(String(format: "%.1f", runtime * 1000)) ms writer time")
    }
}
