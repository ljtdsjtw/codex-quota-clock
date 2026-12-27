import SwiftUI
import WidgetKit

struct CreditEntry: TimelineEntry {
    let date: Date
    let grant: CreditGrant?
    var unreadable = false

    static func entries(ledger: CreditLedger, now: Date) -> [Self] {
        // A saved reading dated in the future must not become usable just because
        // a pre-rendered entry ages. Only the grant's own interval can be scheduled.
        var last: CreditGrant?
        var pending: [CreditGrant] = []
        for grant in ledger.grants {
            guard grant.start.timeIntervalSince1970.isFinite, grant.expiry.timeIntervalSince1970.isFinite,
                  grant.start < grant.expiry, !grant.amount.isNaN, grant.amount > 0 else {
                return [Self(date: now, grant: nil, unreadable: true)]
            }
            if grant.expiry <= now {
                if last.map({ grant.expiry > $0.expiry }) ?? true { last = grant }
            } else {
                pending.append(grant)
            }
        }
        pending.sort { $0.start < $1.start }
        var priorEnd = last?.expiry
        for grant in pending {
            if let priorEnd, grant.start < priorEnd {
                return [Self(date: now, grant: nil, unreadable: true)]
            }
            priorEnd = grant.expiry
        }
        func datesOnly(_ grant: CreditGrant) -> CreditGrant {
            var clean = grant
            clean.checked = nil
            clean.costs = nil
            return clean
        }
        guard !pending.isEmpty else { return [Self(date: now, grant: last.map(datesOnly))] }
        // Limit archived views even for imported ledgers with many future periods.
        var result: [Self] = []
        var cursor = now
        for grant in pending.prefix(12) {
            if cursor < grant.start {
                result.append(Self(date: cursor, grant: datesOnly(grant)))
            }
            let visible = grant.start > now ? datesOnly(grant) : ledger.scoped(grant).visible(at: now)
            result.append(Self(date: max(now, grant.start), grant: visible))
            cursor = grant.expiry
        }
        result.append(Self(date: cursor, grant: result.last?.grant.map(datesOnly)))
        return result
    }

    static func read(now: Date, load: () throws -> CreditLedger = CreditLedger.load) -> [Self] {
        do { return entries(ledger: try load(), now: now) }
        catch { return [Self(date: now, grant: nil, unreadable: true)] }
    }

    var reloadDate: Date {
        // App writes also request a reload. Recover if the host misses that request.
        let interval: TimeInterval = unreadable ? 900 : (grant?.active(at: date) == true ? 1800 : 3600)
        let regular = date.addingTimeInterval(interval)
        guard let grant, !unreadable, grant.expiry > date else { return regular }
        let boundary = date < grant.start ? grant.start : grant.expiry
        return min(regular, max(date.addingTimeInterval(300), boundary))
    }
}

private struct CreditProvider: TimelineProvider {
    func placeholder(in context: Context) -> CreditEntry {
        let now = Date()
        return CreditEntry(date: now, grant: CreditGrant(start: now.addingTimeInterval(-7 * 86400),
                           expiry: now.addingTimeInterval(21 * 86400), amount: 100,
                           checked: CreditReading(amount: 64, date: now)))
    }
    func getSnapshot(in context: Context, completion: @escaping (CreditEntry) -> Void) {
        let now = Date()
        if context.isPreview { completion(placeholder(in: context)); return }
        completion(CreditEntry.read(now: now)[0])
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CreditEntry>) -> Void) {
        let now = Date()
        let entries = CreditEntry.read(now: now)
        completion(Timeline(entries: entries, policy: .after(entries[0].reloadDate)))
    }
}

private enum GrantClock {
    private static func format(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = pattern
        return formatter
    }
    private static let full = format("yyyy/M/d HH:mm")
    private static let short = format("M/d HH:mm")
    private static let zone = format("O")

    static func stamp(_ date: Date, at now: Date, boundary: Bool = false) -> String {
        let calendar = Calendar.autoupdatingCurrent
        let formatter = calendar.isDate(date, equalTo: now, toGranularity: .year) ? short : full
        var stamp = formatter.string(from: date)
        let seconds = calendar.component(.second, from: date)
        if boundary && seconds > 0 { stamp += String(format: ":%02d", seconds) }
        if let day = calendar.dateInterval(of: .day, for: date), day.duration != 86400 {
            stamp += " " + zone.string(from: date)
        }
        return stamp
    }
}

