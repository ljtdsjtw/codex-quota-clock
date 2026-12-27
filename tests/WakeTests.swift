import Foundation
import SwiftUI

private final class WakeFixture {
    let base = Date(timeIntervalSince1970: max(1_800_000_000, Date().timeIntervalSince1970 + 3600))
    private let lock = NSLock()
    private var elapsed = 0.0
    private var launched = [Int]()
    private var inspected = 0
    private var fault: Error? = ReadFailure.timeout
    private var block = false
    private var lag = 0.0
    let release = DispatchSemaphore(value: 0)
    let interval: Int

    init(_ interval: Int) { self.interval = interval }
    func time(_ second: Int) -> Date { base.addingTimeInterval(Double(second)) }
    func move(_ second: Int) { lock.withLock { elapsed = Double(second) } }
    func respond(_ next: Error?, delayed: Bool = false, lag: Double = 0) {
        lock.withLock { fault = next; block = delayed; self.lag = lag }
    }
    var attempts: [Int] { lock.withLock { launched } }
    var inspections: Int { lock.withLock { inspected } }
    func sample(used: Double = 60, reset: Int = 260000) -> Snapshot {
        let week = QuotaWindow(usedPercent:used, windowDurationMins:10080,
                               resetsAt:time(reset).timeIntervalSince1970)
        return Snapshot(accountId:"fixture",rateLimits:Limit(primary:week,secondary:nil),rateLimitsByLimitId:nil)
    }
    func model() -> Model {
        let services = ClockServices(read: {
            precondition(!Thread.isMainThread)
            let (wait,error) = self.lock.withLock {
                self.launched.append(Int(self.elapsed))
                self.elapsed += self.lag
                return (self.block, self.fault)
            }
            if wait { precondition(self.release.wait(timeout:.now() + 5) == .success) }
            if let error { throw error }
            return self.sample(used:62)
        }, close:{}, settings:{ GuardSettings(enabled:false, interval:self.interval) },
        isLoaded:{ self.lock.withLock { self.inspected += 1 }; return false },
        report:{ preconditionFailure("unexpected background read") },
        request:{ preconditionFailure("unexpected request") },
        apply:{_,_ in preconditionFailure("unexpected save") },
        date:{ self.lock.withLock { self.base.addingTimeInterval(self.elapsed) } })
        let m = Model(source:services)
        m.onAC = false
        m.now = base
        return m
    }
}

@MainActor enum WakeTests {
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wake-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        WidgetData.fixtureRoot = root
        defer {
            WidgetData.fixtureRoot = nil
            try? FileManager.default.removeItem(at: root)
        }
        var n = 0
        func check(_ ok: Bool, _ line: Int = #line) {
            precondition(ok, "Wake test line \(line)")
            n += 1
        }
        func until(_ condition: () -> Bool, _ line: Int = #line) {
            let deadline = Date().addingTimeInterval(4)
            while !condition() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
            check(condition(), line)
        }
        func idle(_ model: Model, _ line: Int = #line) {
            until({ !model.resumeQueued && !model.fetching && model.timerDue != nil }, line)
        }
        func ready(_ f: WakeFixture) -> Model {
            let m = f.model()
            m.reconcile(forceCheck:true, restart:true)
            idle(m)
            return m
        }
        for (interval, activate, expected) in [(300,false,[0,300]), (300,true,[0,15,45,105,225,465]),
                                               (30,false,[0,30,60,120,240,480])] {
            let f = WakeFixture(interval)
            let model = ready(f)
            for t in 1..<600 {
                f.move(t)
                model.runScheduledRead()
                if activate && t.isMultiple(of:15) { model.resumeSampling() }
                if model.fetching || model.resumeQueued { idle(model) }
                check(model.timerDue == model.retryAt && model.retryAt! > f.time(t))
            }
            print("600s offline", interval, activate, f.attempts)
            check(f.attempts == expected)
        }
        let m = WakeFixture(300)
        let clock = ready(m)
        m.move(1)
        for _ in 0..<30 { clock.resumeSampling() }
        idle(clock)
        check(m.inspections == 1 && m.attempts == [0])
        m.move(2)
        clock.refresh()
        idle(clock)
        check(m.attempts == [0,2] && clock.retryAt == m.time(302))
        m.move(3)
        m.respond(nil)
        clock.refresh()
        idle(clock)
        check(clock.problem == nil && clock.retryAt == nil && clock.timerDue == m.time(303))
        m.move(4)
        m.respond(ReadFailure.timeout,lag:18)
        clock.refresh()
        idle(clock)
        m.move(36)
        clock.resumeSampling()
        idle(clock)
        check(m.attempts == [0,2,3,4])
        m.move(37)
        clock.resumeSampling()
        idle(clock)
        check(m.attempts == [0,2,3,4,37])
        m.move(21)
        clock.resumeSampling()
        idle(clock)
        check(m.attempts.last == 21)

