import SwiftUI

// Plan in hundredths of a percentage point of the entire weekly allowance.
// Floor the cumulative allocation, not each day separately. A displayed plan
// never spends the reserve, and all days add up to the displayed whole.
struct WeeklyBudget {
    struct Day: Identifiable {
        let start: Date
        let end: Date
        let units: Int
        var id: Date { start }
        var seconds: TimeInterval { end.timeIntervalSince(start) }
    }

    // Shared by the popover and menu bar. The menu bar only needs the
    // remainder, without enumerating calendar days for every clock tick.
    struct Remainder {
        let available: Double
        let units: Int
        let reserve: Int
        private let used: Double
        init?(used: Double, reserve: Int) {
            guard (0...100).contains(used), (0...100).contains(reserve) else { return nil }
            self.reserve = reserve
            self.used = used
            available = max(0, Double(100 - reserve) - used)
            // Compare the candidate hundredth in the same representation as
            // the service reading. Multiplication alone can put 0.29 below 29.
            let lower = Int(used * 100)
            let spent = lower + (Double(lower) / 100 < used ? 1 : 0)
            units = max(0, 10000 - reserve * 100 - spent)
        }
        var text: String { available > 0 && units == 0 ? "<0.01%" : WeeklyBudget.label(units) }

        // A small but positive budget should never appear next to a balance
        // rounded to the reserve itself. Compare in the original source units.
        var balanceText: String {
            let balance = pct(1 - used / 100)
            if balance == "100%", used > 0 { return ">99.9%" }
            guard balance == "\(reserve)%" else { return balance }
            let line = Double(100 - reserve)
            if used < line { return ">" + balance }
            if used > line { return "<" + balance }
            return balance
        }
    }

    private let remainder: Remainder
    var available: Double { remainder.available }
    var units: Int { remainder.units }
    let days: [Day]
    let firstHour: Double
    let reset: Date

    init?(week: QuotaWindow, now: Date, reserve: Int, calendar: Calendar = .current) {
        guard week.windowDurationMins == 10080, week.progress(at: now) != nil,
              let deadline = week.resetsAt,
              let remainder = Remainder(used:week.usedPercent, reserve:reserve) else { return nil }
        let reset = Date(timeIntervalSince1970: deadline)
        let seconds = reset.timeIntervalSince(now)
        guard seconds.isFinite, seconds > 0 else { return nil }
        let count = remainder.units
        var cursor = now
        var rows = [Day]()
        var allocated = 0
        while cursor < reset {
            guard rows.count < 10, let today = calendar.dateInterval(of: .day, for: cursor) else { return nil }
            let next = min(today.end, reset)
            guard next > cursor else { return nil }
            let elapsed = next.timeIntervalSince(now)
            let upto = next == reset ? count : min(count, Int(Double(count) * elapsed / seconds))
            rows.append(Day(start: cursor, end: next, units: upto - allocated))
            allocated = upto
            cursor = next
        }
        self.reset = reset
        self.remainder = remainder
        days = rows
        firstHour = remainder.available * min(3600, seconds) / seconds
    }

    var totalText: String { remainder.text }

    var hourText: String? {
        guard units > 0, let first = days.first, reset.timeIntervalSince(first.start) > 3600 else { return nil }
        // The estimate cannot exceed its enclosing displayed budget.
        let cap = first.seconds >= 3600 ? first.units : units
        let amount = min(cap, Int((firstHour * 100).rounded()))
        if amount == 0 || firstHour < 0.01 { return "<0.01%" }
        return Self.label(amount)
    }

    static func label(_ value: Int) -> String {
        (Double(value) / 100).formatted(.number.precision(.fractionLength(0...2))) + "%"
    }
}

// Compare actual endpoints. A range only describes constant consumption between
// rounded observations. This is display-only and never schedules a stop.
struct ReserveTiming {
    struct Sample {
        let start: Date
        let seconds: TimeInterval
        let spent: Double

