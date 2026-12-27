import Foundation

private final class RetryFixture {
    let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1800000000)
    private var calls: [Int] = []
    var requests: Int { lock.withLock { calls.count } }
    var sent: Int { lock.withLock { calls.last ?? -1 } }
    func advance(_ seconds: Double) { lock.withLock { time.addTimeInterval(seconds) } }

    func make() -> HistorySources {
        HistorySources(local: { _, prior in
            self.lock.lock()
            defer { self.lock.unlock() }
            self.calls.append(prior.count)
            let call = self.calls.count
            if call < 3 || call == 5 || call == 7 { throw QuotaError("fixture failure") }
            let transient = call == 3
            let reply: [String: Any] = [
                "home": "fixture", "files": [:], "chosen": [:], "names": [:],
                "directories": transient ? ["missing":100] : [:],
                "issues": transient || call == 8 ? ["partial"] : [], "retry": transient
            ]
            return try JSONSerialization.data(withJSONObject: reply)
        }, account: { _ in fatalError("no real API") }, login: { fatalError("no real login") },
           date: { self.lock.withLock { self.time } })
    }
}

@MainActor enum RecoveryTests {
    static func run() {
        var n = 0
        func check(_ ok: Bool, _ line: Int = #line) {
            precondition(ok, "RecoveryTests line \(line)")
            n += 1
        }
        var retry = HistoryRetry()
        var date = Date(timeIntervalSince1970: 1800000000)
        check(!retry.due(at: date))
        for interval in [60.0,120,240,300,300,300] {
            retry.recordFailure(at: date)
            check(retry.delay == interval)
            check(!retry.due(at: date))
            check(!retry.due(at: date.addingTimeInterval(interval - 0.01)))
            check(retry.due(at: date.addingTimeInterval(-2)))
            date.addTimeInterval(interval)
            check(retry.due(at: date))
        }
        let fixture = RetryFixture()
        let store = TokenHistoryStore(sources: fixture.make())
        func finish(_ count: Int, _ line: Int = #line) {
            let until = Date().addingTimeInterval(3)
            while (store.busy || store.checkingFixture), Date() < until {
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
            check(!store.busy && fixture.requests == count, line)
        }
        func tick(_ seconds: Double, _ count: Int, _ line: Int = #line) {
            fixture.advance(seconds)
            for _ in 0..<20 { store.checkFixtureFiles() }
            finish(count, line)
        }
        store.open()
        finish(1)
        check(store.problem != nil && store.history == nil && fixture.sent == 2)
        tick(59,1)
        tick(1,2)
        tick(119,2)
        tick(1,3)
        check(store.problem == nil && store.history?.retrySuggested == true)
        check(store.history?.sourcesChanged(selected: nil, checkAll: false) == true)
        tick(60,3)
        tick(60,3)
        tick(119,3)
        tick(1,4)
        check(store.history?.issues.isEmpty == true && fixture.sent > 2)
        let lastGood = store.updated
        tick(1800,4)
        store.refresh()
        finish(5)
        check(store.updated == lastGood && store.problem != nil && store.history != nil)
        tick(59,5)
        tick(1,6)
        check(store.problem == nil && fixture.sent == 2)
        store.refresh()
        finish(7)
        store.refresh()
        finish(8)
        check(store.history?.issues == ["partial"] && store.history?.retrySuggested == false)
        tick(1800,8)
        store.close()
        tick(1800,8)
        print("\(n) recovery checks: bounded retries, clean rescan, retained readings and closure")
    }
}
