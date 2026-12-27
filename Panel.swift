import SwiftUI
import IOKit.ps
import Combine
import WidgetKit

private final class SampleEpoch {
    private let lock = NSLock()
    private var active = true
    var isCurrent: Bool { lock.withLock { active } }
    func cancel() { lock.withLock { active = false } }
}

final class Model: ObservableObject {
    @Published var snapshot: Snapshot?
    @Published var updated: Date?
    @Published var fetching = false
    @Published var problem: String?
    @Published var now = Date()
    @Published var sharingProblem: String?
    @Published var history = WeekHistory()
    @Published var changes = [QuotaChange]()
    @Published var onAC = Power.onAC
    @Published private(set) var settings = GuardSettings()
    @Published private(set) var serviceLoaded = false
    @Published private(set) var legacyService = false
    @Published private(set) var report: GuardReport?
    @Published private(set) var applying = false
    @Published var settingsProblem: SettingsFailure?
    @Published private(set) var serviceProblem: String?
    let tokenStore = TokenHistoryStore()
    lazy var readingExport = ReadingExport(destination:ReadingDestination(stamp:source.login,verifyAccount:source.verifyAccount),
                                           loginMark:{ [weak self] in self?.snapshot?.loginMark }) {
        [weak self] date in self?.exportableWeek(at:date)
    }
    private let source: ClockServices
    private let opened = Date()
    private var wakeObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private var lastAttempt: Date?
    private var retry = ForegroundRetry()
    private var lastFailure: ReadFailure?
    var issueBadge: String? {
        guard let lastFailure, lastFailure.temporary, visibleWeek != nil,
              !fetching, problem == lastFailure.errorDescription else { return nil }
        return lastFailure.errorDescription
    }
    @Published private(set) var retryAt: Date?
    private var reconcilingResume = false
    private var wakePending = false
    private var readingAfterWake = false

    let alerts: QuotaAlerts
    init(source: ClockServices = .live(), alerts: QuotaAlerts = QuotaAlerts()) {
        self.source = source
        self.alerts = alerts
    }
    private let reads = DispatchQueue(label: "quota.sync", qos: .utility)
    private var powerSource: CFRunLoopSource?
    private var timer: Timer?
    private var pollTimer: Timer?
    private var observer: NSObjectProtocol?
    private let files = DispatchQueue(label: "quota.storage", qos: .utility)
    private let services = DispatchQueue(label: "quota.service", qos: .utility)
    private let archive = QuotaArchive()
    private var generation = SampleEpoch()
    private var background = BackgroundSync()
    private var lastServiceCheck = Date.distantPast
    var status: WeekStatus { WeekStatus(week: snapshot?.week, synced: updated, at: now) }
    var stale: Bool {
        if problem != nil { return true }
        guard let updated else { return false }
        let age = now.timeIntervalSince(updated)
        return age >= staleAfter || ((readingAfterWake || wakePending) && age >= Double(settings.interval))
    }
    private var backgroundProvidesSamples: Bool { settings.enabled && serviceLoaded && !legacyService }

    var protectionStatus: String {
        if let serviceProblem { return serviceProblem }
        if legacyService { return "旧版后台正在运行" }
        if !settings.enabled { return "已关闭" }
        guard serviceLoaded else { return "后台未运行" }
        if report?.error != nil { return "读取异常" }
        guard let checked = report?.checked_at,
              abs(now.timeIntervalSince1970 - checked) <= Double(settings.interval * 2 + 30)
        else { return "等待读数" }
        switch report?.phase {
        case "triggered": return "本周已触发"
        case "stopping": return "正在断开"
        default: return "低于 " + String(settings.threshold) + "% 时断开"
        }
    }

    private func restore(_ cached: WidgetData, history: WeekHistory) {
        snapshot = Snapshot(accountId: nil, rateLimits: Limit(planType: cached.planType,
                            primary: cached.week, secondary: cached.otherWindow), rateLimitsByLimitId: nil,
                            loginMark:cached.loginMark, rateLimitResetCredits:cached.savedResets,
                            restoredOwner:cached.owner)
        updated = cached.synced
        self.history = history
        changes = cached.owner == nil ? [] : (cached.changes ?? [])
    }