        var paceLabel: String {
            let minutes = Int((seconds / 60).rounded())
            let amount = spent.formatted(.number.precision(.fractionLength(0...2)))
            return "近 \(minutes) 分钟用 \(amount)%"
        }
    }
    let recent: Sample
    let hour: Sample
    let synced: Date
    let minutes: ClosedRange<Int>?

    init?(history: WeekHistory, week: QuotaWindow, updated: Date, now: Date, reserve: Int, interval: Int) {
        guard (0...100).contains(reserve), week.windowDurationMins == 10080,
              let owner = history.owner, !owner.isEmpty,
              let reset = week.resetsAt, history.reset == reset,
              let latest = history.points.last, latest.date == updated,
              latest.fraction == week.usedPercent / 100,
              week.progress(at: updated) != nil, week.progress(at: now) != nil else { return nil }
        let age = now.timeIntervalSince(updated)
        let margin = Double(100 - reserve) - week.usedPercent
        guard (0...min(330, max(90, Double(interval) + 30))).contains(age),
              margin > 1, history.points.count >= 10 else { return nil }

        var quarter: Sample?, half: Sample?, full: Sample?
        var newer = latest, maxJump = 0.0, recentJump = 0.0
        var lastChange: Date?
        var integral = week.usedPercent == week.usedPercent.rounded()
        func closer(_ value: Sample, than other: Sample?, to target: Double) -> Bool {
            let gap = abs(value.seconds - target)
            return gap <= 180 && gap < (other.map { abs($0.seconds - target) } ?? .infinity)
        }
        for point in history.points.dropLast().reversed() {
            let offset = updated.timeIntervalSince(point.date)
            if offset > 3780 { break }
            guard (0...1).contains(point.fraction), point.fraction <= newer.fraction,
                  point.date.timeIntervalSince1970 >= reset - 604800,
                  point.date < newer.date, newer.date.timeIntervalSince(point.date) <= 390 else { return nil }
            if newer.fraction > point.fraction {
                if lastChange == nil { lastChange = newer.date }
                maxJump = max(maxJump, 100 * (newer.fraction - point.fraction))
            }
            let amount = 100 * point.fraction
            integral = integral && abs(amount - amount.rounded()) < 1e-8
            let sample = Sample(start:point.date, seconds:offset, spent:week.usedPercent - amount)
            if closer(sample, than:quarter, to:900) { quarter = sample }
            if closer(sample, than:half, to:1800) { half = sample; recentJump = maxJump }
            if closer(sample, than:full, to:3600) { full = sample }
            newer = point
            if offset >= 3600 { break }
        }
        guard let lastChange, now.timeIntervalSince(lastChange) < 900,
              let quarter, quarter.spent > 0, let half, let full, full.spent >= 3 - 1e-8 else { return nil }
        self.recent = half
        self.hour = full
        synced = updated
        minutes = integral ? Self.range(margin:margin, full:full, half:half, quarter:quarter,
                                        jump:recentJump.rounded(), age:age, untilReset:reset - now.timeIntervalSince1970) : nil
    }

    private static func range(margin: Double, full: Sample, half: Sample, quarter: Sample,
                              jump: Double, age: Double, untilReset: Double) -> ClosedRange<Int>? {
        let total = full.spent.rounded(), recent = half.spent.rounded()
        let prior = total - recent, end = quarter.spent.rounded(), before = recent - end
        guard total >= 5, min(prior, recent) >= 2, abs(prior - recent) <= 1,
              min(before, end) >= 1, abs(before - end) <= 1,
              jump < 2 || 2 * jump < recent else { return nil }
        // Each endpoint is rounded to a whole percentage point. The first
        // reading at the reserve appears half a point before the exact line.
        let low = full.seconds * (margin - 1) / (total + 1) - age
        let high = full.seconds * margin / (total - 1) - age
        guard low >= 300, high <= 2 * low, high <= 10800 else { return nil }
        let lower = Int(floor(low / 300)) * 5, upper = Int(ceil(high / 300)) * 5
        guard Double(upper * 60) < untilReset else { return nil }
        return lower...upper
    }
}