struct GrantAmount {
    let display: String
    let speech: String
    init(_ amount: Decimal) {
        let exact = usd(amount)
        speech = exact.replacingOccurrences(of: "<", with: "小于").replacingOccurrences(of: "$", with: "") + " 美元"
        if exact.count <= 15 {
            display = exact
        } else {
            // Avoid a clipped monetary value or a floating-point conversion.
            let style = Decimal.FormatStyle(locale: Locale(identifier: "en_US_POSIX"))
                .notation(.scientific).precision(.significantDigits(4))
            display = "约 $" + amount.formatted(style)
        }
    }
}

struct GrantSummary {
    struct Balance {
        let name: String
        let amount: GrantAmount
        let time: String
        var spoken: String { name + " " + amount.speech + "，" + time }
        var shortName: String { name == "估算余额" ? "估算" : "核对" }
    }
    let main: Balance?
    let estimate: Balance?
    let issued: GrantAmount?
    let ratio: Double?
    let status: String
    let detail: String
    let expiry: String

    init(_ entry: CreditEntry) {
        let now = entry.date
        if !entry.unreadable, let grant = entry.grant, grant.active(at: now) {
            let value = grant.visible(at: now)
            issued = GrantAmount(value.amount)
            expiry = "到期 " + GrantClock.stamp(value.expiry, at: now, boundary: true)
            status = ""
            detail = "生效 " + GrantClock.stamp(value.start, at: now, boundary: true)
            let closeReadings = value.checked != nil && (value.costs?.date.timeIntervalSince(value.anchor) ?? 60) < 60
            if let balance = value.remaining, let time = value.balanceDate {
                main = Balance(name: value.checked == nil ? "估算余额" : "上次核对余额",
                               amount: GrantAmount(balance), time: GrantClock.stamp(time, at: now, boundary: closeReadings))
                let fraction = NSDecimalNumber(decimal: balance / value.amount).doubleValue
                ratio = fraction.isFinite ? min(1, max(0, fraction)) : nil
            } else {
                main = nil
                ratio = nil
            }
            if value.separateEstimate != nil, let amount = value.estimatedRemaining, let time = value.costs?.date {
                estimate = Balance(name: "估算余额", amount: GrantAmount(amount), time: GrantClock.stamp(time, at: now, boundary: closeReadings))
            } else {
                estimate = nil
            }
        } else {
            main = nil
            estimate = nil
            issued = nil
            ratio = nil
            expiry = ""
            if entry.unreadable {
                status = "暂时无法读取赠额"
                detail = "打开额度时钟查看"
            } else if let grant = entry.grant, now < grant.start {
                status = "尚未生效"
                detail = "生效 " + GrantClock.stamp(grant.start, at: now, boundary: true)
            } else if let grant = entry.grant {
                status = "上期赠额已到期"
                detail = GrantClock.stamp(grant.expiry, at: now, boundary: true)
            } else {
                status = "尚未登记赠额"
                detail = "打开额度时钟登记"
            }
        }
    }

    func spoken(medium: Bool) -> String {
        guard let issued else { return status + "，" + detail }
        var parts: [String] = []
        if let main {
            parts.append(main.spoken)
            if let ratio {
                let percent = pct(ratio).replacingOccurrences(of: "<", with: "小于")
                    .replacingOccurrences(of: ">", with: "大于")
                parts.append("占本期到账的 " + percent)
            }
            if let estimate { parts.append(estimate.spoken) }
            if medium { parts.append("到账 " + issued.speech) }
        } else {
            parts = ["到账 " + issued.speech, "余额待核对"]
            if medium { parts.append(detail) }
        }
        parts.append(expiry)
        return parts.joined(separator: "，")
    }
}

