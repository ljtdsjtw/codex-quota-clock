import Foundation

@MainActor
final class CreditHarness {
    var now = Date(timeIntervalSince1970: 1800000000)
    var key = "fixture"
    var saves = 0
    var reads = 0
    var denied = false
    var connection: UUID? = UUID()
    var deniedSaves: Set<Int> = []
    var removalDenied = false
    var installed = 0
    var persisted: CreditLedger?
    func linked(_ ledger: CreditLedger, grant: CreditGrant) -> CreditLedger {
        var copy = ledger
        copy.link = CreditLink(id: connection!, grantID: grant.id)
        if let index = copy.grants.firstIndex(where: { $0.id == grant.id }) {
            copy.grants[index].costs?.connection = connection
        }
        return copy
    }
    var pending: [(String, Date, Date, CheckedContinuation<Decimal, Error>)] = []
    var services: CreditServices {
        CreditServices(now: { self.now }, read: { self.reads += 1; return CreditCredential(key: self.key, connection: self.connection) },
            install: { if self.denied { throw CreditError("无法保存") }; self.key = $0; self.connection = $1; self.installed += 1 },
            remove: {
                if self.removalDenied { throw CreditError("移除失败") }
                self.key = ""
                self.connection = nil
            }, save: { next in
                self.saves += 1
                if self.deniedSaves.contains(self.saves) { throw CreditError("写入失败") }
                self.persisted = next
            },
            costs: { key, start, end in
                try await withCheckedThrowingContinuation { self.pending.append((key, start, end, $0)) }
            }, setConnected: { _ in })
    }
    func wait(_ count: Int) async {
        for _ in 0..<10000 {
            if pending.count == count { return }
            await Task.yield()
        }
        fatalError("Missing mock request")
    }
    func finish(_ amount: Decimal, index: Int = 0) {
        pending.remove(at: index).3.resume(returning: amount)
    }
    func fail() {
        pending.removeFirst().3.resume(throwing: CreditError("组织费用时段不完整，请重试。"))
    }
}

