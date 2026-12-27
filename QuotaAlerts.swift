import Foundation
import Combine
#if !OFFLINE_PREVIEW
import UserNotifications
#endif

// Settings are local to this app. The sampler and the guard have no alert
// settings and never request notification permission.
struct QuotaAlertRules: Equatable, Codable {
    static let levels = [0, 5, 10, 15, 20, 25, 30, 50]
    var week: Int?
    var short: Int?
    struct Windows: Equatable, Codable {
        var week = false
        var short = false
        static let both = Self(week: true, short: true)
        func contains(_ minutes: Int) -> Bool {
            (minutes == 10080 && week) || (minutes == 300 && short)
        }
        func adds(to current: Self) -> Bool {
            (week && !current.week) || (short && !current.short)
        }
    }

    var recovery = Windows()
    var renewal = Windows()
    var enabled: Bool { week != nil || short != nil || recovery != Windows() || renewal != Windows() }
    var valid: Bool { [week,short].compactMap { $0 }.allSatisfy(Self.levels.contains) }
    func level(for minutes: Int) -> Int? { minutes == 10080 ? week : short }
}

// Versions 1.27–1.28 stored one recovery flag. Read it without writing
// defaults or requesting access. Older clients can still read both levels.
extension QuotaAlertRules {
    private enum Keys: String, CodingKey { case week, short, recovery, recoveredWindows, renewedWindows }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        week = try values.decodeIfPresent(Int.self, forKey: .week)
        short = try values.decodeIfPresent(Int.self, forKey: .short)
        if values.contains(.recoveredWindows) || values.contains(.renewedWindows) {
            recovery = try values.decode(Windows.self, forKey: .recoveredWindows)
            renewal = try values.decode(Windows.self, forKey: .renewedWindows)
        } else {
            recovery = try values.decode(Bool.self, forKey: .recovery) ? .both : Windows()
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Keys.self)
        try values.encodeIfPresent(week, forKey: .week)
        try values.encodeIfPresent(short, forKey: .short)
        try values.encode(recovery == .both, forKey: .recovery)
        try values.encode(recovery, forKey: .recoveredWindows)
        try values.encode(renewal, forKey: .renewedWindows)
    }
}

struct QuotaAlert: Equatable {
    enum Kind { case low, recovered, renewed }
    let minutes: Int
    let kind: Kind
    let used: Double
    let reset: Date

    var headline: String {
        let label = minutes == 300 ? "5 小时额度" : "周额度"
        let left = pct((100 - used) / 100)
        switch kind {
        case .low: return label + (used == 100 ? "已用尽" : "剩余 " + left)
        case .recovered: return label + "已恢复，剩余 " + left
        case .renewed: return label + "已重置，剩余 " + left
        }
    }

    struct Message: Equatable {
        let title: String
        let body: String
        init?(_ events: [QuotaAlert]) {
            guard let first = events.first else { return nil }
            title = first.headline
            body = events.dropFirst().first?.headline ?? ("重置时间 " + ClockStamp.short(first.reset))
        }
    }
}

// Run only on accepted observations, never on view redraws, errors or a
// countdown reaching zero. Keep a separate baseline for each duration.
struct QuotaAlertTracker {
    private struct Scope: Equatable {
        let owner: String
        let plan: String?
    }
    private struct Sample {
        var date: Date
        var used: Double
        var reset: Date
        var lowSent: Bool
    }
    private var scope: Scope?
    private var last: Date?
    private var previous: [Int: Sample] = [:]

    mutating func changed(from: QuotaAlertRules, to: QuotaAlertRules) {
        for minutes in [10080,300] where from.level(for:minutes) != to.level(for:minutes) {
            previous[minutes]?.lowSent = false
        }
    }

    mutating func observe(owner: String?, plan: String?, windows: [QuotaWindow],
                          at date: Date, now: Date, rules: QuotaAlertRules) -> [QuotaAlert] {
        let age = now.timeIntervalSince(date)
        // A delayed delivery of a background cache file must not look like a live refill.
        guard (0...300).contains(age) else { return [] }
        if let last, date <= last {
            guard last > now else { return [] }
            self = Self()
        }
        last = date
        guard let owner, !owner.isEmpty else { scope = nil; previous.removeAll(); return [] }
        let current = Scope(owner:owner,plan:plan)
        if scope != current { previous.removeAll(); scope = current }

        var events: [QuotaAlert] = []
        for minutes in [10080,300] {
            let candidates = windows.filter { $0.windowDurationMins == minutes }
            guard candidates.count == 1, let window = candidates.first,
                  let seconds = window.resetsAt, window.progress(at:date) != nil,
                  window.progress(at:now) != nil else { continue }
            let used = window.usedPercent
            let reset = Date(timeIntervalSince1970:seconds)
            var sample = Sample(date:date,used:used,reset:reset,lowSent:false)
            defer { previous[minutes] = sample }
            guard let old = previous[minutes],
                  date.timeIntervalSince(old.date) <= Double(minutes * 60) else { continue }

            let recovered = old.used == 100 && used < 100
            // A moved reset timestamp or small usage correction cannot rearm
            // a warning on its own. A confirmed refill can happen early.
            sample.lowSent = old.lowSent && date < old.reset && !recovered && used != 0
            // One event per window. A low balance or restored access is
            // more actionable than a simultaneous period change.
            if let threshold = rules.level(for:minutes), !sample.lowSent,
               old.used < 100 - Double(threshold), used >= 100 - Double(threshold) {
                sample.lowSent = true
                events.append(QuotaAlert(minutes:minutes,kind:.low,used:used,reset:reset))
            } else if recovered && rules.recovery.contains(minutes) {
                events.append(QuotaAlert(minutes:minutes,kind:.recovered,used:used,reset:reset))
            } else if rules.renewal.contains(minutes),
                      QuotaChange.renewed(minutes: minutes, previousReset: old.reset, at: date, nextReset: reset) {
                events.append(QuotaAlert(minutes:minutes,kind:.renewed,used:used,reset:reset))
            }
        }
        return events
    }
}