        // A wake can arrive before or during an overdue timer read.
        let errors: [Error] = [ReadFailure.timeout,ReadFailure.busy,ReadFailure.disconnected,
                               ReadFailure.invalid, QuotaError("synthetic login required")]
        for (index,error) in errors.enumerated() {
            let f = WakeFixture(300)
            f.respond(nil)
            let model = ready(f)
            f.move(900)
            f.respond(error,delayed:true)
            if index == 0 {
                model.runScheduledRead()
                until { f.attempts == [0,900] }
            }
            model.resumeSampling(waking:true)
            for _ in 0..<30 { model.resumeSampling() }
            until { f.attempts == [0,900] && !model.resumeQueued && model.fetching }
            check(model.stale && model.visibleWeek != nil)
            if index == 0 {
                let panel = Panel(model:model,apiCredits:APICreditStore(ledger:CreditLedger()),
                                  showMenuBarQuota:.constant(true),showDesktopFee:.constant(true))
                try OfflinePreview.save(panel, "wake-wait", .light)
            }
            f.release.signal()
            idle(model)
            check(f.attempts == [0,900] && model.problem != nil)
            check(model.timerDue == f.time(index < 3 ? 915 : 1200))
            if index == 0 {
                let panel = Panel(model:model,apiCredits:APICreditStore(ledger:CreditLedger()),
                                  showMenuBarQuota:.constant(true),showDesktopFee:.constant(true))
                try OfflinePreview.save(panel,"wake-retry",.dark)
            }
            f.move(908)
            f.respond(index == 0 ? nil : error)
            model.resumeSampling(waking:true)
            idle(model)
            check(f.attempts == [0,900])
            f.move(915)
            model.runScheduledRead()
            idle(model)
            if index == 0 {
                check(model.problem == nil && !model.stale && model.updated == f.time(915))
                check(model.timerDue == f.time(1215) && model.retryAt == nil)
            } else if index < 3 {
                check(f.attempts == [0,900,915] && model.timerDue == f.time(1215))
            } else {
                check(f.attempts == [0,900] && model.timerDue == f.time(1200))
            }
        }

        var retry = ForegroundRetry()
        for delay in [15.0,30,60,120,240,300,300] {
            retry.record(at:m.time(100))
            check(retry.delay == delay && retry.allowedAt == m.time(100 + Int(delay)))
            let reset = m.time(111).timeIntervalSince1970
            check(RefreshPolicy.next(after:m.time(82),finished:m.time(100),interval:300,reset:reset,retry:retry) == m.time(115))
            check(!RefreshPolicy.needsSample(at:m.time(114),updated:m.time(0),lastAttempt:m.time(82),
                                             interval:300,reset:reset,retry:retry))
            check(RefreshPolicy.needsSample(at:m.time(115),updated:m.time(0),lastAttempt:m.time(82),
                                            interval:300,reset:reset,retry:retry))
            check(RefreshPolicy.needsSample(at:m.time(115),updated:m.time(0),lastAttempt:m.time(115),
                                            interval:300,reset:reset,retry:retry) == (delay == 15))
        }
        print("\(n) foreground retries, activation, timeout and wake checks passed")
    }
}