struct CreditTile: View {
    let entry: CreditEntry
    let medium: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.showsWidgetContainerBackground) private var background

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.08, green: 0.15, blue: 0.15) : .white
    }

    static func tint(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.48, green: 0.93, blue: 0.77) : Color(red: 0.01, green: 0.36, blue: 0.31)
    }

    var body: some View {
        GrantTileContent(summary: GrantSummary(entry), medium: medium, tint: Self.tint(scheme),
                         fullColor: mode == .fullColor && contrast == .standard && background)
    }
}

struct GrantTileContent: View {
    let summary: GrantSummary
    let medium: Bool
    let tint: Color
    let fullColor: Bool
    private var accent: Color { fullColor ? tint : .primary }
    private var muted: Color { fullColor ? .primary.opacity(0.8) : .primary }

    private func amount(_ amount: GrantAmount, size: CGFloat) -> some View {
        let fit = (medium ? 140.0 : 122.0) / (CGFloat(max(1, amount.display.count)) * 0.67)
        return Text(amount.display)
            .font(.system(size: min(size, fit), weight: .bold, design: .rounded))
            .foregroundStyle(accent).widgetAccentable()
            .minimumScaleFactor(0.78).layoutPriority(1)
    }

    private func balance(_ metric: GrantSummary.Balance, main: Bool) -> some View {
        VStack(alignment: .leading, spacing: medium ? 3 : 1) {
            if medium {
                Text(metric.name).fontWeight(.medium)
                amount(metric.amount, size: 25)
                Text(metric.time).foregroundStyle(muted)
            } else {
                HStack(spacing: 3) {
                    Text(main && summary.estimate == nil && metric.time.count <= 10 ? metric.name : metric.shortName)
                        .fontWeight(.medium).fixedSize()
                    Spacer(minLength: 0)
                    Text(metric.time).foregroundStyle(muted)
                }
                amount(metric.amount, size: summary.estimate == nil ? 22 : (main ? 20 : 17))
            }
        }
    }

    private func bar(_ ratio: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(accent.opacity(0.18))
                Capsule().fill(accent).frame(width: proxy.size.width * ratio)
            }.widgetAccentable()
        }.frame(height: 5)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: medium ? 4 : 2) {
            HStack(spacing: 3) {
                Image(systemName: "gift").foregroundStyle(accent).widgetAccentable()
                Text("OpenAI API 赠额").fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(medium ? "本机记录" : "本机").foregroundStyle(muted)
            }
            Spacer(minLength: 0)
            if let issued = summary.issued {
                if let main = summary.main {
                    if medium {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                balance(main, main: true)
                                if let ratio = summary.ratio { bar(ratio) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Divider().frame(height: 60)
                            VStack(alignment: .leading, spacing: 4) {
                                if let estimate = summary.estimate { balance(estimate, main: false) }
                                Text("到账 " + issued.display).foregroundStyle(muted)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        balance(main, main: true)
                        if let ratio = summary.ratio { bar(ratio) }
                        if let estimate = summary.estimate { balance(estimate, main: false) }
                    }
                } else {
                    Text("本期到账")
                    amount(issued, size: medium ? 26 : 21)
                    Text("余额待核对").foregroundStyle(muted)
                    if medium { Text(summary.detail) }
                }
                Spacer(minLength: 0)
                Text(summary.expiry)
            } else {
                Text(summary.status).font(.headline).lineLimit(2)
                Text(summary.detail)
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: medium ? 12 : 11)).monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .lineLimit(1).minimumScaleFactor(0.76)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("OpenAI API 赠额，本机记录")
        .accessibilityValue(summary.spoken(medium: medium))
    }
}

private struct APICreditFace: View {
    let entry: CreditEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        CreditTile(entry: entry, medium: family == .systemMedium)
            .containerBackground(for: .widget) { CreditTile.surface(scheme) }
            .widgetURL(Bundle.main.bundleIdentifier.flatMap { id in
                URL(string: String(id.dropLast(".widget".count)) + "://api-credits")
            })
    }
}

struct APICreditWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: apiCreditWidgetKind, provider: CreditProvider()) { APICreditFace(entry: $0) }
            .configurationDisplayName("OpenAI API 赠额")
            .description("查看本期美元赠额、核对或估算的余额和到期时间。")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}
