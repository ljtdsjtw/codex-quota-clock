import SwiftUI
import WidgetKit

struct QuotaEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetData?
    var onAC = false

    var status: WeekStatus {
        WeekStatus(week: snapshot?.week, synced: snapshot?.synced, at: date)
    }

    var message: String {
        if let snapshot, snapshot.synced > date { return "同步时间在未来" }
        return status.title
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry {
        let now = Date()
        return QuotaEntry(date: now, snapshot: WidgetData(
            week: QuotaWindow(usedPercent: 35, windowDurationMins: 10080,
                              resetsAt: now.addingTimeInterval(4 * 86400).timeIntervalSince1970),
            synced: now, monthly: Cost.defaultMonthly))
    }
    func getSnapshot(in context: Context, completion: @escaping (QuotaEntry) -> Void) {
        if context.isPreview { completion(placeholder(in: context)); return }
        let data = WidgetData.load()
        completion(QuotaEntry(date: Date(), snapshot: data, onAC: Power.onAC))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuotaEntry>) -> Void) {
        let data = WidgetData.load(), now = Date()
        let ac = Power.onAC
        let entries = Self.dates(for: data, now: now).map { QuotaEntry(date: $0, snapshot: data, onAC: ac) }
        completion(Timeline(entries: entries, policy: .after(Self.reloadDate(now: now, last: entries.last?.date ?? now))))
    }

    static func reloadDate(now: Date, last: Date) -> Date {
        let regular = now.addingTimeInterval(staleAfter)
        guard last > now else { return regular }
        // Ask for a new snapshot near reset without polling in a tight loop.
        return min(regular, max(last, now.addingTimeInterval(300)))
    }

    static func dates(for data: WidgetData?, now: Date) -> [Date] {
        guard let data, let reset = data.week?.resetsAt else { return [now] }
        let status = WeekStatus(week: data.week, synced: data.synced, at: now)
        guard status == .available || status == .outdated else { return [now] }
        let end = Date(timeIntervalSince1970: reset)
        // Both stamps include the calendar day. Midnight needs no reload.
        // Once stale, all values refer to the same recorded instant until reset.
        guard status == .available else { return [now, end] }
        let cutoff = min(end, data.synced.addingTimeInterval(staleAfter))
        var dates = [now]
        var tick = now.addingTimeInterval(300)
        while cutoff.timeIntervalSince(tick) >= 300 {
            dates.append(tick)
            tick = tick.addingTimeInterval(300)
        }
        dates.append(cutoff)
        if cutoff < end { dates.append(end) }
        return dates
    }
}

struct ClockFace: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    let entry: QuotaEntry

    var body: some View {
        QuotaTile(entry: entry, medium: family == .systemMedium)
            .containerBackground(for: .widget) { QuotaPalette(scheme: scheme).surface }
    }
}

struct QuotaReading {
    let pace: Pace
    let old: Bool
    let sync: String
    let reset: String
    let showSyncZone: Bool
    let spent: String?
    let timed: Double?
    let extra: (String, String)?

    init?(_ entry: QuotaEntry) {
        guard let data = entry.snapshot, let week = data.week, let end = week.resetsAt else { return nil }
        let status = entry.status
        guard status == .available || status == .outdated else { return nil }
        old = status == .outdated
        let reference = old ? data.synced : entry.date
        guard let p = week.progress(at: reference) else { return nil }
        pace = p
        let syncZone = Self.repeatedHourZone(data.synced)
        showSyncZone = !syncZone.isEmpty
        sync = ClockStamp.short(data.synced) + syncZone
        let resetDate = Date(timeIntervalSince1970: end)
        let resetZone = Self.repeatedHourZone(resetDate)
        let seconds = Calendar.current.component(.second, from: resetDate)
        let suffix = seconds > 0 && resetZone.isEmpty ? String(format: ":%02d", seconds) : resetZone
        reset = ClockStamp.short(resetDate) + suffix
        let clock = (0...1_000_000).contains(data.monthly) ? week.feeClock(monthly: data.monthly) : nil
        spent = clock.map { Cost.cny($0.total * p.used) }
        timed = clock?.value(at: reference)
        extra = clock.map { ("每周分摊", Cost.cny($0.total)) }
    }

    // During a fall-back both occurrences of a wall time need an offset.
    private static func repeatedHourZone(_ date: Date) -> String {
        let zone = TimeZone.autoupdatingCurrent
        guard let change = zone.nextDaylightSavingTimeTransition(after: date.addingTimeInterval(-86400)) else { return "" }
        let repeated = zone.secondsFromGMT(for: change.addingTimeInterval(-1)) - zone.secondsFromGMT(for: change)
        guard repeated > 0, (-Double(repeated)..<Double(repeated)).contains(date.timeIntervalSince(change)) else { return "" }
        let seconds = zone.secondsFromGMT(for: date)
        let hours = String(format: "%+03d", seconds / 3600)
        let minutes = abs(seconds) % 3600 / 60
        return " UTC" + hours + (minutes == 0 ? "" : String(format: ":%02d", minutes))
    }

    var label: String { old ? "上次剩余" : "本周剩余" }
    var timeLabel: String { (old ? "当时剩余时间 " : "时间剩余 ") + pct(pace.timeLeft) }

