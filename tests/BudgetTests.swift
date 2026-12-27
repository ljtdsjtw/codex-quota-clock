import Foundation

enum BudgetTests {
    static func run() {
        var count = 0
        func check(_ ok: Bool, _ line: Int = #line) {
            precondition(ok, "BudgetTests.swift line \(line)")
            count += 1
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var sh = Calendar(identifier: .gregorian)
        sh.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func plan(_ at: Date, _ seconds: Double, _ used: Double, _ reserve: Int = 5,
                  _ calendar: Calendar? = nil, minutes: Int = 10080) -> WeeklyBudget? {
            let week = QuotaWindow(usedPercent: used, windowDurationMins: minutes,
                                   resetsAt: at.timeIntervalSince1970 + seconds)
            return WeeklyBudget(week: week, now: at, reserve: reserve, calendar: calendar ?? sh)
        }
        let original = plan(now, 84 * 3600, 22)!
        check(original.units == 7300 && original.days.count == 5)
        check(ClockStamp.short(original.reset).hasSuffix("04:00"))
        check(ClockStamp.time(now.addingTimeInterval(60)) == "16:01")
        check(ClockStamp.day(now).contains(" "))
        check(original.days.first?.seconds == 8 * 3600 && original.days.first?.units == 695)
        check(original.days.last?.seconds == 4 * 3600)
        check(original.days.reduce(0) { $0 + $1.units } == 7300)
        check(abs(original.firstHour - 73 / 84.0) < 1e-6)
        check(plan(now, 14400, 97)!.units == 0 && plan(now, 14400, 95)!.available == 0)
        check(plan(now, 60, 94.999)!.units == 0)
        check(plan(now, 30, 18.23)!.units == 7677)
        check(plan(now, 30, 18.230000001)!.units == 7676)
        check(plan(now, 30, 100, 0)!.available == 0)
        check(plan(now, 30, 0, 0)!.units == 10000)
        check(plan(now, 30, 0, 100)!.units == 0)
        check(plan(now, 30, -0.1) == nil && plan(now, 60, .nan) == nil)
        check(plan(now, 0, 20) == nil && plan(now, 605101, 12) == nil)
        check(plan(now, 60, 20, -1) == nil && plan(now, 90, 20, 101) == nil)
        check(plan(now, 600, 40, minutes: 300) == nil)
        check(plan(now, 8 * 3600, 20)?.days.count == 1)
        check(plan(now, 8 * 3600 + 1, 20)?.days.count == 2)
        check(WeeklyBudget.label(695) == "6.95%" && WeeklyBudget.label(7300) == "73%")
        let parser = ISO8601DateFormatter()
        var west = Calendar(identifier: .gregorian)
        west.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (label, length) in [("2026-03-08T00:00:00-08:00", 23), ("2026-11-01T00:00:00-07:00", 25)] {
            let start = parser.date(from: label)!
            let budget = plan(start, 172800, 0, 4, west)!
            check(budget.days.first?.seconds == Double(length * 3600))
            check(budget.days.first?.units == length * 200)
            check(budget.days.reduce(0) { $0 + $1.units } == 9600)
        }

        check(original.totalText == "73%" && original.hourText == "0.87%")
        check(plan(now, 3601, 94.9801)?.hourText == "0.01%")
        check(plan(now, 3600, 20)!.hourText == nil)
        check(plan(now, 30, 94.999)?.totalText == "<0.01%")
        check(plan(now, 30, 1.0.nextDown, 99)!.available > 0)
        check(plan(now, 30, Double.leastNonzeroMagnitude, 0)?.units == 9999)
        let late = parser.date(from: "2027-01-15T23:55:00+08:00")!
        let split = plan(late, 7200, 74, 8)!
        check(split.days.map(\.units) == [75, 1725] && split.hourText == "9%")
        check(plan(late.addingTimeInterval(285), 45, 80)!.days.map(\.units) == [500, 1000])
        let small = plan(sh.startOfDay(for: now), 172800.000001, 99.98, 0)!
        check(small.days.map(\.units) == [0, 1, 1])
        let moved = plan(now, 84 * 3600, 22, 5, west)!
        check(moved.days.first?.units == 2085 && moved.units == original.units)
        let shClock = BudgetClock(now: now, zone: sh.timeZone)
        check(shClock.stamp(now.addingTimeInterval(35), seconds: true) == "16:00:35")
        check(shClock.dayName(now) == "今天余下" && shClock.dayName(late.addingTimeInterval(300)) == "1/16 周六")
        let fold = parser.date(from: "2026-11-01T01:45:00-07:00")!
        let clock = BudgetClock(now: fold, zone: west.timeZone)
        check(clock.stamp(fold) == "01:45 GMT−7")
        check(clock.stamp(fold.addingTimeInterval(1800)) == "01:15 GMT−8")
        var boundaries = 0
        for unit in 0...10000 {
            let p = Double(unit) / 100
            for (input, expected) in [(p, unit), (p.nextDown, unit), (p.nextUp, unit + 1)]
                where (0...100).contains(input) {
                precondition(plan(now, 30, input, 0)!.units == 10000 - expected)
                boundaries += 1
            }
        }
        check(boundaries == 30001)
        var trials = 0
        for timeZone in ["Asia/Shanghai", "America/Los_Angeles", "Australia/Lord_Howe", "Asia/Kathmandu"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: timeZone)!
            for k in 0..<250 {
                let seconds = (k * 7919) % 604800 + 1
                let start = now.addingTimeInterval(Double(k * 3717))
                let used = Double((k * 197) % 100001) / 1000
                let reserve = k % 101
                let result = plan(start, Double(seconds), used, reserve, calendar)!
                let amount = result.days.reduce(0) { $0 + $1.units }
                let total = result.days.reduce(0) { $0 + $1.seconds }
                precondition(amount == result.units && total == Double(seconds))
                precondition(Double(amount) <= max(0, 100 - used - Double(reserve)) * 100 + 1e-7)
                precondition(result.days.allSatisfy { $0.units >= 0 && $0.seconds > 0 })
                precondition(zip(result.days, result.days.dropFirst()).allSatisfy { $0.end == $1.start })
                trials += 1
            }
        }
        print("\(count) weekly budget checks, \(boundaries) rounding boundaries and \(trials) allocation cases passed")
    }
}
