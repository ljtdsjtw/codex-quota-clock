import Foundation

private final class ClockFixture {
    private let lock = NSLock()
    private let serviceWriter = QuotaArchive()
    private var configuration = GuardSettings()
    private var runs = 0, closed = 0, requests = 0
    private var failRequest = false, failRead = false, failInspection = false
    func rejectSettings(_ value: Bool) { lock.withLock { failRead = value } }
    func rejectStatus(_ value: Bool) { lock.withLock { failInspection = value } }
    func external(_ value: GuardSettings) { lock.withLock { configuration = value } }
    let release = DispatchSemaphore(value: 0)
    var reads: Int { lock.withLock { runs } }
    var closes: Int { lock.withLock { closed } }
    var signals: Int { lock.withLock { requests } }
    func rejectNext() { lock.withLock { failRequest = true } }

    func sample(_ value: Double) -> Snapshot {
        let week = QuotaWindow(usedPercent: value, windowDurationMins: 10080,
                               resetsAt: floor(Date().timeIntervalSince1970) + 36000)
        return Snapshot(accountId: "fixture", rateLimits: Limit(primary: week, secondary: nil), rateLimitsByLimitId: nil)
    }
    func publish(_ amount: Double) {
        let outcome = serviceWriter.publish(sample(amount), at: Date(), fromGuard: true)
        precondition(outcome.problem == nil && !outcome.superseded)
    }
    func make() -> ClockServices {
        ClockServices(read: {
            precondition(!Thread.isMainThread)
            let i = self.lock.withLock { self.runs += 1; return self.runs }
            if i == 1 {
                guard self.release.wait(timeout: .now() + 4) == .success else { throw QuotaError("test timeout") }
                return self.sample(95)
            }
            if i == 3 { throw QuotaError("fixture offline") }
            return self.sample(20 + Double(i))
        }, close: {
            precondition(!Thread.isMainThread)
            self.lock.withLock { self.closed += 1 }
        }, settings: {
            precondition(!Thread.isMainThread)
            return try self.lock.withLock {
                if self.failRead { throw QuotaError("unreadable") }
                return self.configuration
            }
        }, isLoaded: {
            precondition(!Thread.isMainThread)
            return try self.lock.withLock {
                if self.failInspection { throw QuotaError("unknown") }
                return self.configuration.enabled
            }
        }, report: {
            precondition(!Thread.isMainThread)
            return nil
        }, request: {
            precondition(!Thread.isMainThread)
            let rejected = self.lock.withLock {
                self.requests += 1
                let reject = self.failRequest
                self.failRequest = false
                return reject
            }
            if rejected { throw QuotaError("fixture denied") }
            self.publish(18)
        }, apply: { value, expected in
            precondition(!Thread.isMainThread)
            try self.lock.withLock {
                guard expected == self.configuration else { throw SettingsFailure.conflict }
                self.configuration = value
            }
        })
    }
}

