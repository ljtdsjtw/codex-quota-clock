import Foundation

enum ChangeTests {
    static let stamp = Date(timeIntervalSince1970: 1_800_000_000)
    static let week = 604800.0
    static let short = 18000.0

    static func data(_ offset: Double, _ used: Double, _ end: Double, quick: Double? = nil,
                     shortEnd: Double? = nil, owner: String? = "sample", guardMode: Bool = false) -> WidgetData {
        func window(_ value: Double, _ minutes: Int, _ deadline: Double) -> QuotaWindow {
            QuotaWindow(usedPercent: value, windowDurationMins: minutes,
                        resetsAt: stamp.timeIntervalSince1970 + deadline)
        }
        let other = quick.map { window($0, 300, shortEnd ?? end) }
        return WidgetData(week: window(used, 10080, end), synced: stamp.addingTimeInterval(offset),
                          monthly: 100, otherWindow: other, fromGuard: guardMode, owner: owner)
    }

    static func examples() -> [QuotaChange] {
        QuotaChange.record(previous: data(-30, 96.2, 0, quick: 100),
                           current: data(30, 2, week, quick: 37.62, shortEnd: short, guardMode: true))
    }

    static func run() throws {
        var count = 0
        func check(_ value: Bool, _ line: Int = #line) {
            precondition(value, "ChangeTests.swift line \(line)")
            count += 1
        }
        let previous = data(-30, 90, 0)
        let new = data(30, 100, week)
        func pair(_ a: WidgetData?, _ b: WidgetData) -> [QuotaChange] {
            QuotaChange.record(previous: a, current: b)
        }
        check(pair(nil, new).isEmpty)
        let plan = WidgetData(week: new.week, synced: new.synced, monthly: 100, planType: "plus", owner: new.owner)
        check(pair(previous, plan).isEmpty)
        check(pair(previous, new).first?.kind == .renewed)
        check(pair(previous, data(30, 3, week, owner: "other")).isEmpty)
        check(pair(previous, data(30, 3, week, owner: nil)).isEmpty)
        check(pair(data(-30, 20, 0, owner: ""), data(30, 1, week, owner: "")).isEmpty)
        check(pair(new, previous).isEmpty && pair(new, new).isEmpty)
        check(pair(previous, data(30, 110, week)).isEmpty)
        check(pair(previous, data(30, 10, week + 333)).isEmpty)
        check(pair(previous, data(week, 10, week * 2)).isEmpty)
        check(pair(previous, data(30, 3, 5000)).first?.kind == .moved)
        check(pair(data(-60, 25, 3000), data(-30, 20, 3000)).first?.kind == .lower)
        check(pair(data(-60, 25, 3000), data(-30, 25, 3299)).isEmpty)
        check(pair(data(-60, 25, 3000), data(-30, 26, 3300)).first?.kind == .moved)
        check(pair(data(-60, 25, 3000), data(-30, 26, 3000)).isEmpty)
        let both = examples()
        check(both.map(\.minutes) == [10080, 300])
        check(both.allSatisfy { $0.kind == .renewed && $0.before.fromGuard == false && $0.after.fromGuard == true })
        check(both.first?.before.used == 96.2 && both.last?.after.used == 37.62)
        var cached = data(30, 2, week, quick: 37.62, shortEnd: short)
        cached.changes = both
        let decoded = try JSONDecoder().decode(WidgetData.self, from: JSONEncoder().encode(cached))
        check(decoded.changes == both)
        check(pair(decoded, data(90, 20, week, quick: 40, shortEnd: short)) == both)
        check(pair(decoded, data(90, 20, week)) == [both[0]])
        check(pair(decoded, data(90, 20, week, owner: "different")).isEmpty)
        check(pair(decoded, data(90, 0, week)).first?.kind == .lower)
        check(pair(decoded, data(90, 4, week + 300)).first?.kind == .moved)
        var shifted = data(90, 4, week + 200)
        shifted.changes = both
        check(pair(shifted, data(220, 5, week + 350)).isEmpty)
        print("\(count) window change checks passed")
    }
}
