import Foundation
import SwiftUI

@MainActor enum ReserveTests {
    private static let end = Date(timeIntervalSince1970:1_800_000_000)
    private static func records(step: Int = 60, prior: Double = 3, recent: Double = 3, used: Double = 90,
                                left: Int = 86400, round: Bool = false) -> WeekHistory {
        let all = stride(from:0, through:3900, by:step).reversed().map { seconds -> Observation in
            let current = recent * (Double(min(seconds,1800)) / 1800)
            let older = prior * (Double(max(0,seconds-1800)) / 1800)
            let amount = used - current - older
            return Observation(date:end.addingTimeInterval(-Double(seconds)),fraction:(round ? amount.rounded() : amount)/100)
        }
        return WeekHistory(reset:end.timeIntervalSince1970+Double(left),owner:"sample",points:all)
    }

    static func run() throws {
        var checks = 0
        func check(_ ok: Bool, _ line: Int = #line) {
            precondition(ok,"ReserveTests line \(line)")
            checks += 1
        }
        func calculate(_ series: WeekHistory, used: Double = 90, left: Int = 86400, reserve: Int = 5,
                       age: Double = 0, interval: Int = 60, window: Int = 10080) -> ReserveTiming? {
            let week = QuotaWindow(usedPercent:used, windowDurationMins:window, resetsAt:end.timeIntervalSince1970+Double(left))
            return ReserveTiming(history:series,week:week,updated:end,now:end.addingTimeInterval(age),
                                 reserve:reserve,interval:interval)
        }
        let full = records()
        let stable = calculate(full)!
        check(stable.recent.seconds == 1800 && stable.hour.seconds == 3600)
        check(stable.minutes == nil)
        check(stable.recent.paceLabel.hasSuffix("3%") && stable.hour.paceLabel.hasSuffix("6%"))
        let rounded = records(round:true)
        check(calculate(rounded)?.minutes == 30...60)
        check(calculate(rounded,age:330,interval:300)?.minutes == 25...55)
        check(calculate(full,age:-1) == nil && calculate(full,age:91) == nil)
        check(calculate(full,age:331,interval:300) == nil)
        check(calculate(full,used:88) == nil && calculate(full,left:70000) == nil)
        check(calculate(full,reserve:10) == nil && calculate(full,reserve:11) == nil)
        check(calculate(full,reserve:-1) == nil && calculate(full,reserve:101) == nil)
        check(calculate(full,window:300) == nil)
        check(calculate(records(used:94.0),used:94.0) == nil)
        check(calculate(records(used:94.55),used:94.55) == nil)
        check(calculate(records(left:3600,round:true),left:3600)?.minutes == nil)
        check(calculate(records(left:3601,round:true),left:3601)?.minutes == 30...60)
        check(calculate(records(left:601000),left:601000) != nil)
        check(calculate(records(left:603000),left:603000) == nil)
        check(calculate(records(prior:3,recent:0)) == nil)
        check(calculate(records(prior:1,recent:4,round:true))?.minutes == nil)
        check(calculate(records(prior:4,recent:1,round:true))?.minutes == nil)
        check(calculate(records(prior:0.1,recent:0.2)) == nil)
        check(calculate(records(step:300, round:true))?.minutes == 30...60)
        check(calculate(records(step:400)) == nil)
        var broken = full
        broken.owner = nil
        check(calculate(broken) == nil)
        broken = full
        broken.points.removeSubrange((broken.points.count-26)...(broken.points.count-21))
        check(calculate(broken) == nil)
        broken = full
        broken.points.removeLast()
        check(calculate(broken) == nil)
        for anomaly in [Double.nan,.infinity,-1,1.001,0,0.91] {
            broken = full
            broken.points[40] = Observation(date:full.points[40].date,fraction:anomaly)
            check(calculate(broken) == nil)
        }
        broken = full
        broken.points[40] = broken.points[41]
        check(calculate(broken) == nil)
        broken = full
        let halt = broken.points.count - 16
        for i in halt..<broken.points.count {
            broken.points[i] = Observation(date:broken.points[i].date,fraction:0.9)
        }
        check(calculate(broken) == nil)
        let varied = calculate(records(prior:2,recent:4,round:true))!
        check(varied.recent.spent == 4 && varied.hour.spent == 6 && varied.minutes == nil)
        // Same changes over 30 and 60 minutes, with all recent use in the last
        // quarter hour. An equal pair of extrapolations misses this acceleration.
        var burst = rounded
        for (index,point) in rounded.points.enumerated() {
            let ago = end.timeIntervalSince(point.date)
            if ago <= 1800 {
                let amount = max(87,90 - ago/300).rounded()
                burst.points[index] = Observation(date:point.date,fraction:amount/100)
            }
        }
        check(calculate(burst) != nil && calculate(burst)?.minutes == nil)
        // Exact linear ramps through irregular sampling endpoints.
        var visible = 0, attempted = 0
        for cadence in [15,30,55,60,75,91,115,120,158,180,230,255,266,300,330] {
            for half in 2...9 {
                let series = records(step:cadence,prior:Double(half),recent:Double(half))
                let result = calculate(series)!
                for sample in [result.recent,result.hour] {
                    check(abs(sample.spent / sample.seconds - Double(half)/1800) < 1e-8)
                }
            }
            for rate in [3,4.5,5,6,6.75,7.5,8,9.25,12,16] {
                for phase in -50..<50 {
                    let actual = 90 + Double(phase)/100
                    let series = records(step:cadence,prior:rate/2,recent:rate/2,used:actual,round:true)
                    attempted += 1
                    if let range = calculate(series)?.minutes {
                        visible += 1
                        let crossing = (94.5 - actual) * 60 / rate
                        check(Double(range.lowerBound) <= crossing + 1e-8)
                        check(crossing <= Double(range.upperBound) + 1e-8)
                        check(range.lowerBound > 0 && range.lowerBound % 5 == 0 && range.upperBound % 5 == 0)
                    }
                }
            }
        }
        check(attempted == 15000 && visible > 5000)
        print("\(checks) reserve checks, \(visible)/\(attempted) steady timings, all displayed ranges contain crossing")
        for (name,old,new,used,remaining,appearance) in [
            ("reserve-steady",3.0,3.0,90.0,86400,ColorScheme.light),
            ("reserve-pace",2.0,4.0,90.0,259200,.dark),
            ("reserve-edge",10.0,10.0,94.0,15000,.light),
            ("reserve-pause",4.0,0.0,90.0,259200,.dark)
        ] {
            let model = Model()
            model.history = records(prior:old, recent:new, used:used, left:remaining, round:true)
            let week = QuotaWindow(usedPercent:used,windowDurationMins:10080,resetsAt:model.history.reset)
            model.now = end
            model.updated = end
            model.snapshot = Snapshot(accountId:nil,rateLimits:Limit(primary:week,secondary:nil),rateLimitsByLimitId:nil)
            try OfflinePreview.save(BudgetPopover(model:model,reserve:.constant(5)),name,appearance)
        }
    }
}
