import Foundation
import SwiftUI

private final class LoginFixture {
    private let lock = NSLock()
    private var revision: AuthStamp?
    private var payload: Snapshot?
    private var reads = 0
    private var elapsed = 0.0
    private let origin = Date().addingTimeInterval(-6)

    func set(_ mark: AuthStamp?, next: Snapshot? = nil) {
        lock.withLock { revision = mark; payload = next; elapsed += 0.25 }
    }
    var count: Int { lock.withLock { reads } }
    var date: Date { lock.withLock { origin.addingTimeInterval(elapsed) } }
    func next(_ owner: String, _ used: Double, _ mark: AuthStamp?) -> Snapshot {
        let week = QuotaWindow(usedPercent:used, windowDurationMins:10080,
                               resetsAt:origin.timeIntervalSince1970 + 86400)
        return Snapshot(accountId:owner, rateLimits:Limit(primary:week,secondary:nil),
                        rateLimitsByLimitId:nil,loginMark:mark?.mark)
    }
    func services() -> ClockServices {
        ClockServices(read: {
            precondition(!Thread.isMainThread)
            let value = self.lock.withLock { self.reads += 1; return self.payload }
            guard let value else { throw ReadFailure.timeout }
            return value
        }, close:{}, settings:{ GuardSettings(enabled:false, interval:300) },
        isLoaded:{ false }, report:{ nil }, request:{ fatalError("guard request") },
        apply:{_,_ in fatalError("live settings")}, date:{ self.date },login:{
            precondition(!Thread.isMainThread)
            return self.lock.withLock { self.revision }
        })
    }
}

@MainActor enum LoginTests {
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let saved = WidgetData.fixtureRoot
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        WidgetData.fixtureRoot = root
        defer { WidgetData.fixtureRoot = saved; try? FileManager.default.removeItem(at:root) }
        var checks = 0
        func check(_ value: Bool, _ line: Int = #line) {
            precondition(value,"LoginTests line \(line)")
            checks += 1
        }
        func wait(_ condition: () -> Bool, _ line: Int = #line) {
            let until = Date().addingTimeInterval(3)
            while !condition() && Date() < until {
                RunLoop.main.run(until: Date().addingTimeInterval(0.004))
            }
            check(condition(),line)
        }

        let f = LoginFixture()
        let a = AuthStamp(inode:101,changedSeconds:5,changedNanos:2)
        let b = AuthStamp(inode:201,changedSeconds:5,changedNanos:2)
        let c = AuthStamp(inode:201,changedSeconds:5,changedNanos:3)
        check(a.mark != b.mark && b.mark != c.mark && a.mark.count == 64)
        let initial = f.next("first",20,a)
        let encoded = try JSONEncoder().encode(initial)
        check(!String(decoding:encoded,as:UTF8.self).contains(a.mark))
        let decoded = try JSONDecoder().decode(Snapshot.self,from:encoded)
        check(decoded.loginMark == nil)
        var rpc = try JSONSerialization.jsonObject(with:encoded) as! [String:Any]
        rpc["loginMark"] = a.mark
        let forged = try JSONDecoder().decode(Snapshot.self,from:JSONSerialization.data(withJSONObject:rpc))
        check(forged.loginMark == nil)