@MainActor enum RefreshTests {
    static func run() throws {
        var n = 0
        func check(_ ok: Bool, _ line: Int = #line) {
            precondition(ok, "RefreshTests.swift line \(line)")
            n += 1
        }
        func wait(_ ready: () -> Bool, _ line: Int = #line) {
            let stop = Date().addingTimeInterval(3)
            while !ready(), Date() < stop {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            check(ready(), line)
        }

        let zero = Date(timeIntervalSince1970: 1_800_000_000)
        func next(_ end: Double?, finish: Double = 2) -> Double {
            RefreshPolicy.next(after: zero, finished: zero.addingTimeInterval(finish), interval: 300,
                               reset: end.map { zero.timeIntervalSince1970 + $0 }).timeIntervalSince(zero)
        }
        check(next(nil) == 300 && next(3600) == 300)
        check(next(90) == 91 && next(1) == 3)
        check(next(0) == 300 && next(-2) == 300)
        check(next(0, finish: 400) == 401)
        func due(_ age: Double?, attempt: Double? = nil, reset: Double? = nil, failed: Bool = false) -> Bool {
            var retry = ForegroundRetry()
            if failed { retry.record(at: zero.addingTimeInterval(-(attempt ?? 0))) }
            return RefreshPolicy.needsSample(at: zero, updated: age.map { zero.addingTimeInterval(-$0) },
                                      lastAttempt: attempt.map { zero.addingTimeInterval(-$0) }, interval: 300,
                                      reset: reset.map { zero.timeIntervalSince1970 + $0 }, retry: retry)
        }
        check(due(nil) && due(301) && due(300) && !due(299))
        check(due(-1) && !due(10))
        check(due(120, reset: -60) && !due(120, reset: 30))
        check(!due(120, attempt: 1, reset: -60))
        check(!due(120, attempt: 14, failed: true) && due(120, attempt: 15, failed: true))
        func window(_ minutes: Int, _ offset: Double, _ percent: Double = 100) -> QuotaWindow {
            QuotaWindow(usedPercent: percent, windowDurationMins: minutes,
                        resetsAt: zero.timeIntervalSince1970 + offset)
        }
        func pair(_ primary: QuotaWindow?, _ secondary: QuotaWindow?, product: String? = nil) -> Snapshot {
            Snapshot(accountId: "fixture", rateLimits: Limit(limitId: product, primary: primary,
                     secondary: secondary), rateLimitsByLimitId: nil)
        }
        func first(_ snapshot: Snapshot?, at offset: Double = 0) -> Double? {
            RefreshPolicy.earliestReset(in: snapshot, at: zero.addingTimeInterval(offset)).map {
                $0 - zero.timeIntervalSince1970
            }
        }
        let short = window(300, 60), week = window(10080, 86400)
        let two = pair(short, week)
        check(first(two) == 60 && next(first(two)) == 61)
        check(first(pair(week, short)) == 60 && first(pair(week, nil)) == 86400)
        check(first(pair(window(10080, 30), short)) == 30)
        check(first(pair(window(10080, 60), short)) == 60)
        check(first(pair(window(300, 75, 0), nil)) == 75)
        check(first(pair(short, short)) == 60)
        check(first(pair(short, window(300, 59))) == nil)
        check(first(pair(week, window(60, 5))) == 86400)
        check(first(pair(short, week, product: "review")) == nil)
        check(first(pair(window(300, 18301), week)) == 86400)
        check(first(pair(window(300, 18300), week)) == 18300)
        check(first(pair(window(300, 30, 101), week)) == 86400)
        check(first(pair(window(300, .nan), week)) == 86400)
        check(first(pair(window(300, -3), week)) == 86400)
        check(first(nil) == nil && RefreshPolicy.earliestReset(in: two, at: nil) == nil)
        check(next(first(two), finish: 65) == 66)
        // Next read still reports the previous short reset. It cannot loop.
        check(first(two, at: 66) == 86400)
        check(first(two, at: 86400) == nil)
        let boundary = RefreshPolicy.earliestReset(in: two, at: zero)
        for age in [59.9, 60.0, 61.0, 120.0] {
            check(RefreshPolicy.needsSample(at: zero.addingTimeInterval(age), updated: zero,
                     lastAttempt: zero, interval: 300, reset: boundary) == (age >= 60))
        }
        for seconds in 1...300 {
            let near = zero.timeIntervalSince1970 + Double(seconds)
            var retry = ForegroundRetry()
            retry.record(at:zero.addingTimeInterval(1))
            let scheduled = RefreshPolicy.next(after: zero, finished: zero.addingTimeInterval(1), interval: 300,
                                                reset: near, retry: retry)
            check(scheduled.timeIntervalSince(zero) == Double(max(16, min(seconds + 1, 300))))
        }
        var sync = BackgroundSync(requested: zero.addingTimeInterval(0.63))
        func error(_ offset: Double) -> GuardReport {
            GuardReport(phase: nil, checked_at: nil, error: "expected", display_error: nil,
                        last_error_at: zero.timeIntervalSince1970 + offset)
        }
        sync.receive(report: error(0.5), synced: nil, at: zero.addingTimeInterval(0.7))
        check(sync.requested != nil && sync.failure == nil)
        sync.receive(report: error(0.8), synced: nil, at: zero.addingTimeInterval(0.9))
        check(sync.requested == nil && sync.failure == "expected")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RefreshTest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        WidgetData.fixtureRoot = root
        defer {
            WidgetData.fixtureRoot = nil
            try? FileManager.default.removeItem(at: root)
        }
        let fixture = ClockFixture()
        let model = Model(source: fixture.make())
        model.reconcile(forceCheck: true, restart: true)
        wait { model.fetching && fixture.reads == 1 }
        for _ in 0..<30 { model.refresh() }
        check(fixture.reads == 1 && model.fetching)
        check(fixture.closes == 0)
        // Switch providers while the old connection is still reading.
        fixture.publish(17)
        var enabled = false
        model.apply(GuardSettings(enabled: true, interval: 120), expected: model.settings) { enabled = $0 }
        wait { enabled && model.serviceLoaded && model.snapshot?.week?.usedPercent == 17 }
        check(!model.fetching && model.settings.interval == 120)
        fixture.release.signal()
        wait { fixture.closes > 0 }
        check(model.snapshot?.week?.usedPercent == 17 && WidgetData.load()?.week?.usedPercent == 17)
        check(fixture.reads == 1 && fixture.signals == 0)
        fixture.rejectNext()
        model.refresh()
        wait { !model.fetching && model.problem?.contains("fixture denied") == true }
        model.refresh()
        wait { WidgetData.load()?.week?.usedPercent == 18 }
        model.resumeSampling()
        wait { !model.fetching && model.snapshot?.week?.usedPercent == 18 }
        check(fixture.signals == 2 && model.problem == nil)
        var disabled = false
        model.apply(GuardSettings(enabled: false, interval: 60), expected: model.settings) { disabled = $0 }
        wait { disabled && !model.serviceLoaded && !model.fetching && model.snapshot?.week?.usedPercent == 22 }
        check(fixture.reads == 2 && model.settings.interval == 60)
        check(fixture.closes == 1) // background handover only
        model.refresh()
        wait { !model.fetching && model.problem == "fixture offline" }
        check(model.snapshot?.week?.usedPercent == 22 && model.stale)
        model.refresh()
        wait { !model.fetching && model.snapshot?.week?.usedPercent == 24 }
        check(model.problem == nil && !model.stale && fixture.reads == 4)
        check(fixture.closes == 3) // one close per manual foreground attempt
        for _ in 0..<4 { model.resumeSampling() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        check(fixture.reads == 4 && fixture.signals == 2 && fixture.closes == 3)
        fixture.external(GuardSettings(enabled: false, threshold: 13, interval: 300))
        var review: GuardReview?
        model.reviewSettings { review = try? $0.get() }
        wait { review != nil }
        check(review?.initial.threshold == 13 && review?.saved.interval == 300 && model.settings.interval == 60)
        check(GuardReview(saved: GuardSettings(), loaded: true).initial.enabled)
        fixture.external(GuardSettings(enabled: false, threshold: 15, interval: 60))
        var received: Bool?
        model.apply(GuardSettings(enabled: true, interval: 60), expected: review!.saved) { received = $0 }
        wait { received == false && model.settings.threshold == 15 && !model.fetching }
        check(!model.settings.enabled && model.settingsProblem == .conflict)
        fixture.rejectStatus(true)
        model.reconcile(forceCheck: true)
        wait { model.protectionStatus == "后台状态未知" }
        check(model.settings.threshold == 15)
        fixture.rejectSettings(true)
        var message: String?
        model.reviewSettings {
            if case .failure(let error) = $0 { message = error.localizedDescription }
        }
        model.reconcile(forceCheck: true)
        wait { message == "unreadable" && model.protectionStatus == "设置不可读" }
        check(model.settings.threshold == 15 && !model.serviceLoaded)
        fixture.rejectStatus(false)
        fixture.rejectSettings(false)
        model.reconcile(forceCheck: true)
        wait { model.protectionStatus == "已关闭" }
        print("\(n) refresh, handover and retry checks passed")
    }
}