@MainActor
enum CreditStoreTests {
    static func run() async throws {
        var count = 0
        func check(_ ok: Bool, line: Int = #line) {
            precondition(ok, "CreditStoreTests.swift line \(line)")
            count += 1
        }
        let env = CreditHarness()
        let now = env.now
        var grant = CreditGrant(start: now.addingTimeInterval(-3600), expiry: now.addingTimeInterval(3600),
                                amount: 100, checked: CreditReading(amount: 60, date: now.addingTimeInterval(-200.3)))
        var ledger = CreditLedger(grants: [grant])
        let store = APICreditStore(offline: env.linked(ledger, grant: grant), connected: true, services: env.services)
        store.refresh()
        store.refresh(force: true)
        await env.wait(1)
        check(env.reads == 1 && store.syncing)
        check(env.pending[0].1 == now.addingTimeInterval(-200))
        let replace = Task { try await store.connect("new", to: grant) }
        await env.wait(2)
        env.finish(2, index: 1)
        try await replace.value
        env.finish(50)
        await Task.yield()
        check(env.key == "new" && !store.syncing && env.saves == 2)
        check(store.ledger.grants.first?.estimatedRemaining == 58)
        store.refresh(force: true)
        await env.wait(1)
        env.fail()
        await store.finishOfflineRefresh()
        check(store.problem != nil && !store.syncing && store.ledger.grants.first?.estimatedRemaining == 58)
        let bad = Task { try await store.connect("denied", to: grant) }
        await env.wait(1)
        env.denied = true
        env.finish(30)
        if case .success = await bad.result { fatalError("credential failure") }
        env.denied = false
        check(env.key == "new" && store.ledger.grants.first?.estimatedRemaining == 58)
        let older = Task { try await store.connect("older", to: grant) }
        await env.wait(1)
        let newer = Task { try await store.connect("newer", to: grant) }
        await env.wait(2)
        env.finish(5, index: 1)
        try await newer.value
        env.finish(15)
        if case .success = await older.result { fatalError("stale verification") }
        check(env.key == "newer" && store.ledger.grants.first?.estimatedRemaining == 55)
        let delayed = Task { try await store.connect("late", to: grant) }
        await env.wait(1)
        try store.disconnect()
        env.finish(9)
        if case .success = await delayed.result { fatalError("revived connection") }
        check(!store.connected && env.key.isEmpty && store.ledger.grants.first?.estimatedRemaining == nil)
        check(store.ledger.costHistory?.last?.estimatedRemaining == 55)

        env.key = "fixture"
        env.connection = UUID()
        let test = APICreditStore(offline: env.linked(ledger, grant: grant), connected: true, services: env.services)
        test.refresh()
        await env.wait(1)
        grant.checked = CreditReading(amount: 55, date: now.addingTimeInterval(-5))
        try test.saveGrant(grant, retaining: test.ledger.link)
        await env.wait(2)
        check(env.pending[1].1 == grant.anchor && test.ledger.grants.first?.costs == nil)
        env.finish(49)
        env.finish(3)
        await test.finishOfflineRefresh()
        check(test.ledger.grants.first?.estimatedRemaining == 52 && !test.syncing)
        try test.saveGrant(grant, retaining: test.ledger.link)
        check(test.ledger.grants.first?.estimatedRemaining == 52)
        grant.checked = CreditReading(amount: 40, date: now)
        try test.saveGrant(grant, retaining: test.ledger.link)
        check(test.ledger.grants.first?.costs == nil && !test.syncing)
        let fresh = Task { try await test.connect("fresh", to: grant) }
        if case .success = await fresh.result { fatalError("unverified replacement") }
        check(env.pending.isEmpty && env.key == "fixture")
        check(test.ledger.grants.first?.costs == nil && !test.syncing)
        env.now = now.addingTimeInterval(10)
        test.refresh(force: true)
        await env.wait(1)
        env.now = grant.expiry
        env.finish(5)
        await test.finishOfflineRefresh()
        test.refresh(force: true)
        check(test.ledger.grants.first?.costs == nil && !test.syncing)
        env.now = grant.start.addingTimeInterval(-10)
        test.refresh(force: true)
        check(!test.syncing && env.pending.isEmpty)
        check(grant.visible(at: grant.start).checked == nil)
        check(grant.visible(at: grant.start).remaining == nil)
        var next = CreditGrant(start: grant.expiry, expiry: grant.expiry.addingTimeInterval(2000), amount: 25)
        check((try? ledger.record(next, now: now)) == nil)
        try ledger.record(next, now: next.start)
        check(ledger.display(at: grant.expiry)?.id == next.id)
        check(ledger.display(at: grant.expiry.addingTimeInterval(-1))?.id == grant.id)
        next.start = grant.expiry.addingTimeInterval(-1)
        check((try? ledger.record(next, now: grant.expiry)) == nil)
        let entries = CreditEntry.entries(ledger: ledger, now: env.now)
        check(entries.first?.grant?.summary(at: env.now) == "尚未生效")
        check(entries.map(\.date) == Array(Set(entries.map(\.date))).sorted())
        check(entries.first(where: { $0.date == grant.expiry })?.grant?.id == next.id)
        check(entries.last?.grant?.active(at: entries.last!.date) == false)
        let start = ISO8601DateFormatter().date(from: "2026-11-01T01:30:00-07:00")!
        let stop = ISO8601DateFormatter().date(from: "2026-11-01T01:30:00-08:00")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        check(creditDate(start, calendar: cal) != creditDate(stop, calendar: cal))
        check(detailedUSD(Decimal(string: "99.996")!) == "$99.996")
        var repeated = CreditGrant(start: start, expiry: stop, amount: 10)
        check(repeated.active(at: start) && !repeated.active(at: stop) && stop.timeIntervalSince(start) == 3600)
        repeated.costs = CreditReading(amount: 4, date: start.addingTimeInterval(60), from: start.addingTimeInterval(-1))
        check(repeated.estimatedRemaining == nil)
        repeated.costs = CreditReading(amount: -2, date: start.addingTimeInterval(60), from: start)
        check(repeated.estimatedRemaining == 10)
        repeated.costs = CreditReading(amount: 12, date: start.addingTimeInterval(60), from: start)
        check(repeated.estimatedRemaining == 0)
        check(dollars(" USD 0.000005 ") == Decimal(string: "0.000005"))
        check(dollars("1.0000001") == nil && dollars("1e2") == nil && dollars("-1") == nil)
        check(dollars("$123.45") == Decimal(string: "123.45"))
        let old = Data(#"{"date":100.0,"amount":55.0}"#.utf8)
        check(try JSONDecoder().decode(CreditReading.self, from: old).from == nil)
        try await linkChecks()
        print("\(count) credit ledger, time and concurrency checks passed")
    }
}

extension CreditStoreTests {
    static func linkChecks() async throws {
        var count = 0
        func check(_ ok: Bool, line: Int = #line) {
            precondition(ok, "link check line \(line)")
            count += 1
        }
        let now = CreditHarness().now
        let original = CreditGrant(start: now.addingTimeInterval(-900), expiry: now.addingTimeInterval(900),
                                   amount: 100, checked: CreditReading(amount: 60, date: now.addingTimeInterval(-360)),
                                   costs: CreditReading(amount: 5, date: now.addingTimeInterval(-30)))
        let old = CreditLedger(grants: [original])
        let oldJSON = try JSONEncoder().encode(old)
        let migrated = try JSONDecoder().decode(CreditLedger.self, from: oldJSON)
        let env = CreditHarness()
        env.connection = nil
        let store = APICreditStore(offline: migrated, connected: true, services: env.services)
        store.start()
        store.refresh(force: true)
        await store.finishOfflineRefresh()
        check(env.reads == 0 && env.pending.isEmpty && store.boundGrant(at: now) == nil)
        check(migrated.grants[0].estimatedRemaining == 55 && migrated.display(at: now)?.remaining == 60)
        check(migrated.display(at: now)?.estimatedRemaining == nil)
        check(migrated.priorEstimates(at: now).first?.estimatedRemaining == 55)
        check(CreditEntry.entries(ledger: migrated, now: now)[0].grant?.estimatedRemaining == nil)
        var invalid = original
        invalid.id = UUID()
        if (try? await store.connect(nil, to: invalid)) != nil { fatalError("wrong grant") }
        check(env.reads == 0 && env.pending.isEmpty)

        let accepted = Task { try await store.connect(nil, to: original) }
        await env.wait(1)
        check(env.pending[0].1 == original.anchor && env.pending[0].2 == now)
        env.finish(17)
        try await accepted.value
        let bound = store.ledger
        check(bound.link?.id == env.connection && bound.link?.grantID == original.id && env.installed == 1)
        check(bound.grants.first?.costs?.connection == bound.link?.id)
        check(bound.display(at: now)?.estimatedRemaining == 43)
        check(bound.costHistory?.first?.estimatedRemaining == 55)
        check(bound.grants[0].checked == original.checked)
        let json = try JSONEncoder().encode(bound)
        check(!String(decoding: json, as: UTF8.self).contains("fixture"))
        let restored = try JSONDecoder().decode(CreditLedger.self, from: json)
        check(restored.link == bound.link && restored.costHistory == bound.costHistory)
        check(CreditEntry.entries(ledger: restored, now: now)[0].grant?.estimatedRemaining == 43)
        var wrong = bound
        wrong.grants[0].costs?.connection = UUID()
        check(wrong.display(at: now)?.estimatedRemaining == nil && wrong.display(at: now)?.remaining == 60)
        check(CreditEntry.entries(ledger: wrong, now: now)[0].grant?.estimatedRemaining == nil)

        // A surviving or externally replaced credential cannot authorize this saved scope.
        env.connection = UUID()
        store.refresh(force: true)
        await store.finishOfflineRefresh()
        check(store.ledger.link == nil && env.pending.isEmpty && store.problem != nil)
        check(store.ledger.priorEstimates(at: now).count == 2)
        check(store.ledger.display(at: now)?.remaining == 60)
        let rebound = Task { try await store.connect("replacement", to: original) }
        await env.wait(1)
        env.finish(10)
        try await rebound.value
        check(store.ledger.link != bound.link && store.ledger.display(at: now)?.estimatedRemaining == 50)

        // Invalidate the current scope before a delayed request can commit.
        store.refresh(force: true)
        await env.wait(1)
        env.removalDenied = true
        check((try? store.disconnect()) == nil)
        env.finish(59)
        await Task.yield()
        check(store.connected && store.ledger.link == nil && !store.syncing)
        check(store.ledger.priorEstimates(at: now).count == 3)
        check(store.ledger.grants[0].costs == nil && store.ledger.grants[0].checked == original.checked)
        let restarted = APICreditStore(offline: env.persisted!, connected: true, services: env.services)
        let before = env.reads
        restarted.start()
        restarted.refresh(force: true)
        check(env.reads == before && env.pending.isEmpty)
        env.removalDenied = false
        try restarted.disconnect()
        check(!restarted.connected && env.key.isEmpty)

        for stage in 1...4 {
            let io = CreditHarness()
            let ledger = io.linked(old, grant: original)
            let subject = APICreditStore(offline: ledger, connected: true, services: io.services)
            if stage == 1 { io.deniedSaves = [1] }
            if stage == 2 { io.deniedSaves = [2] }
            if stage == 3 { io.denied = true }
            if stage == 4 { io.denied = true; io.deniedSaves = [2] }
            let attempt = Task { try await subject.connect("replacement", to: original) }
            await io.wait(1)
            io.finish(25)
            if case .success = await attempt.result { fatalError("failed write accepted") }
            check(subject.ledger.grants[0].checked == original.checked)
            check(io.installed == (stage == 2 ? 1 : 0))
            check(io.pending.isEmpty)
            if stage == 1 || stage == 3 {
                check(subject.ledger.link == ledger.link)
                check(subject.ledger.display(at: now)?.estimatedRemaining == 55)
            } else {
                check(io.persisted?.link == nil && subject.ledger.link == nil)
                check(subject.ledger.display(at: now)?.estimatedRemaining == nil)
                check(io.persisted?.costHistory?.last?.estimatedRemaining == 55)
                let retry = APICreditStore(offline: io.persisted!, connected: true, services: io.services)
                retry.refresh(force: true)
                check(io.pending.isEmpty && io.reads == 0)
                io.denied = false
                io.deniedSaves = []
                let recovered = Task { try await retry.connect(nil, to: original) }
                await io.wait(1)
                io.finish(9)
                try await recovered.value
                check(retry.ledger.display(at: now)?.estimatedRemaining == 51)
                check(retry.ledger.costHistory?.count == 1)
            }
        }

        for retain in [false, true] {
            let mock = CreditHarness()
            let saved = mock.linked(old, grant: original)
            let subject = APICreditStore(offline: saved, connected: true, services: mock.services)
            var revision = original
            revision.checked = CreditReading(amount: 48, date: now.addingTimeInterval(-90))
            let stale = CreditLink(id: UUID(), grantID: original.id)
            try subject.saveGrant(revision, retaining: retain ? stale : nil)
            check(subject.ledger.link == nil && subject.ledger.costHistory?.first?.checked == original.checked)
            check(mock.reads == 0 && mock.pending.isEmpty && subject.ledger.display(at: now)?.remaining == 48)
        }

        let gate = CreditHarness()
        let ledger = gate.linked(old, grant: original)
        let edit = APICreditStore(offline: ledger, connected: true, services: gate.services)
        gate.deniedSaves = [1]
        check((try? edit.disconnect()) == nil)
        check(edit.connected && edit.ledger.link == ledger.link && !gate.key.isEmpty)
        gate.deniedSaves = []
        let stale = Task { try await edit.connect("stale", to: original) }
        await gate.wait(1)
        var revised = original
        revised.amount = 150
        try edit.saveGrant(revised)
        gate.finish(10)
        if case .success = await stale.result { fatalError("stale selection committed") }
        check(edit.ledger.link == nil && gate.installed == 0 && gate.pending.isEmpty)
        check(edit.ledger.grants[0].checked == original.checked && edit.ledger.costHistory?.first?.amount == 100)
        check((try? await edit.connect("old", to: original)) == nil)
        let timeout = Task { try await edit.connect("timeout", to: revised) }
        await gate.wait(1)
        gate.now = original.expiry
        gate.finish(3)
        if case .success = await timeout.result { fatalError("expired selection committed") }
        check(gate.installed == 0 && edit.ledger.link == nil)
        let following = CreditGrant(start: original.expiry, expiry: original.expiry.addingTimeInterval(3600), amount: 77)
        gate.now = following.start.addingTimeInterval(20)
        var periods = ledger
        try periods.record(following, now: gate.now)
        let rollover = APICreditStore(offline: periods, connected: true, services: gate.services)
        rollover.start()
        rollover.refresh(force: true)
        check(gate.reads == 0 && gate.pending.isEmpty && rollover.boundGrant(at: gate.now) == nil)
        check(rollover.ledger.grants.count == 2 && rollover.ledger.display(at: gate.now)?.remaining == nil)
        check((try? await rollover.connect(nil, to: original)) == nil)
        let explicit = Task { try await rollover.connect(nil, to: following) }
        await gate.wait(1)
        check(gate.pending[0].1 == following.start)
        gate.finish(3)
        try await explicit.value
        check(rollover.ledger.display(at: gate.now)?.estimatedRemaining == 74)
        check(rollover.ledger.grants.count == 2 && rollover.ledger.costHistory?.first?.estimatedRemaining == 55)
        check(rollover.ledger.grants.last?.checked == original.checked)
        print(count, "link and recovery checks passed")
    }
}