// Both the allocation boundaries and every visible timestamp use the view's zone.
struct BudgetClock {
    let calendar: Calendar
    let now: Date

    init(now: Date, zone: TimeZone) {
        self.now = now
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        self.calendar = calendar
    }

    func dayName(_ date: Date) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "今天余下" }
        let day = calendar.dateComponents([.month, .day, .weekday], from: date)
        let weekday = ["日", "一", "二", "三", "四", "五", "六"][day.weekday! - 1]
        return "\(day.month!)/\(day.day!) 周" + weekday
    }

    func stamp(_ date: Date, seconds: Bool = false) -> String {
        let local = calendar.dateComponents([.month, .day, .hour, .minute, .second], from: date)
        var text = calendar.isDate(date, inSameDayAs: now) ? "" : "\(local.month!)/\(local.day!) "
        text += String(format: "%02d:%02d", local.hour!, local.minute!)
        if seconds { text += String(format: ":%02d", local.second!) }
        // Both occurrences of a repeated local time need an unambiguous offset.
        if let day = calendar.dateInterval(of: .day, for: date), day.duration > 86400 {
            let offset = calendar.timeZone.secondsFromGMT(for: date)
            text += (offset < 0 ? " GMT−" : " GMT+") + String(abs(offset) / 3600)
            if abs(offset) % 3600 != 0 { text += String(format: ":%02d", abs(offset) / 60 % 60) }
        }
        return text
    }
}

