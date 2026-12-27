import Foundation

// A five-hour allowance runs out after four hours. A weekly allowance
// runs out after six days. Deliberately leave long stretches at zero.
enum AlertWeek {
    static func run() {
        let origin = Date(timeIntervalSince1970:1_800_000_000)
        let rules = QuotaAlertRules(week:10,short:5,recovery:.both)
        let week = 7 * 86400
        let short = 5 * 3600
        let expected: [(Int,Int,QuotaAlert.Kind)] = (0..<33).flatMap { i -> [(Int,Int,QuotaAlert.Kind)] in
            [(i * short + 13_680,300,.low),((i+1) * short,300,.recovered)]
        } + [(466_560,10080,.low),(week,10080,.recovered)]
        let schedule = expected.sorted { $0.0 < $1.0 }
        var total = 0
        for interval in [30,60,120,300] {
            var maxLag = 0, sumLag = 0
            // Try every whole-second offset, so an aligned sampling clock
            // cannot conceal the wait between a crossing and the next read.
            for phase in 0..<interval {
                var tracker = QuotaAlertTracker()
                var observed: [(Int,Int,QuotaAlert.Kind)] = []
                var messages = 0
                for t in stride(from:phase,through:week+phase,by:interval) {
                    func window(_ period: Int, _ empty: Int) -> QuotaWindow {
                        let elapsed = t % period
                        return .init(usedPercent:100 * Double(min(empty,elapsed)) / Double(empty),
                                     windowDurationMins:period/60,
                                     resetsAt:origin.timeIntervalSince1970 + Double(t-elapsed+period))
                    }
                    let now = origin.addingTimeInterval(Double(t))
                    let events = tracker.observe(owner:"synthetic",plan:nil,
                        windows:[window(short,14400),window(week,6*86400)],at:now,now:now,rules:rules)
                    if QuotaAlert.Message(events) != nil { messages += 1 }
                    for event in events { observed.append((t,event.minutes,event.kind)) }
                }
                precondition(observed.count == 68 && messages == 68 && schedule.count == 68)
                for (actual,ideal) in zip(observed,schedule) {
                    let lag = actual.0 - ideal.0
                    precondition(actual.1 == ideal.1 && actual.2 == ideal.2)
                    precondition(lag >= 0 && lag < interval && actual.0 % interval == phase)
                    maxLag = max(lag,maxLag)
                    sumLag += lag
                }
                total += week / interval + 1
            }
            precondition(maxLag == interval - 1 && sumLag * 2 == 68 * interval * (interval - 1))
            print("Synthetic week: interval",interval,"phases",interval,"messages per week",68,
                  "mean detection lag",Double(sumLag)/Double(interval*68),"max",maxLag,"seconds")
        }
        precondition(total == 2_419_710)
        print("Weekly replay:",total,"observations across 510 sampling phases, no missing or duplicate events")
    }
}
