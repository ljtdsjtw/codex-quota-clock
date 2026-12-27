import Foundation

struct QuotaWindow: Codable, Equatable {
    let usedPercent: Double
    let windowDurationMins: Int?
    let resetsAt: TimeInterval?

    func progress(at now: Date) -> Pace? {
        guard let minutes = windowDurationMins, minutes > 0,
              let reset = resetsAt, reset.isFinite, reset > now.timeIntervalSince1970,
              (0...100).contains(usedPercent) else { return nil }
        let duration = Double(minutes) * 60
        // Reset timestamps are Unix seconds. Reject millisecond stamps and
        // dates outside the window, allowing five minutes of clock skew.
        guard minutes < Int.max / 60, reset - now.timeIntervalSince1970 <= duration + 300 else { return nil }
        let remaining = min(duration, reset - now.timeIntervalSince1970)
        return Pace(duration: duration, remaining: remaining, used: usedPercent / 100)
    }
}

struct Pace {
    let duration: Double
    let remaining: Double
    let used: Double
    var elapsed: Double { 1 - remaining / duration }
    var quotaLeft: Double { 1 - used }
    var timeLeft: Double { remaining / duration }
    var reserve: Double { quotaLeft - timeLeft }
    var comparison: String {
        let points = (abs(reserve) * 1000).rounded() / 10
        if points == 0 { return "与均匀进度持平" }
        return "比均匀进度" + (reserve > 0 ? "多 " : "少 ") +
            points.formatted(.number.precision(.fractionLength(0...1))) + " 个百分点"
    }
    var timeEquivalent: Double { used * duration }
}

func durationText(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds < Double(Int.max) else { return "—" }
    if seconds <= 0 { return "0 分钟" }
    let minutes = max(0, Int((seconds / 60).rounded(.down)))
    if minutes < 1 { return "不足 1 分钟" }
    let hours = minutes / 60
    if hours >= 24 && hours % 24 == 0 { return "\(hours / 24) 天" }
    if hours >= 24 { return "\(hours / 24) 天 \(hours % 24) 小时" }
    if hours > 0 && minutes % 60 == 0 { return "\(hours) 小时" }
    return hours > 0 ? "\(hours) 小时 \(minutes % 60) 分" : "\(minutes) 分钟"
}
func refreshIntervalText(_ seconds: Int) -> String {
    seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分钟"
}

func pct(_ fraction: Double) -> String {
    guard fraction.isFinite else { return "—" }
    if fraction > 0 && fraction < 0.0005 { return "<0.1%" }
    if fraction < 1 && fraction >= 0.9995 { return ">99.9%" }
    return (fraction * 100).formatted(.number.precision(.fractionLength(0...1))) + "%"
}

let widgetKind = "CodexWeeklyQuota"

enum AmountField {
    case monthlyCNY, creditUSD

    func parse(_ text: String) -> Decimal? {
        // Validate the entire input first. Decimal(string:) also accepts
        // prefixes, and Double accepts exponent and hexadecimal notation.
        guard text.utf8.count <= 128 else { return nil }
        let posix = Locale(identifier: "en_US_POSIX")
        let symbols = self == .monthlyCNY ? ["人民币", "CNY", "RMB", "¥", "￥"] : ["US$", "USD", "$"]
        var value = text.folding(options: .widthInsensitive, locale: posix)
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased(with: posix)
        if let unit = symbols.first(where: { value.hasPrefix($0) }) {
            value = value.dropFirst(unit.count).trimmingCharacters(in: .whitespaces)
        }
        if self == .monthlyCNY && value.hasSuffix("元") {
            value = value.dropLast().trimmingCharacters(in: .whitespaces)
        }
        let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count) else { return nil }
        func digits(_ fragment: Substring) -> Bool {
            !fragment.isEmpty && fragment.utf8.allSatisfy { (48...57).contains($0) }
        }
        let groups = pieces[0].split(separator: ",", omittingEmptySubsequences: false)
        guard groups.allSatisfy(digits),
              groups.count == 1 || (groups[0].count <= 3 && groups[0].first != "0" &&
                                    groups.dropFirst().allSatisfy { $0.count == 3 }) else { return nil }
        let whole = groups.joined()
        guard whole.count <= 10 else { return nil }
        var numeric = whole
        if pieces.count == 2 {
            guard digits(pieces[1]), pieces[1].count <= (self == .monthlyCNY ? 2 : 6) else { return nil }
            numeric += "." + pieces[1]
        }
        guard let result = Decimal(string: numeric, locale: posix),
              self == .creditUSD || result <= 1_000_000 else { return nil }
        return result
    }

    static func monthly(_ text: String) -> Double? {
        // Conversion through decimal.doubleValue can land one ULP away
        // from the nearest Double. Convert the exact integer cents once.
        monthlyCNY.parse(text).map { Double(NSDecimalNumber(decimal: $0 * 100).int64Value) / 100 }
    }
}

