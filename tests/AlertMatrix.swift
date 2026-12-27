import Foundation

// The same trace can be compiled against 1.28 with -D LEGACY_ALERT_RULES.
// No UserDefaults, model calls, or notification service are involved.
enum AlertMatrix {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static func at(_ t: Int) -> Date { start.addingTimeInterval(Double(t)) }
    private static func window(_ minutes: Int, _ used: Double, until end: Int) -> QuotaWindow {
        .init(usedPercent: used, windowDurationMins: minutes, resetsAt: at(end).timeIntervalSince1970)
    }

    // Two short periods, one exhausted and one lightly used. A weekly
    // refill happens before its scheduled boundary, then the week rolls over.
    static func trace(_ rules: QuotaAlertRules) -> [String] {
        var tracker = QuotaAlertTracker()
        var received = [String]()
        func read(_ t: Int, _ week: Double, _ short: Double) {
            let weekEnd = t < 27000 ? 27000 : 27000 + 604800
            let shortEnd = (t / 18000 + 1) * 18000
            let events = tracker.observe(owner: "test", plan: nil,
                windows: [window(300, short, until: shortEnd), window(10080, week, until: weekEnd)],
                at: at(t), now: at(t), rules: rules)
            precondition(events.count == Set(events.map(\.minutes)).count)
            for event in events { received.append("\(t) \(event.minutes) \(event.kind)") }
        }
        read(0, 20, 2)
        read(30, 100, 100)
        read(60, 0, 100)
        read(17999, 30, 100)
        read(18000, 30, 1)
        read(18030, 30, 1)
        read(27000, 1, 10)
        read(36000, 1, 0)
        read(36030, 1, 0)
        return received
    }

    static func run() throws {
        let levels: [Int?] = [nil] + QuotaAlertRules.levels.map(Optional.some)
        let targets = [
            ["18000 300 recovered"],
            ["27000 10080 renewed"],
            ["18000 300 recovered", "27000 10080 renewed"]
        ]
        var matches = [0, 0, 0], count = 0
        func record(_ actual: [String]) {
            count += 1
            for i in targets.indices where actual == targets[i] { matches[i] += 1 }
        }
        for week in levels {
            for short in levels {
                #if LEGACY_ALERT_RULES
                for recovery in [false, true] {
                    record(trace(.init(week: week, short: short, recovery: recovery)))
                }
                #else
                for mask in 0..<16 {
                    let rules = QuotaAlertRules(week: week, short: short,
                        recovery: .init(week: mask & 1 != 0, short: mask & 2 != 0),
                        renewal: .init(week: mask & 4 != 0, short: mask & 8 != 0))
                    let raw = try JSONEncoder().encode(rules)
                    let decoded = try JSONDecoder().decode(QuotaAlertRules.self, from: raw)
                    precondition(decoded == rules)
                    precondition(rules.enabled == (week != nil || short != nil || mask != 0))
                    var expected = [String]()
                    if week != nil { expected.append("30 10080 low") }
                    if short != nil { expected.append("30 300 low") }
                    if mask & 1 != 0 { expected.append("60 10080 recovered") }
                    if mask & 2 != 0 { expected.append("18000 300 recovered") }
                    else if mask & 8 != 0 { expected.append("18000 300 renewed") }
                    if mask & 4 != 0 { expected.append("27000 10080 renewed") }
                    if mask & 8 != 0 { expected.append("36000 300 renewed") }
                    let actual = trace(decoded)
                    precondition(actual == expected, "Got \(actual), expected \(expected)")
                    record(actual)
                }
                #endif
            }
        }
        #if LEGACY_ALERT_RULES
        precondition(count == 162 && matches == [0, 0, 0])
        #else
        precondition(count == 1296 && matches == [1, 1, 1])
        #endif
        print("Alert settings:", count, "configurations. Exact matches for 5h recovery only, week reset only, both:", matches)
    }
}
