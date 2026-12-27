import SwiftUI

@MainActor enum MenuTests {
    static func run() {
        var n = 0
        func check(_ condition: Bool, _ line: Int = #line) {
            precondition(condition, "MenuTests.swift line \(line)")
            n += 1
        }
        let week = Pace(duration: 604800, remaining: 302400, used: 0.22)
        let short = Pace(duration: 18000, remaining: 7210, used: 0.95)
        check(MenuDisplay.standard.text(week: week, short: short, stale: false) == "78%")
        check(MenuDisplay.standard.text(week: week, short: short, stale: true) == "上次余 78%")
        check(WeekMeter(short, stale: false) == nil && WeekMeter(week, stale: true) == nil)
        let meter = WeekMeter(week, stale: false)!
        check(meter.detail == "时间剩余 50%  ·  比均匀进度多 28 个百分点")
        check(meter.spoken == "本周时间剩余 50%，比均匀进度多 28 个百分点")
        let symbol = WeekSymbol(meter)
        check(symbol.image.size == NSSize(width: 18, height: 14) && symbol.image.isTemplate)
        check(symbol.image === WeekSymbol(meter).image)
        check(MenuDisplay.compact.text(week: week, short: short, stale: false) == "78%")
        check(MenuDisplay.both.text(week: week, short: short, stale: false) == "周 78% · 5h 5%")
        check(MenuDisplay.both.text(week: week, short: nil, stale: false) == "周 78%")
        check(MenuDisplay.time.text(week: week, short: nil, stale: false) == "78% · 3天12时")
        check(MenuDisplay.allCases.map(\.rawValue) == ["standard", "compact", "time", "both", "pace", "budget"])
        check(MenuDisplay.pace.text(week: week, short: short, stale: false) == "78% 多28pp")
        check(MenuDisplay.pace.text(week: week, short: short, stale: true) == "上次 78%")
        func sample(_ used: Double, _ left: Double = 302400) -> String {
            MenuDisplay.pace.text(week: Pace(duration: 604800, remaining: left, used: used),
                                  short: nil, stale: false)
        }
        check(sample(0.5) == "50% 持平")
        check(sample(0.5004) == "50% 持平")
        check(sample(0.4996) == "50% 持平")
        check(sample(0.5006) == "49.9% 少0.1pp")
        check(sample(0.4994) == "50.1% 多0.1pp")
        check(sample(0.0632) == "93.7% 多43.7pp")
        check(sample(0.9999) == "<0.1% 少50pp")
        check(sample(0.0001) == ">99.9% 多50pp")
        check(sample(0, 604800) == "100% 持平")
        check(sample(1, 1) == "↻ <1分")
        let empty = Pace(duration:604800,remaining:302400,used:1)
        let spent = Pace(duration:18000,remaining:8100,used:1)
        let almostSpent = Pace(duration:18000,remaining:8100,used:100.0.nextDown / 100)
        check(MenuDisplay.both.text(week:week,short:spent,stale:false) == "周 78% · 5h ↻ 2时15分")
        check(MenuDisplay.both.text(week:empty,short:short,stale:false) == "周 ↻ 3天12时 · 5h 5%")
        check(MenuDisplay.both.text(week:empty,short:spent,stale:false) == "周 ↻ 3天12时 · 5h ↻ 2时15分")
        check(MenuDisplay.both.text(week:nil,short:spent,stale:false) == "5h ↻ 2时15分")
        check(MenuDisplay.both.text(week:week,short:almostSpent,stale:false) == "周 78% · 5h <0.1%")
        check(MenuDisplay.both.text(week:empty,short:spent,stale:true) == "上次 周 0% · 5h 0%")
        check(MenuDisplay.both.text(week:week,short:spent,stale:false,resetWhenEmpty:false) == "周 78% · 5h 0%")
        check(MenuDisplay.budget.text(week:week,short:spent,stale:false,
              budget:WeeklyBudget.Remainder(used:22,reserve:78)) == "周预算 0%")
        for mode in MenuDisplay.allCases {
            check(mode.text(week:empty,short:nil,stale:false).contains("↻ 3天12时"))
            check(!mode.text(week:empty,short:spent,stale:true).contains("↻"))
            check(!mode.text(week:empty,short:spent,stale:false,resetWhenEmpty:false).contains("↻"))
            check(mode.text(week: week, short: short, stale: true).contains("上次"))
            check(mode.text(week: nil, short: short, stale: false) == (mode == .both ? "5h 5%" : "额度"))
            check(mode.text(week: nil, short: nil, stale: true) == "额度")
        }
        for (seconds, label) in [(0.0, "—"), (Double.nan, "—"), (Double.infinity, "—"), (59, "<1分"), (60, "1分"),
                                 (3599, "59分"), (3600, "1时"), (3660, "1时1分"), (86400, "1天"), (604800, "7天")] {
            check(MenuDisplay.countdown(seconds) == label)
        }
        check(ClockViewport<EmptyView>.height(measured: 720, available: 1100) == 720)
        check(ClockViewport<EmptyView>.height(measured: 720, available: 600) == 564)
        check(ClockViewport<EmptyView>.height(measured: 0, available: 720) == 620)
        check(ClockViewport<EmptyView>.height(measured: 294.3, available: 680) == 295)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = Model()
        model.now = now
        model.updated = now.addingTimeInterval(20)
        let q = QuotaWindow(usedPercent: 90, windowDurationMins: 10080,
                            resetsAt: now.timeIntervalSince1970 + 86400)
        let quick = QuotaWindow(usedPercent: 40, windowDurationMins: 300, resetsAt: now.timeIntervalSince1970 + 1)
        model.updated = now
        let spentWeek = QuotaWindow(usedPercent:100,windowDurationMins:10080,resetsAt:q.resetsAt)
        let spentShort = QuotaWindow(usedPercent:100,windowDurationMins:300,resetsAt:quick.resetsAt)
        model.snapshot = Snapshot(accountId:nil,rateLimits:Limit(primary:spentShort,secondary:spentWeek),rateLimitsByLimitId:nil)
        check(model.menuAccessibility(.both) == "本周额度已用尽，1 天后重置。五小时额度已用尽，不足 1 分钟后重置")
        check(!model.menuAccessibility(.both,resetWhenEmpty:false).contains("已用尽"))
        check(!model.menuAccessibility(.pace).contains("均匀进度"))
        model.problem = "offline"
        check(!model.menuAccessibility(.both).contains("已用尽"))
        model.problem = nil
        model.now = now.addingTimeInterval(1)
        check(!model.menuAccessibility(.both).contains("五小时"))
        model.now = now
        model.updated = now.addingTimeInterval(20)
        model.snapshot = Snapshot(accountId: nil, rateLimits: Limit(primary: quick, secondary: q), rateLimitsByLimitId: nil)
        check(model.visibleWeek == nil && model.shortPace == nil)
        model.updated = now
        check(model.menuSummary.hasPrefix("本周剩余 10%") && model.shortPace != nil)
        check(model.menuAccessibility(.both).contains("本周剩余 10%"))
        check(model.menuAccessibility(.both).contains("五小时剩余 60%"))
        check(!model.menuAccessibility(.standard).contains("五小时"))
        check(model.menuAccessibility(.standard).contains("本周时间剩余 14.3%"))
        check(model.menuMeter(.standard,resetWhenEmpty:true)?.balance == model.visibleWeek?.quotaLeft)
        model.problem = "offline"
        check(model.menuMeter(.standard,resetWhenEmpty:true) == nil)
        check(!model.menuAccessibility(.standard).contains("均匀进度"))
        model.problem = nil
        check(model.menuAccessibility(.time).contains("1 天后重置"))
        check(model.menuAccessibility(.pace).contains("比均匀进度少 4.3 个百分点"))
        let amount = model.menuBudget(.budget,reserve:5)
        check(amount?.menuDetail == "预留目标 5%  ·  本周可分配 5%")
        check(model.menuBudget(.compact,reserve:5) == nil)
        check(model.menuBudget(.budget,reserve:101) == nil)
        check(model.menuBudget(.budget,reserve:0)?.text == "10%")
        check(model.menuBudget(.budget,reserve:100)?.text == "0%")
        check(model.menuAccessibility(.budget,budget:amount).contains("预留目标 5%"))
        check(model.menuAccessibility(.budget,budget:amount).contains("本周剩余 10%"))
        check(!model.menuAccessibility(.pace,budget:amount).contains("预留目标"))
        model.problem = "fixture"
        check(model.menuBudget(.budget,reserve:5) == nil)
        check(!model.menuAccessibility(.budget,budget:amount).contains("可分配"))
        check(MenuDisplay.budget.text(week:model.visibleWeek, short:nil, stale:true, budget:amount) == "上次余 10%")
        check(model.menuAccessibility(.pace).contains("上次剩余"))
        check(!model.menuAccessibility(.pace).contains("均匀进度"))
        model.problem = nil
        model.now = now.addingTimeInterval(1)
        check(!model.menuAccessibility(.both).contains("五小时"))
        check(model.visibleWeek != nil && model.shortPace == nil)
        model.now = now.addingTimeInterval(1800)
        check(model.menuSummary.hasPrefix("上次剩余 10%"))
        check(model.menuBudget(.budget,reserve:5) == nil)
        check(!model.menuAccessibility(.pace).contains("均匀进度"))
        model.now = now.addingTimeInterval(86400)
        check(model.menuAccessibility(.pace) == WeekStatus.expired.title)
        check(model.menuBudget(.budget,reserve:5) == nil)
        check(model.visibleWeek == nil && model.menuSummary == WeekStatus.expired.title)
        model.now = now
        model.snapshot = Snapshot(accountId: nil, rateLimits: Limit(primary: quick, secondary: nil), rateLimitsByLimitId: nil)
        check(model.visibleWeek == nil && model.menuAccessibility(.both).hasPrefix("五小时剩余 60%"))
        check(!model.menuAccessibility(.both).contains("本周"))
        model.problem = "test"
        check(model.menuAccessibility(.both).contains("五小时上次剩余 60%"))
        check(model.menuBudget(.budget,reserve:0) == nil)
        model.problem = nil
        func readout(_ used: Double, _ reserve: Int) -> String {
            let current = QuotaWindow(usedPercent:used,windowDurationMins:10080,resetsAt:q.resetsAt)
            model.snapshot = Snapshot(accountId:nil,rateLimits:Limit(primary:current,secondary:nil),rateLimitsByLimitId:nil)
            let budget = model.menuBudget(.budget,reserve:reserve)
            let label = MenuDisplay.budget.text(week:model.visibleWeek,short:nil,stale:model.stale,budget:budget,resetWhenEmpty:false)
            if let budget {
                check(budget.text == WeeklyBudget(week:current,now:now,reserve:reserve)?.totalText)
                let voice = model.menuAccessibility(.budget,budget:budget,resetWhenEmpty:false)
                check(voice.contains("预留目标 \(reserve)%") && !voice.contains("<"))
                if label.contains("<") { check(voice.contains("小于0.01%")) }
            }
            return label
        }
        check(readout(22,5) == "周预算 73%")
        check(readout(93.7,5) == "周预算 1.3%")
        check(readout(95,5) == "周预算 0%")
        check(model.menuSummary(using:model.menuBudget(.budget,reserve:5)).hasPrefix("本周剩余 5%"))
        check(readout(95.0.nextDown,5) == "周预算 <0.01%")
        check(model.menuSummary(using:model.menuBudget(.budget,reserve:5)).hasPrefix("本周剩余 >5%"))
        check(model.menuAccessibility(.budget,budget:model.menuBudget(.budget,reserve:5)).contains("大于5%"))
        check(readout(95.0.nextUp,5) == "周预算 0%")
        check(model.menuSummary(using:model.menuBudget(.budget,reserve:5)).hasPrefix("本周剩余 <5%"))
        check(model.menuAccessibility(.budget,budget:model.menuBudget(.budget,reserve:5)).contains("小于5%"))
        check(readout(0,0) == "周预算 100%")
        check(readout(0,100) == "周预算 0%")
        check(readout(18.23,5) == "周预算 76.77%")
        check(readout(18.23.nextUp,5) == "周预算 76.76%")
        check(readout(18.23,-1) == "余 81.8%")
        check(readout(101,1) == "额度")
        check(readout(.nan,1) == "额度")
        for r in 0...100 {
            let line = Double(100-r)
            check(readout(line,r) == "周预算 0%")
            check(model.menuBudget(.budget,reserve:r)?.balanceText == "\(r)%")
            if r > 0 { check(readout(line.nextUp,r) == "周预算 0%") }
            if r > 0 && r < 100 {
                check(model.menuBudget(.budget,reserve:r)?.balanceText == "<\(r)%")
                check(WeeklyBudget.Remainder(used:line.nextDown,reserve:r)?.balanceText == ">\(r)%")
            }
            if r < 100 { check(readout(line.nextDown,r) == "周预算 <0.01%") }
        }
        print("\(n) menu and viewport checks passed")
    }
}