enum Cost {
    static let defaultMonthly = 690.0
    static func weekly(_ monthly: Double) -> Double { monthly * 12 / 52 }
    static func cny(_ value: Double) -> String { String(format: "¥%.2f", value) }
    static func displayCNY(_ amount: Double) -> String { grouped(cny(amount)) }

    static func grouped(_ formatted: String) -> String {
        // Keep Cost's rounding, including carries into the next group.
        var text = formatted
        guard let dot = text.firstIndex(of: "."), text.first == "¥",
              text[..<dot].dropFirst().allSatisfy(\.isNumber) else { return text }
        var digits = text.distance(from: text.startIndex, to: dot) - 1
        while digits > 3 {
            digits -= 3
            text.insert(",", at: text.index(text.startIndex, offsetBy: digits + 1))
        }
        return text
    }
}

// Keep at most one before/after pair per window. A changed reset is
// evidence of a new boundary, not evidence of how much work was billed.
struct QuotaChange: Codable, Equatable {
    enum Kind: String, Codable {
        case renewed, moved, lower
        var title: String {
            switch self {
            case .renewed: return "周期更新"
            case .moved: return "重置时间变动"
            case .lower: return "累计读数回落"
            }
        }
    }

    struct Reading: Codable, Equatable {
        let date: Date
        let reset: Date
        let used: Double
        let fromGuard: Bool?
    }

    let minutes: Int
    let before: Reading
    let after: Reading
    let kind: Kind

    // The change log and notifications use the same boundary. A delayed
    // reset or a lower reading alone does not establish a new period.
    static func renewed(minutes: Int, previousReset: Date, at observed: Date, nextReset: Date) -> Bool {
        observed >= previousReset && nextReset.timeIntervalSince(previousReset) >= Double(minutes) * 60 - 300
    }

    static func record(previous: WidgetData?, current: WidgetData) -> [Self] {
        guard let previous, let owner = current.owner, !owner.isEmpty,
              previous.owner == owner, previous.planType == current.planType,
              current.synced > previous.synced else { return [] }

        func reading(_ data: WidgetData, _ length: Int) -> Reading? {
            let window = length == 10080 ? data.week : data.otherWindow
            guard let window, window.windowDurationMins == length, let reset = window.resetsAt,
                  window.progress(at: data.synced) != nil else { return nil }
            return Reading(date: data.synced, reset: Date(timeIntervalSince1970: reset),
                           used: window.usedPercent, fromGuard: data.fromGuard)
        }

        return [10080, 300].compactMap { minutes in
            guard let a = reading(previous, minutes), let b = reading(current, minutes) else { return nil }
            let span = Double(minutes) * 60
            guard b.date.timeIntervalSince(a.date) <= span else { return nil }
            let shift = b.reset.timeIntervalSince(a.reset)
            let kind: Kind
            if renewed(minutes: minutes, previousReset: a.reset, at: b.date, nextReset: b.reset) {
                kind = .renewed
            } else if abs(shift) >= 300 || b.date >= a.reset {
                kind = .moved
            } else if b.used < a.used {
                kind = .lower
            } else {
                // A small rolling correction may not silently carry a record into another window.
                return previous.changes?.first {
                    $0.minutes == minutes && $0.after.date <= a.date && $0.after.reset > b.date &&
                    abs(b.reset.timeIntervalSince($0.after.reset)) < 300
                }
            }
            return Self(minutes: minutes, before: a, after: b, kind: kind)
        }
    }
}

struct Observation: Codable, Equatable {
    let date: Date
    let fraction: Double
}

// Recent points travel with week.json, which is the atomic publication marker.
// The immutable base is replaced only when the suffix has filled.
struct HistoryPatch: Codable {
    static let limit = 96
    let alternate: Bool
    let baseCount: Int
    let head: Observation
    var suffix: [Observation] = []

    var file: String { alternate ? "history-next.json" : "history.json" }
}

// This optional field can be absent, explicitly zero, or malformed on an
// otherwise valid reading. Never use credits.count as an estimate.
struct SavedResets: Codable, Equatable {
    let availableCount: Int64?

    private enum CodingKeys: CodingKey { case availableCount }