    func spoken(medium: Bool) -> String {
        var parts = ["同步于 " + sync, label + " " + pct(pace.quotaLeft),
                     timeLabel, reset + " 重置"]
        if old { parts.insert("待更新", at: 0) }
        if medium && !old { parts.append(pace.comparison) }
        if medium || !old {
            if let spent, let timed {
                parts += ["已用分摊 " + spent, "时间分摊 " + Cost.cny(timed)]
            } else {
                parts.append("月费无效")
            }
        }
        if medium, let extra { parts.append(extra.0 + " " + extra.1) }
        return parts.joined(separator: "，")
            .replacingOccurrences(of: "<", with: "小于")
            .replacingOccurrences(of: ">", with: "大于")
    }
}

struct QuotaTile: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.showsWidgetContainerBackground) private var background
    let entry: QuotaEntry
    let medium: Bool
    var body: some View {
        QuotaTileContent(entry: entry, medium: medium, colors: QuotaPalette(scheme: scheme),
                         nativeColors: Self.usePalette(mode, background: background, contrast: contrast))
    }

    static func usePalette(_ mode: WidgetRenderingMode, background: Bool, contrast: ColorSchemeContrast) -> Bool {
        mode == .fullColor && background && contrast == .standard
    }
}

private struct MarkerGap: Shape {
    let offset: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(CGRect(x: 0, y: 0, width: max(0, offset - 2), height: rect.height))
        path.addRect(CGRect(x: offset + 5, y: 0, width: max(0, rect.width - offset - 5), height: rect.height))
        return path
    }
}

struct QuotaTileContent: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entry: QuotaEntry
    let medium: Bool
    let colors: QuotaPalette
    let nativeColors: Bool
    private var accent: Color { nativeColors ? colors.accent : .primary }
    private var marker: Color { nativeColors ? colors.marker : .primary }
    private var secondary: Color { nativeColors ? .primary.opacity(0.8) : .primary }

    private func amount(_ caption: String, _ value: String) -> some View {
        HStack(spacing: 2) {
            Text(caption).foregroundStyle(secondary)
            Spacer(minLength: 0)
            Text(value).fontWeight(.medium).layoutPriority(1)
        }
    }

    // Knock out the sides of the marker so it stays distinct after system tinting.
    private func scale(_ p: Pace) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let offset = max(0, width - 3) * p.timeLeft
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Capsule().fill(accent.opacity(0.18)).frame(height: 6)
                    Capsule().fill(accent).frame(width: width * p.quotaLeft, height: 6)
                }
                .clipShape(MarkerGap(offset: offset))
                .widgetAccentable()
                Capsule().fill(marker).frame(width: 3, height: 14).offset(x: offset)
            }
        }.frame(height: 14)
    }

    @ViewBuilder private func summary(_ r: QuotaReading) -> some View {
        HStack(spacing: 2) {
            if medium || r.old || !r.showSyncZone {
                Text(medium || r.old ? "Codex 周额度" : "Codex").fontWeight(.semibold)
                Spacer(minLength: 0)
            }
            if r.old { Text("待更新").bold().foregroundStyle(marker).padding(.trailing, medium ? 4 : 0) }
            if medium || !r.old { Text(r.sync + " 同步").foregroundStyle(secondary) }
        }.font(.system(size: medium ? 12 : 11))
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(pct(r.pace.quotaLeft))
                .font(.system(size: medium ? 34 : 26, weight: .bold, design: .rounded))
                .foregroundStyle(accent).widgetAccentable()
                .minimumScaleFactor(0.72)
            Text(r.label).font(.system(size: medium ? 12 : 11)).fixedSize()
            Spacer(minLength: 0)
            if medium { Text(r.reset + " 重置") }
        }
        scale(r.pace)
        HStack(spacing: 5) {
            Capsule().fill(marker).frame(width: 3, height: 10)
            Text(r.timeLabel).foregroundStyle(marker)
            if medium && !r.old {
                Spacer(minLength: 2)
                Text(r.pace.comparison).fontWeight(.medium)
            }
        }
        if !medium { Text(r.reset + " 重置") }
        Spacer(minLength: 0)
        if !medium && r.old {
            Text(r.sync + " 同步").foregroundStyle(secondary)
        } else if let spent = r.spent, let timed = r.timed {
            let layout = medium ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 1))
            layout {
                amount("已用分摊", spent)
                amount("时间分摊", Cost.cny(timed))
                    .contentTransition(entry.onAC && !reduceMotion ? .numericText(value: timed) : .identity)
            }
        } else {
            Text("月费无效").foregroundStyle(secondary)
        }
        if medium, let extra = r.extra { amount(extra.0, extra.1) }
    }

    var body: some View {
        let reading = QuotaReading(entry)
        let action = "打开额度时钟刷新"
        VStack(alignment: .leading, spacing: medium ? 3 : 1) {
            if let reading {
                summary(reading)
            } else {
                Text("Codex 周额度").fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(entry.message).font(.headline).lineLimit(2)
                Text(action).foregroundStyle(secondary)
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 12)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.88)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Codex 周额度")
        .accessibilityValue(reading?.spoken(medium: medium) ?? (entry.message + "，" + action))
    }
}

struct QuotaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: widgetKind, provider: Provider()) { ClockFace(entry: $0) }
            .configurationDisplayName("Codex 周额度")
            .description("查看周额度、剩余时间、重置日期和订阅费分摊。")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#if !OFFLINE_PREVIEW
@main
struct QuotaWidgets: WidgetBundle {
    var body: some Widget {
        QuotaWidget()
        APICreditWidget()
    }
}
#endif
