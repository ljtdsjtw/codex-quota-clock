import Foundation

@MainActor enum ExportTests {
    static func writeSample(to stream: FileHandle) throws {
        let start = try Date("2026-11-01T08:30:00Z", strategy: .iso8601)
        let rows = (0..<10080).map { i in
            Observation(date: start.addingTimeInterval(Double(i * 60)), fraction: Double(i / 101) / 100)
        }
        let week = WeekRange(owner: "private-fixture", reset: start.addingTimeInterval(604800), points: rows)!
        let file = try ReadingCSV(week.selection(pinned: rows.first))
        try stream.write(contentsOf: file.data)
    }

    static func run() throws {
        let start = try Date("2026-11-01T08:30:00Z", strategy: .iso8601)
        let end = start.addingTimeInterval(604800)
        let now = start.addingTimeInterval(6000)
        let marker = "=FAKE_ACCOUNT,\r\n@FAKE_PROJECT/FAKE_CHAT/FAKE_BILL"
        func point(_ seconds: Double, _ percent: Double) -> Observation {
            Observation(date: start.addingTimeInterval(seconds), fraction: percent / 100)
        }
        func series(_ points: [Observation], _ owner: String? = marker, _ reset: Date? = nil) -> WeekRange? {
            WeekRange(owner: owner, reset: reset ?? end, points: points)
        }
        var tests = 0
        func check(_ condition: Bool, _ line: Int = #line) {
            precondition(condition, "Failed at ExportTests.swift line \(line)")
            tests += 1
        }
        // Los Angeles 01:30 occurs twice, across a one-hour gap in UTC.
        let points = [point(0, -0.0), point(900, 14), point(1800.125, 14.000001),
                      point(1860, 14.12345678), point(3600, 14.12345678), point(3660, 100)]
        let week = series(points)!
        let all = ReadingRange(series: week, from: 0, until: week.last)
        let part = ReadingRange(series: week, from: 2, until: 4)
        let export = try ReadingCSV(all)
        let subset = try ReadingCSV(part)
        check(export.rows == 6 && export.gaps == 2)
        check(subset.rows == 3 && subset.gaps == 1)
        let header = "observed_at_utc,weekly_used_percent,gap_before\r\n"
        let raw = String(decoding: export.data, as: UTF8.self)
        check(!raw.contains("FAKE"))
        check(raw == header + "2026-11-01T08:30:00.000Z,0,\r\n2026-11-01T08:45:00.000Z,14,0\r\n" +
            "2026-11-01T09:00:00.125Z,14.000001,1\r\n2026-11-01T09:01:00.000Z,14.12345678,0\r\n" +
            "2026-11-01T09:30:00.000Z,14.12345678,1\r\n2026-11-01T09:31:00.000Z,100,0\r\n")
        check(String(decoding: subset.data, as: UTF8.self).hasPrefix(header + "2026-11-01T09:00:00.125Z,14.000001,\r\n"))
        for n in 0...100 { check(ReadingCSV.percent(Double(n) / 100) == String(n)) }
        for fraction in [Double.leastNonzeroMagnitude, 1e-12, 0.0000000001, 0.99999999999, Double(1).nextDown] {
            let result = Double(ReadingCSV.percent(fraction))!
            check(result > 0 && result < 100)
        }
        let collision = series([point(0, 14), point(0.0001, 15)])!
        do { _ = try ReadingCSV(collision.selection()); check(false) }
        catch { check(error as? ReadingCSV.Failure == .timeCollision) }
        let tiny = series([point(0, 0), point(900.0001, 14)])!
        let tinyFile = try ReadingCSV(tiny.selection())
        check(tinyFile.gaps == 1 && String(decoding: tinyFile.data, as: UTF8.self).hasSuffix(",14,1\r\n"))
        let alternate = series(points, "different", end.addingTimeInterval(-60))!
        let alternateFile = try ReadingCSV(alternate.selection(pinned: points[0]))
        check(alternateFile.data == export.data)
        let dense = series((0..<10080).map { point(Double($0 * 60), Double($0 / 101)) })!
        let begin = Date()
        let full = try ReadingCSV(ReadingRange(series: dense, from: 0, until: dense.last))
        let ms = -begin.timeIntervalSinceNow * 1000
        check(full.rows == 10080 && full.gaps == 0 && full.data.filter { $0 == 10 }.count == 10081)
        check(full.data.allSatisfy { $0 < 128 })

        let model = Model()
        func snapshot(_ account: String?, used: Double = 100, reset: Date? = nil) -> Snapshot {
            let window = QuotaWindow(usedPercent: used, windowDurationMins: 10080,
                                     resetsAt: (reset ?? end).timeIntervalSince1970)
            return Snapshot(accountId: account, rateLimits: Limit(primary: window, secondary: nil), rateLimitsByLimitId: nil)
        }
        model.history = WeekHistory(reset: end.timeIntervalSince1970, owner: WeekHistory.key(marker), points: points)
        model.updated = points.last!.date
        model.snapshot = snapshot(marker)
        check(model.exportableWeek(at: now)?.readings == points)
        check(model.exportableWeek(at: end) == nil && model.exportableWeek(at: start) == nil)
        model.snapshot = snapshot("unknown")
        check(model.exportableWeek(at: now) == nil)
        model.snapshot = snapshot(nil)
        check(model.exportableWeek(at: now)?.readings == points)
        model.snapshot = snapshot(nil, used: 99)
        check(model.exportableWeek(at: now) == nil)
        model.snapshot = snapshot(marker, reset: end.addingTimeInterval(1))
        check(model.exportableWeek(at: now) == nil)
        model.snapshot = snapshot(marker)
        model.updated = now
        check(model.exportableWeek(at: now) == nil)
        model.history.owner = nil
        model.updated = points.last!.date
        check(model.exportableWeek(at: now) == nil)

        // Real file I/O, synthetic dialog. A cancelled or invalidated choice
        // must leave an existing file intact, including during a second click.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("synthetic.csv")
        func attempt(_ current: WeekRange?, _ result: ReadingExport.Stage,
                     cancel: Bool = false, swap: Bool = false, expired: Bool = false,
                     before: UInt64? = 1, known: Bool = true, choose: Bool = true,
                     denied: Bool = false, range: ReadingRange? = nil, line: Int = #line) throws {
            let sentinel = Data("saved before export".utf8)
            try sentinel.write(to: output)
            let selection = range ?? part
            let file = try ReadingCSV(selection)
            var calls = 0
            let initial = selection.series
            var source: WeekRange? = initial
            let lock = NSLock()
            var generation: UInt64 = before ?? 0
            var expiredNow = false
            let io = ReadingDestination(choose: { proposed in
                MainActor.preconditionIsolated()
                check(proposed.data == file.data, line)
                calls += 1
                source = current
                lock.withLock {
                    if swap { generation += 1 }
                    expiredNow = expired
                }
                if cancel { return nil }
                return denied ? dir.appendingPathComponent("missing/blocked.csv") : output
            }, stamp: {
                precondition(!Thread.isMainThread)
                return lock.withLock { generation == 0 ? nil : AuthStamp(inode:generation, changedSeconds:1, changedNanos:0) }
            }, now: { lock.withLock { expiredNow ? end : now } })
            let controller = ReadingExport(destination: io,
                loginMark: { known ? AuthStamp(inode:1,changedSeconds:1,changedNanos:0).mark : nil },current: { _ in source })
            controller.begin(selection)
            controller.begin(all)
            check(controller.stage == .busy, line)
            let until = Date().addingTimeInterval(3)
            while Date() < until && controller.stage == .busy {
                RunLoop.main.run(until: Date().addingTimeInterval(0.004))
            }
            check(calls == (choose ? 1 : 0) && controller.stage == result, line)
            let saved = try Data(contentsOf: output)
            check(saved == (result == .saved(file.rows) ? file.data : sentinel), line)
        }
        try attempt(week, .saved(3))
        try attempt(week, .unverified, before:2, choose:false)
        try attempt(week, .unverified, before:nil, choose:false)
        try attempt(week, .unverified, known:false, choose:false)
        try attempt(week, .ready, cancel: true)
        try attempt(week, .writeFailed, denied: true)
        try attempt(week, .changed, swap: true)
        try attempt(week, .expired, expired: true)
        try attempt(nil, .changed)
        try attempt(alternate, .changed)
        try attempt(series(points, marker, end.addingTimeInterval(1)), .changed)
        try attempt(series(points + [point(3800, 100)]), .saved(6), range: all)
        try attempt(series(Array(points.dropFirst())), .saved(3))
        try attempt(series(Array(points.dropFirst(3))), .changed)
        try attempt(series(points + [point(7000, 100)]), .changed)
        var corrected = points
        corrected[3] = point(1860, 14.01)
        try attempt(series(corrected), .changed)
        try attempt(series(points.filter { $0 != points[3] }), .changed)
        // When there is no file marker, a fresh read is opt-in and occurs
        // exactly once, after a destination is chosen. A failed check must
        // preserve the previous contents even when the file already exists.
        let bound = series(points, WeekHistory.key(marker))!
        let selected = ReadingRange(series: bound, from: 2, until: 4)
        func keyring(_ result: ReadingExport.Stage, confirmed: Bool = true, cancel: Bool = false,
                     account: String? = marker, used: Double = 100, reset: Date? = nil,
                     during: String = "", line: Int = #line) throws {
            let sentinel = Data("original CSV".utf8)
            try sentinel.write(to: output)
            let lock = NSLock()
            var inquiries = 0
            var choices = 0
            var done = false
            let io = ReadingDestination(choose: { proposed in
                MainActor.preconditionIsolated()
                check(proposed.data == subset.data && lock.withLock { inquiries == 0 }, line)
                choices += 1
                return cancel ? nil : output
            }, stamp: {
                precondition(!Thread.isMainThread)
                return lock.withLock { done && during == "file" ? AuthStamp(inode:1,changedSeconds:1,changedNanos:0) : nil }
            }, now: { lock.withLock { done && during == "expiry" ? end : now } }, verifyAccount: {
                precondition(!Thread.isMainThread)
                lock.withLock { inquiries += 1; done = true }
                if during == "timeout" { throw ReadFailure.timeout }
                let liveWindow = QuotaWindow(usedPercent:used,windowDurationMins:during == "short" ? 300 : 10080,
                                             resetsAt:(reset ?? end).timeIntervalSince1970)
                return Snapshot(accountId:account, rateLimits:Limit(primary:liveWindow,secondary:nil),
                                rateLimitsByLimitId:nil, loginMark:during == "stamp" ? "switched" : nil)
            })
            let controller = ReadingExport(destination:io, loginMark:{ nil }, current: { _ in
                lock.withLock { done && during == "selection" ? nil : bound }
            })
            check(controller.offersLiveCheck, line)
            controller.begin(selected, checkLive:confirmed)
            controller.begin(selected, checkLive:confirmed)
            check(controller.stage == .busy, line)
            let until = Date().addingTimeInterval(3)
            while Date() < until && controller.stage == .busy {
                RunLoop.main.run(until: Date().addingTimeInterval(0.004))
            }
            check(choices == (confirmed ? 1 : 0), line)
            check(lock.withLock { inquiries == (confirmed && !cancel ? 1 : 0) }, line)
            check(controller.stage == result, line)
            let saved = try Data(contentsOf:output)
            check(saved == (result == .saved(3) ? subset.data : sentinel), line)
        }
        try keyring(.saved(3))
        try keyring(.saved(3), used:14.12345678)
        try keyring(.ready, cancel:true)
        try keyring(.unverified, confirmed:false)
        try keyring(.unverified, account:nil)
        try keyring(.unverified, account:"other")
        try keyring(.unverified, used:14.12)
        try keyring(.unverified, used:101)
        try keyring(.unverified, reset:end.addingTimeInterval(1))
        try keyring(.unverified, during:"timeout")
        try keyring(.unverified, during:"short")
        try keyring(.unverified, during:"stamp")
        try keyring(.expired, during:"expiry")
        try keyring(.changed, during:"selection")
        try keyring(.changed, during:"file")
        print("\(tests) CSV checks, \(full.rows) rows in \(String(format: "%.1f", ms)) ms, \(full.data.count) bytes")
    }
}