struct BudgetPopover: View {
    @ObservedObject var model: Model
    @Binding var reserve: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.timeZone) private var timeZone
    @Environment(\.isEnabled) private var enabled
    private var palette: QuotaPalette { QuotaPalette(scheme: scheme) }

    static func step(_ binding: Binding<Int>, up: Bool, enabled: Bool) -> KeyPress.Result {
        guard enabled else { return .ignored }
        let value = binding.wrappedValue
        let current = min(100, max(0, value))
        let next = up ? min(100, current + 1) : max(0, current - 1)
        if value != next { binding.wrappedValue = next }
        return .handled
    }

    private func timing(_ rates: ReserveTiming, clock: BudgetClock) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let span = rates.minutes {
                HStack {
                    Text(reserve == 0 ? "按近 1 小时均速用完" : "按近 1 小时均速降到 \(reserve)%")
                    Spacer(minLength: 6)
                    Text("约 \(span.lowerBound)–\(span.upperBound) 分钟")
                        .fontWeight(.semibold).foregroundStyle(palette.accent)
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 5) {
                ForEach([rates.recent, rates.hour], id: \.start) { row in
                    Text(row.paceLabel)
                        .help(clock.stamp(row.start,seconds:true) + " 至 " + clock.stamp(rates.synced,seconds:true))
                    if row.start == rates.recent.start { Spacer(minLength: 0) }
                }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func distribution(_ plan: WeeklyBudget, clock: BudgetClock) -> some View {
        let largest = max(1, plan.days.map(\.units).max() ?? 1)
        let single = plan.days.count == 1
        let reset = clock.stamp(plan.reset, seconds: plan.reset.timeIntervalSince(clock.now) < 60)
        let title = single && plan.available > 0 ? "今天余下" : "本周可分配"
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title)
            Text(plan.totalText)
                .font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(palette.accent)
            Spacer(minLength: 0)
            Text(reset + " 重置").font(.callout).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .ignore).accessibilityLabel(title + "，" +
            plan.totalText.replacingOccurrences(of: "<", with: "小于") + "，" + reset + " 重置")
        if plan.units > 0 {
            if !single {
                ForEach(plan.days) { day in
                    let today = day.start == clock.now
                    let label = clock.dayName(day.start)
                    let timeSpan = clock.stamp(day.start, seconds: day.seconds < 60) + " 至 " +
                        clock.stamp(day.end, seconds: day.seconds < 60)
                    HStack(spacing: 10) {
                        Text(label).frame(width: 79, alignment: .leading)
                        GeometryReader { proxy in
                            Capsule().fill(palette.accent.opacity(0.12))
                            Capsule().fill(palette.accent.opacity(today ? 1 : 0.76))
                                .frame(width: proxy.size.width * CGFloat(day.units) / CGFloat(largest))
                        }.frame(height: 7)
                        Text(WeeklyBudget.label(day.units)).frame(width: 62, alignment: .trailing)
                    }
                    .font(.callout.weight(today ? .semibold : .regular))
                    .foregroundStyle(today ? palette.accent : Color.primary)
                    .help(timeSpan)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label + "，" + timeSpan + "，周额度 " + WeeklyBudget.label(day.units))
                }
            }
            if let first = plan.hourText, !single || first != plan.totalText {
                let crossesDay = (plan.days.first?.seconds ?? 0) < 3600
                let caption = "按时间均分，未来一小时" + (first.hasPrefix("<") ? " " : "约 ") +
                    first + (crossesDay ? "（跨日）" : "")
                Text(caption)
                    .accessibilityLabel(caption.replacingOccurrences(of: "<", with: "小于"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if plan.available == 0 {
            let used = model.snapshot?.week?.usedPercent ?? 100
            Text(used == 100 ? "周额度已用完" : used > Double(100 - reserve) ? "周余额低于预留线" : "周余额已到预留线")
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        let clock = BudgetClock(now: model.now, zone: timeZone)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("周额度预算").font(.headline)
                Spacer()
                if let updated = model.updated {
                    Text(clock.stamp(updated) + " 同步").font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("重置时预留")
                Slider(value: Binding(get: { Double(reserve) }, set: { reserve = Int($0.rounded()) }),
                       in: 0...100)
                    .tint(palette.accent).controlSize(.small).accessibilityLabel("预留周额度")
                    .accessibilityValue("\(reserve)%")
                    .onKeyPress(.leftArrow) { Self.step($reserve, up: false, enabled: enabled) }
                    .onKeyPress(.rightArrow) { Self.step($reserve, up: true, enabled: enabled) }
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: _ = Self.step($reserve, up: true, enabled: enabled)
                        case .decrement: _ = Self.step($reserve, up: false, enabled: enabled)
                        @unknown default: break
                        }
                    }
                Text("\(reserve)%").frame(width: 43, alignment: .trailing).accessibilityHidden(true)
                Stepper("预留百分比", value: $reserve, in: 0...100).labelsHidden()
                    .accessibilityValue("\(reserve)%")
            }
            Divider()
            if !model.stale, model.status == .available, let week = model.snapshot?.week,
               let plan = WeeklyBudget(week: week, now: model.now, reserve: reserve, calendar: clock.calendar) {
                distribution(plan, clock: clock)
                if let updated = model.updated, model.shortPace?.quotaLeft != 0,
                   model.snapshot?.accountId == nil || WeekHistory.key(model.snapshot?.accountId) == model.history.owner,
                   let rates = ReserveTiming(history:model.history, week:week, updated:updated,
                                              now:model.now, reserve:reserve, interval:model.settings.interval) {
                    Divider()
                    timing(rates, clock:clock)
                }
            } else {
                HStack {
                    Text(model.status == .expired ? "等待新周期读数" : "等待最新读数").foregroundStyle(.secondary)
                    Spacer()
                    Button(model.fetching ? "同步中…" : "刷新") { model.refresh() }
                        .disabled(model.fetching || model.applying)
                }
            }
        }
        .monospacedDigit().padding(18).frame(width: 350)
        .background(palette.surface)
    }
}