    private func restoreLatest() {
        files.async { [weak self, source, opened] in
            guard let cached = WidgetData.load(), cached.synced <= Date(),
                  cached.canRestore(login:source.login()?.mark, opened:opened) else { return }
            let history = QuotaArchive.restoredHistory(cached)
            guard cached.loginMark == source.login()?.mark else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, cached.isNewer(than: updated, at: Date()) else { return }
                now = Date()
                restore(cached, history: history)
            }
        }
    }

    // A successful sample can outlive the file revision used to obtain it.
    // Do not display the previous login's data during a failed handover.
    @discardableResult
    private func discardChangedLogin(_ mark: String?) -> Bool {
        guard let snapshot, snapshot.loginMark != mark else { return false }
        self.snapshot = nil
        alerts.clearAccount()
        updated = nil
        history = WeekHistory()
        changes = []
        report = nil
        sharingProblem = nil
        tokenStore.leaveAccount()
        return true
    }

    private var checkingLogin = false
    private func inspectForegroundLogin() {
        guard let sample = snapshot, !backgroundProvidesSamples, !checkingLogin else { return }
        checkingLogin = true
        let current = generation
        files.async { [weak self, source] in
            let mark = source.login()?.mark
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                checkingLogin = false
                guard generation === current, snapshot?.loginMark == sample.loginMark,
                      discardChangedLogin(mark), !applying, !fetching else { return }
                requestSample()
            }
        }
    }

    func start() {
        alerts.refreshAccess()
        restoreLatest()
        powerSource = IOPSCreateLimitedPowerNotification({ context in
            guard let context else { return }
            let model = Unmanaged<Model>.fromOpaque(context).takeUnretainedValue()
            model.onAC = Power.onAC
            #if !LOCAL_BUILD
            WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
            #endif
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        observer = DistributedNotificationCenter.default().addObserver(forName: QuotaArchive.notification,
                              object: Bundle.main.bundleIdentifier, queue: .main) { [weak self] _ in
            self?.readBackgroundSample()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.resumeSampling(waking: true) }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.alerts.refreshAccess()
            self?.resumeSampling()
        }
        fetching = true
        reconcile(forceCheck: true, restart: true)
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self else { return }
            now = Date()
            guard !applying else { return }
            reconcile()
            inspectForegroundLogin()
            readBackgroundSample()
        }
        timer?.tolerance = 1
    }

    deinit {
        generation.cancel()
        reads.async { [source] in source.close() }
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        timer?.invalidate()
        pollTimer?.invalidate()
    }

    func resumeSampling(waking: Bool = false) {
        now = source.date()
        guard !applying else { return }
        inspectForegroundLogin()
        if waking && !backgroundProvidesSamples {
            if fetching { readingAfterWake = true }
            else { wakePending = true }
        }
        guard !reconcilingResume else { return }
        // Finder, a menu click and a focus change can activate the app in
        // quick succession. Do not ask launchd for the same state each time.
        if !waking, (0..<15).contains(now.timeIntervalSince(lastServiceCheck)) {
            resumeIfNeeded()
            return
        }
        reconcilingResume = true
        reconcile(forceCheck: true, resume: true)
    }

    private func resumeIfNeeded() {
        let waking = wakePending
        wakePending = false
        if backgroundProvidesSamples {
            readBackgroundSample()
        } else if fetching {
            if waking { readingAfterWake = true }
        } else if RefreshPolicy.needsSample(at: source.date(), updated: updated, lastAttempt: lastAttempt,
                    interval: settings.interval, reset: RefreshPolicy.earliestReset(in: snapshot, at: updated),
                    retry: retry) {
            readingAfterWake = waking
            requestSample()
        }
    }

    private func scheduleRead(after start: Date, wakeRetry: Bool = false) {
        readingAfterWake = false
        guard !backgroundProvidesSamples, !applying else { return }
        pollTimer?.invalidate()
        let time = RefreshPolicy.next(after: start, finished: source.date(), interval: settings.interval,
                                     reset: RefreshPolicy.earliestReset(in: snapshot, at: start),
                                     retry: retry, afterWake: wakeRetry)
        retryAt = retry.failedAt == nil ? nil : time
        let pending = Timer(fire: time, interval: 0, repeats: false) { [weak self] _ in self?.requestSample() }
        pending.tolerance = 1
        pollTimer = pending
        RunLoop.main.add(pending, forMode: .common)
    }

    private func resetSampling() {
        lastAttempt = nil
        lastFailure = nil
        retryAt = nil
        retry = ForegroundRetry()
        pollTimer?.invalidate()
        pollTimer = nil
        reconcilingResume = false
        readingAfterWake = false
        wakePending = false
    }

    #if OFFLINE_PREVIEW
    var resumeQueued: Bool { reconcilingResume }
    func inspectTestLogin() { inspectForegroundLogin() }
    var loginCheckPending: Bool { checkingLogin }
    func restoreTestCache(_ done: @escaping () -> Void) {
        restoreLatest()
        files.async { DispatchQueue.main.async { done() } }
    }
    var timerDue: Date? { pollTimer?.isValid == true ? pollTimer?.fireDate : nil }
    func runScheduledRead() {
        if let timerDue, source.date() >= timerDue { pollTimer?.fire() }
    }
    #endif

    func reconcile(forceCheck: Bool = false, restart: Bool = false, resume: Bool = false) {
        guard !applying else { return }
        let oldPolicy = settings, loadedBefore = serviceLoaded
        let elapsed = source.date().timeIntervalSince(lastServiceCheck)
        let shouldInspect = forceCheck || (serviceProblem != nil && (elapsed >= 15 || elapsed < 0)) ||
            ((settings.enabled || serviceLoaded) && (elapsed >= 60 || elapsed < 0))
        let current = generation
        services.async { [weak self, source] in
            guard current.isCurrent else { return }
            let policy = Result { try source.settings() }
            let disk = (try? policy.get()) ?? nil
            let inspect = shouldInspect || (disk ?? GuardSettings()) != oldPolicy
            let loaded = inspect ? (try? source.isLoaded()) : loadedBefore
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation === current, !applying else { return }
                if resume { reconcilingResume = false }
                if inspect { lastServiceCheck = source.date() }
                switch policy {
                case .failure:
                    serviceProblem = "设置不可读"
                    if restart { configure(oldPolicy, loaded: loadedBefore, restart: true) }
                case .success:
                    if inspect { serviceProblem = loaded == nil ? "后台状态未知" : nil }
                    configure(disk, loaded: loaded ?? loadedBefore, restart: restart)
                }
                if resume, self.generation === current { resumeIfNeeded() }
            }
        }
    }

    private func configure(_ disk: GuardSettings?, loaded: Bool, restart: Bool) {
        var policy = disk ?? GuardSettings()
        let legacy = loaded && disk?.enabled != true
        if legacy { policy.enabled = true }
        guard restart || policy != settings || loaded != serviceLoaded || legacy != legacyService else { return }
        settings = policy
        serviceLoaded = loaded
        legacyService = legacy
        generation.cancel()
        generation = SampleEpoch()
        fetching = false
        background = BackgroundSync()
        resetSampling()
        report = nil
        if backgroundProvidesSamples {
            reads.async { [source] in source.close() }
            readBackgroundSample()
        } else {
            requestSample()
        }
    }

    private func readBackgroundSample() {
        guard backgroundProvidesSamples else { return }
        let current = generation, since = updated
        files.async { [weak self, source, opened] in
            guard current.isCurrent else { return }
            let serviceReport = source.report()
            let sample = WidgetData.load().flatMap { data in
                data.fromGuard == true && data.isNewer(than: since, at: Date()) ? data : nil
            }
            let history = sample.flatMap { data in
                data.canRestore(login:source.login()?.mark, opened:opened) ? QuotaArchive.restoredHistory(data) : nil
            }
            let mark = source.login()?.mark
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation === current else { return }
                now = Date()
                if updated == since { discardChangedLogin(mark) }
                report = serviceReport
                if let sample, let history, sample.canRestore(login:mark, opened:opened),
                   sample.isNewer(than: updated, at: now) {
                    restore(sample, history: history)
                    alerts.accept(owner:sample.owner,plan:sample.planType,
                                  windows:[sample.week,sample.otherWindow].compactMap { $0 },
                                  at:sample.synced,now:now)
                }
                background.receive(report: report, synced: updated, at: now)
                problem = background.failure
                sharingProblem = report?.display_error
                fetching = background.requested != nil
            }
        }
    }

    // An explicit foreground refresh also covers a keyring change while an
    // unrelated file remains present. Scheduled reads keep their normal reuse.
    func refresh() { requestSample(reconnect:true) }

    private func requestSample(reconnect: Bool = false) {
        guard !fetching, !applying else { return }
        fetching = true
        let current = generation
        if backgroundProvidesSamples {
            background.priorError = report?.last_error_at
            let requested = Date()
            background.requested = requested
            services.async { [weak self, source] in
                guard current.isCurrent else { return }
                do { try source.request() }
                catch {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation === current, background.requested == requested else { return }
                        problem = "后台刷新失败：" + error.localizedDescription
                        background.requested = nil
                        background.failure = problem
                        fetching = false
                    }
                }
            }
            return
        }
        pollTimer?.invalidate()
        retryAt = nil
        if wakePending { readingAfterWake = true; wakePending = false }
        let started = source.date()
        lastAttempt = started
        reads.async { [weak self, source, archive] in
            guard current.isCurrent else { return }
            do {
                if reconnect { source.close() }
                let value = try source.read()
                let date = source.date()
                guard current.isCurrent else { return }
                let publication = archive.publish(value, at: date, fromGuard: false) {
                    current.isCurrent && value.loginMark == source.login()?.mark
                }
                guard value.loginMark == source.login()?.mark else { throw QuotaError("登录已更新") }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation === current else { return }
                    fetching = false
                    now = source.date()
                    lastFailure = nil
                    retry = ForegroundRetry()
                    defer { scheduleRead(after: started) }
                    guard !publication.superseded else { restoreLatest(); return }
                    snapshot = value
                    updated = date
                    problem = nil
                    sharingProblem = publication.problem
                    history = publication.history
                    changes = publication.changes
                    alerts.accept(owner:WeekHistory.key(value.accountId),plan:value.codexLimit.planType,
                                  windows:value.windows,at:date,now:now)
                }
            } catch {
                let mark = source.login()?.mark
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation === current else { return }
                    fetching = false
                    now = source.date()
                    discardChangedLogin(mark)
                    problem = error.localizedDescription
                    retry.record(at: now)
                    lastFailure = error as? ReadFailure
                    let transient = lastFailure?.temporary == true
                    scheduleRead(after: started, wakeRetry: readingAfterWake && transient)
                }
            }
        }
    }

    func reviewSettings(_ completion: @escaping (Result<GuardReview, Error>) -> Void) {
        services.async { [source] in
            let result = Result {
                let settings = try source.settings() ?? GuardSettings()
                return GuardReview(saved: settings, loaded: try source.isLoaded())
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func apply(_ policy: GuardSettings, expected: GuardSettings, completion: @escaping (Bool) -> Void) {
        guard !applying else { return }
        applying = true
        generation.cancel()
        generation = SampleEpoch()
        resetSampling()
        settingsProblem = nil
        services.async {
            let result = Result { try self.source.apply(policy, expected) }
            DispatchQueue.main.async {
                self.applying = false
                self.fetching = true
                self.reconcile(forceCheck: true, restart: true)
                switch result {
                case .success: completion(true)
                case .failure(let error):
                    self.settingsProblem = SettingsFailure(error)
                    completion(false)
                }
            }
        }
    }

    func publishWidget() {
        let monthly = (UserDefaults.standard.object(forKey: "monthlyCNY") as? Double) ?? Cost.defaultMonthly
        files.async { [weak self] in
            let saved = (try? QuotaArchive.updateMonthly(monthly)) != nil
            DispatchQueue.main.async { [weak self] in
                if !saved { self?.sharingProblem = "月费未同步" }
                else if self?.sharingProblem == "月费未同步" { self?.sharingProblem = nil }
            }
        }
    }
}

struct Panel: View {
    @ObservedObject var model: Model
    let apiCredits: APICreditStore
    @Binding var showMenuBarQuota: Bool
    @AppStorage("monthlyCNY") private var monthly = Cost.defaultMonthly
    @Binding var showDesktopFee: Bool
    @Environment(\.colorScheme) private var scheme
    private var colors: QuotaPalette { QuotaPalette(scheme: scheme) }
    private var teal: Color { colors.accent }
    private var brass: Color { colors.marker }
    private var tokenStore: TokenHistoryStore { model.tokenStore }
    @State private var showProtection = false
    @ViewBuilder private var otherWindows: some View {
        if let limit = model.snapshot {
            ForEach(Array(limit.windows.enumerated()), id: \.offset) { _, window in
                if let mins = window.windowDurationMins, mins > 0, mins != 10080,
                   let synced = model.updated, synced <= model.now, window.progress(at: synced) != nil {
                    let period = mins % 60 == 0 ? "\(mins / 60) 小时" : "\(mins) 分钟"
                    HStack {
                        Text(period + "窗口").fontWeight(.medium)
                        if let p = window.progress(at: model.now) {
                            Text((model.stale ? "上次剩余 " : "剩余 ") + pct(p.quotaLeft)).foregroundStyle(teal).bold()
                            Spacer()
                            Text(durationText(p.remaining) + "后重置").foregroundStyle(.secondary)
                        } else {
                            Spacer()
                            Text("等待读数").foregroundStyle(.secondary)
                        }
                    }.font(.callout)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(colors.surface, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityElement(children: .combine)
                }
            }
        }
    }
    @ViewBuilder private var savedResets: some View {
        if let scope = model.resetScope {
            SavedResetButton(scope:scope, refresh:model.refresh).id(scope)
        }
    }

    @State private var showBudget = false
    @AppStorage("weeklyBudgetReserve") private var reserve = 5
    @State private var editing = false
    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.callout).foregroundStyle(.primary.opacity(0.75))
            Text(value).font(.system(size: 16, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func timeStat(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }.font(.callout).accessibilityElement(children: .combine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Codex 额度时钟").font(.system(size: 17, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                TokenHistoryButton(model: model, store: tokenStore)
                Button {
                    model.settingsProblem = nil
                    showProtection = true
                } label: {
                    Label(Protection.title, systemImage: Protection.symbol)
                }
                Button {
                    model.refresh()
                    apiCredits.refresh(force: true)
                } label: {
                    Label(model.fetching ? "同步中" : (model.problem == nil ? "刷新" : "重试"), systemImage: "arrow.clockwise")
                }.keyboardShortcut("r").disabled(model.fetching).help("刷新 Codex 额度和已连接的 API 组织费用")
            }.controlSize(.small)
            if let week = model.snapshot?.week, let p = model.visibleWeek, let reset = week.resetsAt {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(model.stale ? "上次剩余" : "本周剩余").font(.headline)
                            if model.stale {
                                Text(model.fetching ? "同步中" : (model.issueBadge ?? (model.problem == nil ? "待更新" : "同步失败"))).font(.callout.bold()).foregroundStyle(brass)
                            } else {
                                Button("预算") { showBudget = true }
                                    .buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(teal)
                                    .accessibilityLabel("分配本周剩余额度")
                                    .popover(isPresented: $showBudget) {
                                        BudgetPopover(model: model, reserve: $reserve)
                                    }
                                Spacer()
                                savedResets
                            }
                        }
                        HStack(alignment: .bottom) {
                            let balance = WeeklyBudget.Remainder(used:week.usedPercent, reserve:reserve)?.balanceText ?? pct(p.quotaLeft)
                            Text(balance)
                                .font(.system(size: 48, weight: .semibold, design: .rounded))
                                .monospacedDigit().foregroundStyle(teal)
                                .accessibilityLabel((model.stale ? "上次剩余 " : "本周剩余 ") +
                                    balance.replacingOccurrences(of:"<",with:"小于").replacingOccurrences(of:">",with:"大于"))
                            Spacer(minLength: 6)
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(durationText(p.remaining) + "后重置").font(.headline)
                                Text(ClockStamp.long(Date(timeIntervalSince1970: reset))).font(.callout).foregroundStyle(.secondary)
                            }.padding(.bottom, 6).accessibilityElement(children: .combine)
                        }
                    }
                    RemainingScale(pace: p, colors: colors)
                    HStack {
                        HStack(spacing: 6) {
                            Capsule().fill(brass).frame(width: 3, height: 12)
                            Text("时间剩余 " + pct(p.timeLeft))
                        }.foregroundStyle(brass)
                        Spacer()
                        if !model.stale {
                            Text(p.comparison).foregroundStyle(p.reserve < 0 ? brass : teal)
                                .help("按均匀用量折算，时间差为 " + durationText(abs(p.reserve) * p.duration))
                        } else if let date = model.updated {
                            Text("上次同步 " + syncStamp(date, at: model.now)).foregroundStyle(.secondary)
                        }
                    }.font(.callout.weight(.medium)).monospacedDigit().accessibilityElement(children: .combine)
                    Divider()
                    HStack {
                        timeStat("本周已过", durationText(p.elapsed * p.duration))
                        Spacer()
                        timeStat("已用额度折合", durationText(p.timeEquivalent))
                            .help("按一周均匀分配，将已用额度换算成时间")
                    }
                    if let updated = model.updated,
                       let recent = model.history.recentUsage(through: updated, week: week, stale: model.stale) {
                        HStack(spacing: 10) {
                            Text(recent.period).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Text(recent.detail).fontWeight(.medium)
                        }.font(.callout).monospacedDigit().accessibilityElement(children: .combine)
                    }
                }.padding(14).background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
                if let clock = week.feeClock(monthly: monthly) {
                    UsageChart(points: model.history.reset == week.resetsAt ? model.history.points : [], clock: clock,
                               owner: model.history.owner, tokenStore: tokenStore, exporter: model.readingExport)
                        .equatable().id(WeekRange.Scope(owner: model.history.owner ?? "", reset: clock.end))
                }
                otherWindows
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("订阅费折算").font(.headline).help("每周分摊金额按月费 × 12 ÷ 52 计算。")
                        Spacer()
                        Button { editing = true } label: {
                            HStack(spacing: 5) {
                                Text("月费 " + Cost.displayCNY(monthly))
                                Image(systemName: "pencil").accessibilityHidden(true)
                            }
                        }.buttonStyle(.plain).foregroundStyle(teal)
                            .accessibilityLabel("编辑月费，当前 " + Cost.displayCNY(monthly))
                    }
                    HStack {
                        stat("平均每周", Cost.displayCNY(Cost.weekly(monthly)))
                        stat("按用量分摊", Cost.displayCNY(Cost.weekly(monthly) * p.used))
                        if let clock = week.feeClock(monthly: monthly) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("按时间分摊").font(.callout).foregroundStyle(.primary.opacity(0.75))
                                LiveFee(clock: clock, onAC: model.onAC, now: model.now, size: monthly >= 100000 ? 14 : 16)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .background(Color(red: 0.06, green: 0.19, blue: 0.18), in: RoundedRectangle(cornerRadius: 5))
                            }.font(.system(size: 17, weight: .semibold)).monospacedDigit()
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding(.horizontal, 3)
            } else {
                Text(model.snapshot == nil && model.fetching ? "正在同步周额度…" : model.status.title)
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 35)
                    .background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
                otherWindows
                savedResets
            }
            APICreditRow(store: apiCredits, now: model.now,
                         pro100MonthlyCNY: model.snapshot?.codexLimit.planType == "prolite" ? monthly : nil)
            if let problem = model.sharingProblem { Text(problem).foregroundStyle(brass) }
            if let problem = model.problem, !model.fetching, model.issueBadge == nil {
                Text(problem).font(.callout).foregroundStyle(brass)
            }
            HStack {
                Toggle("在菜单栏显示额度", isOn: $showMenuBarQuota)
                Spacer()
                QuotaAlertButton(alerts:model.alerts)
                Spacer()
                Toggle("桌面实时金额卡", isOn: $showDesktopFee)
            }.toggleStyle(.switch).controlSize(.small)
            HStack {
                Circle().fill(model.status == .available && !model.stale ? teal : brass).frame(width: 6, height: 6)
                let stampOnCard = model.stale && model.visibleWeek != nil && model.updated != nil
                if !stampOnCard {
                    Text(model.updated.map { "上次同步 " + syncStamp($0, at: model.now) } ?? "尚未同步")
                    Spacer()
                }
                let retry = model.retryAt.map { "自动重试 " + ClockStamp.seconds($0) }
                #if LOCAL_BUILD
                Text(retry ?? ("每 " + refreshIntervalText(model.settings.interval) + "刷新"))
                if stampOnCard { Spacer() }
                #else
                Text(retry ?? ("每 " + refreshIntervalText(model.settings.interval) + "检查"))
                if stampOnCard { Spacer() } else { Text("·") }
                Text((model.serviceProblem == nil ? "保护" : "") + model.protectionStatus)
                #endif
            }.font(.callout).foregroundStyle(.primary.opacity(0.75))
        }
        .padding(20).frame(width: 485).background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: monthly) { _, _ in model.publishWidget() }
        .sheet(isPresented: $showProtection) {
            ProtectionPanel(model: model)
        }
        .sheet(isPresented: $editing) {
            MonthlyFeeEditor(initial: String(format: "%.2f", monthly), used: model.visibleWeek?.used) {
                monthly = $0
            }
        }
    }
}