    init(from decoder: Decoder) {
        if let fields = try? decoder.container(keyedBy: CodingKeys.self),
           let count = try? fields.decode(Int64.self, forKey: .availableCount), count >= 0 {
            availableCount = count
        } else {
            availableCount = nil
        }
    }
}

struct WidgetData: Codable {
    let week: QuotaWindow?
    let synced: Date
    var monthly: Double
    var planType: String? = nil
    var otherWindow: QuotaWindow? = nil
    var fromGuard: Bool? = nil
    var sampleInterval: Int? = nil
    // Same opaque account tag as history.json. Never persist an account ID.
    var owner: String? = nil
    var changes: [QuotaChange]? = nil
    var historyPatch: HistoryPatch? = nil
    // Opaque file revision for detecting a login switch after sampling.
    var loginMark: String? = nil

    var savedResets: SavedResets? = nil

    // Two missing stamps tell us nothing about account continuity.
    // A new foreground session waits for its first observed sample in that case.
    func canRestore(login: String?, opened: Date) -> Bool {
        login == loginMark && (login != nil || synced >= opened)
    }

    func isNewer(than current: Date?, at now: Date) -> Bool {
        guard synced <= now else { return false }
        guard let current, current <= now else { return true }
        return synced > current
    }

    #if OFFLINE_PREVIEW
    static var fixtureRoot: URL?
    #endif

    static func sharedFile(_ name: String, create: Bool = true) throws -> URL {
        #if OFFLINE_PREVIEW
        guard let root = fixtureRoot else { throw CocoaError(.fileNoSuchFile) }
        return root.appendingPathComponent(name)
        #elseif LOCAL_BUILD
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: create)
        let root = support.appendingPathComponent("CodexQuotaClock-Local", isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        return root.appendingPathComponent(name)
        #else
        guard let group = Bundle.main.object(forInfoDictionaryKey: "QuotaGroup") as? String,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { throw CocoaError(.fileNoSuchFile) }
        return container.appendingPathComponent(name)
        #endif
    }
    func save() throws {
        try JSONEncoder().encode(self).write(to: Self.sharedFile("week.json"), options: .atomic)
    }
    static func load() -> WidgetData? {
        try? JSONDecoder().decode(Self.self, from: Data(contentsOf: sharedFile("week.json")))
    }
}

let staleAfter: TimeInterval = 30 * 60

enum WeekStatus: Equatable {
    case available, outdated, expired, missing, invalid, empty

    init(week: QuotaWindow?, synced: Date?, at date: Date) {
        guard let synced else { self = .empty; return }
        guard let week else { self = .missing; return }
        guard week.windowDurationMins == 10080, let reset = week.resetsAt,
              reset.isFinite, synced <= date, (0...100).contains(week.usedPercent)
        else { self = .invalid; return }
        if reset <= date.timeIntervalSince1970 { self = .expired; return }
        guard week.progress(at: synced) != nil else { self = .invalid; return }
        self = date.timeIntervalSince(synced) >= staleAfter ? .outdated : .available
    }

    var title: String {
        switch self {
        case .available: return "本周剩余"
        case .outdated: return "上次剩余"
        case .expired: return "等待新周期读数"
        case .missing: return "账户未返回周额度"
        case .invalid: return "周额度数据不完整"
        case .empty: return "尚未同步周额度"
        }
    }
}

enum ClockStamp {
    private static func formatter(_ pattern: String) -> DateFormatter {
        let result = DateFormatter()
        result.locale = Locale(identifier: "zh_CN")
        result.calendar = Calendar(identifier: .gregorian)
        result.timeZone = .autoupdatingCurrent
        result.dateFormat = pattern
        return result
    }

    private static let hhmm = formatter("HH:mm")
    private static let hhmmss = formatter("HH:mm:ss")
    static func seconds(_ date: Date) -> String { hhmmss.string(from: date) }
    private static let dayTime = formatter("M/d HH:mm")
    private static let dayName = formatter("M/d EEE")
    private static let detailed = formatter("M 月 d 日 HH:mm")

    static func time(_ date: Date) -> String { hhmm.string(from: date) }
    static func short(_ date: Date) -> String { dayTime.string(from: date) }
    static func day(_ date: Date) -> String { dayName.string(from: date) }
    static func long(_ date: Date) -> String { detailed.string(from: date) }
}

func syncStamp(_ date: Date, at now: Date) -> String {
    Calendar.current.isDate(date, inSameDayAs: now) ? ClockStamp.time(date) : ClockStamp.short(date)
}