enum QuotaAlertAccess: Equatable { case unknown, allowed, denied, unavailable }

// Completion handlers run on the main queue. The offline build excludes the
// native adapter entirely, including during UI tests.
struct QuotaAlertIO {
    let load: () -> QuotaAlertRules
    let save: (QuotaAlertRules) -> Void
    let access: (_ request: Bool, _ done: @escaping (QuotaAlertAccess) -> Void) -> Void
    let deliver: (QuotaAlert.Message, @escaping (Bool) -> Void) -> Void

    static func live() -> Self {
        #if OFFLINE_PREVIEW
        return Self(load:{ .init() }, save:{ _ in preconditionFailure() },
                    access:{ _,_ in preconditionFailure() }, deliver:{ _,_ in preconditionFailure() })
        #else
        let key = "quotaNotificationRules.v1"
        let native = LocalQuotaNotifications()
        return Self(load:{
            guard let data = UserDefaults.standard.data(forKey:key),
                  let value = try? JSONDecoder().decode(QuotaAlertRules.self, from:data),
                  value.valid else { return .init() }
            return value
        },save:{ rules in
            if rules.enabled {
                if let data = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(data,forKey:key) }
            } else { UserDefaults.standard.removeObject(forKey:key) }
        },access:native.check,deliver:native.send)
        #endif
    }
}

final class QuotaAlerts: ObservableObject {
    @Published private(set) var rules: QuotaAlertRules
    @Published private(set) var access: QuotaAlertAccess = .unknown
    @Published private(set) var pending = false
    @Published private(set) var failed = false
    private let io: QuotaAlertIO
    private var tracker = QuotaAlertTracker()
    private var revision = 0
    private var delivery = 0

    init(io: QuotaAlertIO = .live()) {
        self.io = io
        let loaded = io.load()
        rules = loaded.valid ? loaded : .init()
    }

    func refreshAccess() {
        guard rules.enabled || access == .denied || access == .unavailable else { return }
        checkAccess(request:false)
    }

    func retryAccess() {
        failed = false
        checkAccess(request:rules.enabled)
    }

    private func checkAccess(request: Bool) {
        guard !pending else { return }
        revision += 1
        let ticket = revision
        pending = request
        io.access(request) { [weak self] status in
            guard let self, ticket == revision else { return }
            access = status
            pending = false
        }
    }

    func set(_ next: QuotaAlertRules) {
        guard !pending, next.valid, next != rules else { return }
        revision += 1
        let ticket = revision
        failed = false
        let turningOn = (next.week != nil && next.week != rules.week)
            || (next.short != nil && next.short != rules.short)
            || next.recovery.adds(to: rules.recovery) || next.renewal.adds(to: rules.renewal)
        if !turningOn { save(next); return }
        pending = true
        io.access(true) { [weak self] result in
            guard let self, ticket == revision else { return }
            access = result
            pending = false
            if result == .allowed { save(next) }
        }
    }

    private func save(_ next: QuotaAlertRules) {
        tracker.changed(from:rules,to:next)
        rules = next
        io.save(next)
        if !next.enabled { access = .unknown }
    }

    func clearAccount() {
        tracker = QuotaAlertTracker()
        delivery += 1
        failed = false
    }

    func accept(owner: String?, plan: String?, windows: [QuotaWindow], at date: Date, now: Date) {
        let events = tracker.observe(owner:owner,plan:plan,windows:windows,at:date,now:now,rules:rules)
        guard rules.enabled, access == .allowed, let message = QuotaAlert.Message(events) else { return }
        delivery += 1
        let ticket = delivery
        io.deliver(message) { [weak self] ok in
            guard let self, ticket == delivery, rules.enabled else { return }
            failed = !ok
            if !ok { refreshAccess() }
        }
    }
}

#if !OFFLINE_PREVIEW
private final class LocalQuotaNotifications: NSObject, UNUserNotificationCenterDelegate {
    func check(_ request: Bool, _ done: @escaping (QuotaAlertAccess) -> Void) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        func finish(_ status: QuotaAlertAccess) { DispatchQueue.main.async { done(status) } }
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined where request:
                center.requestAuthorization(options:[.alert]) { ok,error in
                    finish(error != nil ? .unavailable : (ok ? .allowed : .denied))
                }
            case .notDetermined: finish(.unknown)
            case .authorized, .provisional: finish(.allowed)
            case .denied: finish(.denied)
            @unknown default: finish(.unavailable)
            }
        }
    }

    func send(_ message: QuotaAlert.Message, _ done: @escaping (Bool) -> Void) {
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        let request = UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil)
        UNUserNotificationCenter.current().add(request) { error in
            DispatchQueue.main.async { done(error == nil) }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner,.list])
    }
}
#endif