struct MonthlyFeeEditor: View {
    @State private var draft: String
    let used: Double?
    let save: (Double) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    init(initial: String, used: Double?, save: @escaping (Double) -> Void) {
        _draft = State(initialValue: initial)
        self.used = used
        self.save = save
    }

    var body: some View {
        let amount = AmountField.monthly(draft)
        VStack(alignment: .leading, spacing: 14) {
            Text("每月实付订阅费").font(.headline)
            HStack(spacing: 10) {
                Text("人民币 ¥")
                TextField("690.00", text: $draft)
                    .accessibilityLabel("每月实付人民币金额")
                    .textFieldStyle(.roundedBorder).monospacedDigit()
            }
            Group {
                if let amount {
                    let weekly = Cost.weekly(amount)
                    HStack(spacing: 10) {
                        Text("每周 " + Cost.displayCNY(weekly))
                        if let used { Text("已用分摊 " + Cost.displayCNY(weekly * used)) }
                    }.monospacedDigit().foregroundStyle(.secondary)
                } else if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("输入 0 至 1,000,000 元，最多两位小数")
                        .foregroundStyle(QuotaPalette(scheme: scheme).marker)
                } else {
                    Text("每周分摊 —").foregroundStyle(.secondary)
                }
            }.font(.callout).lineLimit(1).minimumScaleFactor(0.85)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard let amount else { return }
                    save(amount)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(amount == nil)
            }
        }.padding(20).frame(width: 330, alignment: .leading)
    }
}