        let m = Model(source:f.services())
        func refresh() {
            let started = f.count
            m.refresh()
            wait { !m.fetching && f.count > started }
        }
        func restored() -> Model {
            let clock = Model(source:f.services())
            var done = false
            clock.restoreTestCache { done = true }
            wait { done }
            return clock
        }
        f.set(a,next:initial)
        refresh()
        check(m.visibleWeek != nil && m.snapshot?.loginMark == a.mark)
        f.set(a,next:f.next("first",22,a))
        refresh()
        check(m.history.points.count == 2 && WidgetData.load()?.loginMark == a.mark)
        let same = restored()
        check(same.snapshot?.accountId == nil && same.snapshot?.loginMark == a.mark)
        check(same.history.points == m.history.points)
        f.set(a)
        refresh()
        check(m.stale && m.visibleWeek != nil && m.history.points.count == 2)
        f.set(b)
        refresh()
        check(m.stale && m.problem != nil)
        check(m.visibleWeek == nil && m.snapshot == nil && m.updated == nil)
        check(m.history.owner == nil && m.history.points.isEmpty && m.changes.isEmpty)
        check(m.exportableWeek(at:f.date) == nil)
        check(restored().snapshot == nil)
        let oldCount = f.count
        for _ in 0..<30 { same.inspectTestLogin() }
        wait { !same.loginCheckPending && !same.fetching }
        check(same.visibleWeek == nil && same.history.points.isEmpty && f.count == oldCount+1)
        f.set(nil)
        check(restored().visibleWeek == nil)
        // A request that returns with the previous stamp must not publish.
        f.set(b,next:f.next("first",25,a))
        refresh()
        check(m.snapshot == nil && WidgetData.load()?.loginMark == a.mark)
        f.set(b,next:f.next("second",95,b))
        refresh()
        check(m.history.points.count == 1 && m.history.owner == WeekHistory.key("second"))
        check(m.problem == nil && m.snapshot?.loginMark == b.mark)
        check(WidgetData.load()?.loginMark == b.mark && restored().snapshot?.week?.usedPercent == 95)
        let prior = f.count
        m.inspectTestLogin()
        wait { !m.loginCheckPending }
        check(f.count == prior && m.visibleWeek != nil)
        // In-place replacement: inode and whole seconds remain unchanged.
        f.set(c)
        m.inspectTestLogin()
        wait { !m.loginCheckPending && !m.fetching }
        check(m.snapshot == nil && m.history.points.isEmpty && f.count == prior+1)
        f.set(c,next:f.next("second",96,c))
        refresh()
        check(m.history.owner == WeekHistory.key("second") && m.snapshot?.loginMark == c.mark)
        f.set(nil)
        refresh()
        check(m.snapshot == nil && m.history.points.isEmpty && m.history.owner == nil)
        // A markerless snapshot can belong to the previous owner. It may
        // populate a running app on new sampling, never a later cold start.
        f.set(nil,next:f.next("keyring-a",18,nil))
        refresh()
        check(m.snapshot?.week?.usedPercent == 18)
        check(m.history.owner == WeekHistory.key("keyring-a"))
        check(restored().snapshot == nil)
        let firstCache = WidgetData.load()!
        check(firstCache.canRestore(login:nil,opened:firstCache.synced))
        check(!firstCache.canRestore(login:nil,opened:firstCache.synced.addingTimeInterval(0.001)))
        check(!firstCache.canRestore(login:a.mark,opened:firstCache.synced))
        f.set(nil,next:f.next("keyring-b",95,nil))
        refresh()
        check(m.history.points.count == 1 && m.history.owner == WeekHistory.key("keyring-b"))
        check(m.snapshot?.week?.usedPercent == 95 && m.changes.isEmpty)
        check(restored().snapshot == nil)

        // A resident sampler may have written an older markerless record.
        // Opening the window must not adopt it or send an extra guard request.
        let service = QuotaArchive()
        let old = service.publish(f.next("keyring-b",96,nil),at:Date().addingTimeInterval(-1),fromGuard:true)
        check(!old.superseded && old.problem == nil)
        let lock = NSLock()
        var inspections = 0
        let input = ClockServices(read:{ preconditionFailure("no foreground polling") },close:{},
            settings:{ GuardSettings(enabled:true, interval:60) },isLoaded:{ true },
            report:{ lock.withLock { inspections += 1 }; return nil },
            request:{ preconditionFailure("no extra guard calls") },apply:{_,_ in preconditionFailure()})
        let background = Model(source:input)
        background.fetching = true
        background.reconcile(forceCheck:true,restart:true)
        wait { lock.withLock { inspections > 0 } && !background.fetching }
        check(background.snapshot == nil && background.history.points.isEmpty)
        let new = service.publish(f.next("keyring-c",8,nil), at:Date(),fromGuard:true)
        check(!new.superseded && new.problem == nil)
        background.resumeSampling()
        wait { background.snapshot?.week?.usedPercent == 8 }
        check(background.history.owner == WeekHistory.key("keyring-c"))
        check(background.history.points.count == 1)
        print("\(checks) login handover, stale export, cache restoration and failure checks passed")
    }
}
