import Foundation

private final class UsageSourceFixture {
    private let lock = NSLock()
    private var id: UInt64? = 1
    private var calls = 0, localReads = 0
    private var time = Date(timeIntervalSince1970: 1800000000)
    private var pause = false
    private var held: ReadCancellation?
    private var failing = false
    let resume = DispatchSemaphore(value: 0)
    var counts: [Int] { lock.withLock { [localReads, calls] } }
    var blocked: ReadCancellation? { lock.withLock { held } }
    func change(_ id: UInt64?) { lock.withLock { self.id = id } }
    func delayNext() { lock.withLock { pause = true; held = nil } }
    func fail() { lock.withLock { failing = true } }
    func advance(_ seconds: Double) { lock.withLock { time.addTimeInterval(seconds) } }

    func sources() -> HistorySources {
        HistorySources(local: { _, _ in
            precondition(!Thread.isMainThread)
            self.lock.withLock { self.localReads += 1 }
            return Data(#"{"home":"fixture","files":{},"chosen":{},"names":{},"directories":{},"issues":[]}"#.utf8)
        }, account: { request in
            precondition(!Thread.isMainThread)
            let i = try self.lock.withLock { () throws -> (Int, Bool) in
                self.calls += 1
                if self.failing {
                    self.failing = false
                    throw QuotaError("synthetic failure")
                }
                if self.pause {
                    self.pause = false
                    self.held = request
                    return (self.calls, true)
                }
                return (self.calls, false)
            }
            if i.1 { precondition(self.resume.wait(timeout: .now() + 6) == .success) }
            return AccountTokenHistory(dailyUsageBuckets: [
                .init(startDate: "2026-12-23", tokens: 900),
                .init(startDate: "2026-12-25", tokens: 6000),
                .init(startDate: "2026-12-25", tokens: 6345),
                .init(startDate: "2026-12-24", tokens: 5000)],
                summary: .init(lifetimeTokens: Int64(i.0) * 22000, peakDailyTokens: 12345))
        }, login: {
            precondition(!Thread.isMainThread)
            return self.lock.withLock { self.id.map { AuthStamp(inode: $0, changedSeconds: 2, changedNanos: 5) } }
        }, date: { self.lock.withLock { self.time } })
    }
}

@MainActor enum AccountTests {
    static func run() throws -> TokenHistoryStore {
        var n = 0
        func check(_ value: Bool, line: Int = #line) {
            precondition(value, "AccountTests line \(line)")
            n += 1
        }
        func wait(_ predicate: () -> Bool, line: Int = #line) {
            let until = Date().addingTimeInterval(3)
            while Date() < until && !predicate() { RunLoop.main.run(until: Date().addingTimeInterval(0.004)) }
            check(predicate(), line: line)
        }
        func summary(_ rows: [AccountTokenHistory.Day]?, lifetime: Int64? = nil) -> AccountTokenHistory? {
            try? AccountTokenHistory(dailyUsageBuckets: rows,
                                     summary: .init(lifetimeTokens: lifetime, peakDailyTokens: nil)).validated()
        }
        check(summary([.init(startDate: "", tokens: 13)])?.unknownDates.count == 1)
        check(summary([.init(startDate: "2026-12-25", tokens: -1)]) == nil)
        check(summary([.init(startDate: "a", tokens: 1), .init(startDate: "a", tokens: 2)])?.unknownDates.count == 2)
        check(summary(nil, lifetime: -1) == nil)
        check(summary(nil) != nil && summary([])?.dailyUsageBuckets?.isEmpty == true)
        let failures = UsageSourceFixture()
        let probe = TokenHistoryStore(sources: failures.sources())
        probe.open()
        wait { !probe.busy }
        failures.fail()
        probe.showAccount(owner: "test")
        wait { !probe.checkingAccountFixture && probe.accountProblem != nil }
        let times = [0, 1, 3, 7, 12, 17, 22, 27]
        for minute in 1...30 {
            failures.advance(60)
            if times.contains(minute) { failures.fail() }
            for _ in 0..<20 { probe.checkFixtureFiles() }
            wait { !probe.checkingAccountFixture }
            check(failures.counts == [1, times.filter { $0 <= minute }.count])
            check(!probe.loadingAccount && probe.account == nil && probe.accountProblem != nil)
        }
        failures.change(4)
        probe.checkFixtureFiles()
        wait { !probe.checkingAccountFixture }
        check(failures.counts == [1,9] && probe.account != nil && probe.accountProblem == nil)
        // A manual refresh during a cache probe must run once.
        probe.checkFixtureFiles()
        probe.refresh()
        probe.refresh()
        wait { !probe.checkingAccountFixture }
        check(failures.counts == [1,10] && !probe.loadingAccount)
        failures.advance(300)
        failures.delayNext()
        probe.checkFixtureFiles()
        probe.refresh()
        wait { failures.blocked != nil && probe.loadingAccount }
        check(failures.counts == [1,11])
        failures.resume.signal()
        wait { !probe.checkingAccountFixture }
        check(failures.counts == [1,11] && !probe.loadingAccount)
        failures.fail()
        probe.refresh()
        wait { !probe.checkingAccountFixture }
        check(failures.counts == [1,12] && probe.accountProblem != nil)
        probe.checkFixtureFiles()
        probe.refresh()
        wait { !probe.checkingAccountFixture }
        check(failures.counts == [1,13] && probe.account != nil)
        probe.close()
        check(probe.account == nil)
        print("30 minutes offline: \(times.count) account attempts, login change and overlapping manual refresh passed")
        let batch = UsageSourceFixture()
        let store = TokenHistoryStore(sources: batch.sources())
        store.open()
        wait { !store.busy && store.history != nil }
        check(batch.counts == [1, 0])
        store.refresh()
        wait { !store.busy && batch.counts == [2, 0] }
        func load(_ owner: String?, reads: Int) {
            store.showAccount(owner: owner)
            wait { !store.loadingAccount && store.account != nil }
            check(batch.counts == [2, reads])
            check(store.account?.summary.lifetimeTokens == Int64(reads) * 22000)
        }
        load("A", reads: 1)
        check(store.account?.dailyUsageBuckets?.map(\.tokens) == [12345, 5000, 900])
        for _ in 0..<8 {
            store.leaveAccount()
            check(store.account == nil && !store.loadingAccount)
            load("A", reads: 1)
        }
        batch.advance(299)
        load("A", reads: 1)
        batch.advance(1)
        load("A", reads: 2)
        batch.change(2)
        load("A", reads: 3)
        load("B", reads: 4)
        store.refresh()
        wait { !store.loadingAccount && batch.counts == [2,5] }
        batch.change(nil)
        load("B", reads: 6)
        load("B", reads: 7)
        batch.change(3)
        batch.delayNext()
        store.showAccount(owner: "C")
        wait { batch.blocked != nil }
        check(store.account == nil && store.loadingAccount)
        let initial = batch.blocked!
        store.showAccount(owner: "D")
        check(initial.cancelled)
        batch.resume.signal()
        wait { !store.loadingAccount && batch.counts == [2,9] }
        check(store.account?.summary.lifetimeTokens == 9 * 22000)
        batch.fail()
        store.refresh()
        wait { store.accountProblem != nil && !store.loadingAccount }
        check(store.account == nil)
        batch.delayNext()
        store.refresh()
        wait { batch.blocked != nil }
        batch.change(4)
        batch.resume.signal()
        wait { !store.loadingAccount && store.accountProblem != nil }
        check(store.account == nil)
        batch.delayNext()
        store.refresh()
        wait { batch.blocked != nil }
        let task = batch.blocked!
        store.close()
        check(task.cancelled && !store.loadingAccount && store.account == nil)
        batch.resume.signal()
        store.open()
        wait { !store.busy && batch.counts == [3,12] }
        check(store.account == nil)
        store.showAccount(owner: "E")
        wait { store.account?.summary.lifetimeTokens == 13 * 22000 }
        print("\(n) account history checks, 8 revisits with 0 extra reads")
        return store
    }
}
