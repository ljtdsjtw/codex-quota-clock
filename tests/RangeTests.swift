import Foundation

enum RangeTests {
    static let zero = 1_800_000_000
    static func reading(_ offset: Int, _ amount: Double) -> Observation {
        Observation(date: dateOf(zero + offset), fraction: amount / 100)
    }
    static let minutes: [Int: Int64] = [zero: 100, zero+60: 30, zero+120: 40, zero+180: 200]
    static let regular = [reading(12, 25), reading(33, 25), reading(70, 25.2), reading(140, 29), reading(199, 31)]
    static let overnight = [reading(-65000, 15), reading(-64940, 16), reading(-6000, 18), reading(20, 91)]
    static func create(_ rows: [Observation], _ owner: String? = "offline", _ shift: Int = 0) -> WeekRange? {
        WeekRange(owner: owner, reset: dateOf(zero+84000+shift), points: rows)
    }

    static func run() {
        var count = 0
        func check(_ condition: Bool, _ line: Int = #line) {
            precondition(condition, "RangeTests.swift line \(line)")
            count += 1
        }
        let a = regular.first!, b = regular.last!
        let series = create(regular)!
        var range = series.selection()
        func index(_ buckets: [Int: Int64], updated: Date = b.date) -> LocalMinutes? {
            LocalMinutes(series: series, minutes: buckets, partial: false, updated: updated)
        }
        let local = index(minutes)!
        check(range.deltaText.contains("6 ") && range.gapCount == 0)
        check(local.subtotal(range) == .sum(zero+60, zero+180, 70))
        check(index([:])?.subtotal(range) == .sum(zero+60, zero+180, 0))
        check(index([zero+60: .max, zero+120: 1]) == nil && index([zero+60: -2]) == nil)
        check(index(minutes, updated: a.date)?.subtotal(range) == .unverified)
        range.move(.end, to: 0)
        check(range.first == a && range.until == 1 && range.deltaText == "读数未变")
        check(local.subtotal(range) == .tooShort)
        range.move(.end, to: 100)
        range.move(.start, to: 100)
        check(range.until == 4 && range.from == 3)
        range.move(.start, to: -100)
        check(range.from == 0 && range.last == b)
        check(range.handle(at: 0.4) == .start && range.handle(at: 0.8) == .end)
        check(series.index(of: b) == 4 && series.index(of: reading(199, 31.1)) == nil)
        check(series.selection(pinned: regular[2]).first == regular[2])
        check(series.selection(pinned: b).first == a)
        check(series.selection(pinned: reading(21, 22)).first == a)
        check(series.nearest(-2) == 0 && series.nearest(44) == 4 && series.nearest(.nan) == 0)
        for i in regular.indices { check(series.nearest(series.fraction(i)) == i) }
        check(range.rebased(on: create(regular + [reading(300, 35)])!)?.last == b)
        check(range.rebased(on: create(Array(regular.dropLast()) + [reading(205, 32)])!) == nil)
        check(range.rebased(on: create(regular, "other")!) == nil)
        check(range.rebased(on: create(regular, "offline", 1)!) == nil)
        check(create(regular, "") == nil && create(regular, nil) == nil)
        check(create([a]) == nil && create([]) == nil)
        check(create([a, reading(90, 24), b]) == nil)
        check(create([a, reading(100, 27), reading(80, 29), b]) == nil)
        check(create([a, reading(12, 26)]) == nil && create([a, reading(23, .nan)]) == nil)
        check(create([a, reading(25, 101)]) == nil && create([a, reading(84000, 55)]) == nil)
        check(create([reading(-604800, 21), b]) == nil)
        check(create([a, reading(912, 25)])!.selection().gapCount == 0)
        let gap = create([a, reading(28812, 100)])!
        check(gap.start(.five) == nil && gap.start(.hour) == nil)
        check(gap.selection().gapCount == 1 && gap.selection().deltaText.contains("75 "))
        check(create([a, reading(973, 25.01)])!.selection().deltaText.contains("不足"))
        let la = TimeZone(identifier: "America/Los_Angeles")!
        let iso = ISO8601DateFormatter()
        let fall = ["2026-11-01T08:55:00Z","2026-11-01T09:05:00Z"].enumerated().map {
            Observation(date: iso.date(from: $0.element)!, fraction: 0.2 + Double($0.offset) * 0.1)
        }
        let change = WeekRange(owner: "DST", reset: fall.last!.date.addingTimeInterval(3600), points: fall)!.selection()
        check(change.stamp(change.first.date, zone: la) == "11/1 01:55:00 GMT−7")
        check(change.stamp(change.last.date, zone: la) == "11/1 01:05:00 GMT−8")
        let midnight = create([reading(-57601, 5), reading(-57600, 6), reading(-57100, 7), b])!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        check(midnight.start(.day, calendar: cal) == 1)
        let pts = (0...10080).map { i in
            Observation(date: dateOf(zero+i*59), fraction: Double(i)/10080)
        }
        let dense = WeekRange(owner: "speed", reset: dateOf(zero+604800), points: pts)!
        let buckets = Dictionary(uniqueKeysWithValues: (0..<10080).map { (zero + $0 * 60, Int64(1)) })
        let prefix = LocalMinutes(series: dense, minutes: buckets, partial: true, updated: dateOf(zero+604800))!
        var pair = dense.selection()
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0..<10080 {
            pair.move(.start, to: dense.nearest(dense.fraction(i)))
            check(pair.from == i && pair.until == 10080 && pair.gapCount == 0)
            let integral = 9912 - (i*59+59)/60
            if integral == 0 {
                check(prefix.subtotal(pair) == .tooShort)
            } else {
                check(prefix.subtotal(pair) == .sum(zero + (9912 - integral)*60, zero+9912*60, Int64(integral)))
            }
        }
        print("\(count) range checks, 10,080 selections and subtotals",
              String(format: "%.1f ms", 1000 * (ProcessInfo.processInfo.systemUptime - start)))
    }
}
