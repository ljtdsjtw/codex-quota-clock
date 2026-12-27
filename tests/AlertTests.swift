import Foundation

final class AlertSink {
    var saved = QuotaAlertRules()
    var permission = QuotaAlertAccess.allowed
    var requests = [Bool]()
    var writes = 0
    var messages = [QuotaAlert.Message]()
    var hold = false
    var success = true
    var pending: ((QuotaAlertAccess) -> Void)?

    func controller() -> QuotaAlerts {
        QuotaAlerts(io:QuotaAlertIO(load:{ self.saved },save:{ self.saved = $0; self.writes += 1 },
            access:{ request,done in
                self.requests.append(request)
                if self.hold { self.pending = done } else { done(self.permission) }
            },deliver:{ message,done in
                self.messages.append(message)
                done(self.success)
            }))
    }
}

enum AlertTests {
    private struct LegacyRules: Codable, Equatable {
        let week: Int?
        let short: Int?
        let recovery: Bool
    }

    static func verifyUpdates() throws {
        let levels: [Int?] = [nil] + QuotaAlertRules.levels.map(Optional.some)
        var migrated = 0
        for week in levels {
            for short in levels {
                for enabled in [false,true] {
                    let old = LegacyRules(week: week, short: short, recovery: enabled)
                    let data = try JSONEncoder().encode(old)
                    let rules = try JSONDecoder().decode(QuotaAlertRules.self, from: data)
                    precondition(rules == .init(week: week, short: short, recovery: enabled ? .both : .init()))
                    let restored = try JSONDecoder().decode(LegacyRules.self, from: JSONEncoder().encode(rules))
                    precondition(old == restored)
                    migrated += 1
                }
            }
        }
        precondition(migrated == 162)
        let distinct = QuotaAlertRules(recovery:.init(short:true), renewal:.init(week:true))
        let fallback = try JSONDecoder().decode(LegacyRules.self, from: JSONEncoder().encode(distinct))
        precondition(!fallback.recovery)
        for text in [#"{"recovery":"yes"}"#, #"{"recovery":true,"renewedWindows":null}"#,
                     #"{"recoveredWindows":{"week":true}}"#, "{}"] {
            precondition((try? JSONDecoder().decode(QuotaAlertRules.self, from: Data(text.utf8))) == nil)
        }
        let sink = AlertSink()
        let controller = sink.controller()
        sink.permission = .denied
        controller.set(.init(renewal:.init(week:true)))
        precondition(!controller.rules.enabled && sink.writes == 0)
        sink.permission = .allowed
        controller.set(.init(recovery:.init(short:true)))
        precondition(sink.requests == [true,true] && sink.writes == 1)
        controller.set(distinct)
        precondition(sink.requests == [true,true,true] && sink.writes == 2)
        controller.set(.init(renewal:.init(week:true)))
        controller.set(.init())
        precondition(sink.requests.count == 3 && sink.writes == 4 && !sink.saved.enabled)
        print("Migration: 162 legacy combinations preserved. Independent permissions and downgrade checked")
    }

    static func verifyBoundaries() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let rules = QuotaAlertRules(week:5, short:5, recovery:.both, renewal:.both)
        var count = 0
        for minutes in [300, 10080] {
            let span = Double(minutes * 60)
            func row(_ usage: Double, _ end: Double) -> QuotaWindow {
                .init(usedPercent:usage, windowDurationMins:minutes, resetsAt:start.timeIntervalSince1970+end)
            }
            var tracker = QuotaAlertTracker()
            func read(_ t: Double, _ rows: [QuotaWindow], owner: String = "A", plan: String = "one",
                      lag: Double = 0, expecting expected: [QuotaAlert.Kind] = []) {
                let date = start.addingTimeInterval(t)
                let events = tracker.observe(owner:owner,plan:plan,windows:rows,at:date,
                                             now:date.addingTimeInterval(lag),rules:rules)
                precondition(events.map(\.kind) == expected, "Boundary \(minutes) \(t) \(expected) got \(events)")
                count += 1
            }
            func initial(_ used: Double = 20) {
                tracker = QuotaAlertTracker()
                read(-120, [row(used,0)])
            }
            initial()
            read(-1,[row(0,span)]) // schedule moved before the old boundary
            initial()
            read(0,[row(0,span-301)]) // previous cycle was pushed back
            initial()
            read(0,[row(0,span-300)],expecting:[.renewed])
            read(10,[row(0,span)])
            read(20,[row(0,span+1)])
            initial()
            read(0,[])
            read(1,[row(0,span),row(1,span)])
            read(2,[row(101,span)])
            read(3,[row(0,span)],lag:301)
            read(4,[row(37,span)],expecting:[.renewed]) // use already resumed
            read(4,[row(0,span)])
            initial()
            read(0,[row(0,span)],owner:"B")
            initial()
            read(0,[row(0,span)],plan:"two")
            initial()
            read(span,[row(0,span*2)]) // previous sample older than a full period
            initial(100)
            read(0,[row(5,span)],expecting:[.recovered]) // renewal coalesced with recovery
            initial()
            read(0,[row(95,span)],expecting:[.low]) // low balance takes priority
            read(1,[row(96,span)])
            initial(100)
            read(-1,[row(5,0)],expecting:[.recovered])
            read(0,[row(0,span)],expecting:[.renewed])
        }
        let sink = AlertSink()
        sink.saved = .init(recovery:.init(short:true), renewal:.init(week:true))
        let alerts = sink.controller()
        alerts.refreshAccess()
        func sample(_ offset: Int, _ used: Double) {
            let now = start.addingTimeInterval(Double(offset))
            let windows = [300,10080].map { duration in
                QuotaWindow(usedPercent:used,windowDurationMins:duration,
                    resetsAt:start.timeIntervalSince1970 + (offset < 0 ? 0 : Double(duration * 60)))
            }
            alerts.accept(owner:"one",plan:"test",windows:windows,at:now,now:now)
        }
        sample(-20, 15)
        sample(-1, 100)
        precondition(sink.messages.isEmpty)
        sample(0, 3)
        sample(1, 3)
        precondition(sink.messages.count == 1)
        precondition(sink.messages[0].title == "周额度已重置，剩余 97%")
        precondition(sink.messages[0].body == "5 小时额度已恢复，剩余 97%")
        print("Boundary checks:", count, "observations, simultaneous week reset and 5h recovery merged")
    }

    static func run() throws {
        try verifyUpdates()
        verifyBoundaries()
        var n = 0
        func check(_ value: Bool, _ line: Int = #line) {
            precondition(value,"AlertTests.swift line \(line)")
            n += 1
        }
        let start = Date(timeIntervalSince1970:1_800_000_000)
        func time(_ offset: Double) -> Date { start.addingTimeInterval(offset) }
        func row(_ used: Double, _ minutes: Int = 10080, _ reset: Double = 5000) -> QuotaWindow {
            .init(usedPercent:used,windowDurationMins:minutes,resetsAt:time(reset).timeIntervalSince1970)
        }
        let settings = QuotaAlertRules(week:10,short:5,recovery:.both)
        let raw = try JSONEncoder().encode(settings)
        check(try JSONDecoder().decode(QuotaAlertRules.self,from:raw) == settings)
        check(!QuotaAlertRules(week:101).valid && !QuotaAlertRules(short:-1).valid)
        let sink = AlertSink()
        let alerts = sink.controller()
        func receive(_ at: Double, _ windows: [QuotaWindow], owner: String? = "one",
                     plan: String = "plus", lag: Double = 0) {
            alerts.accept(owner:owner,plan:plan,windows:windows,at:time(at),now:time(at+lag))
        }
        alerts.refreshAccess()
        receive(0,[row(12),row(25,300)])
        check(!alerts.rules.enabled && sink.writes == 0 && sink.requests.isEmpty && sink.messages.isEmpty)
        alerts.set(.init(week:99))
        check(sink.requests.isEmpty)
        sink.permission = .denied
        alerts.set(settings)
        check(alerts.access == .denied && !alerts.rules.enabled && sink.writes == 0)
        sink.permission = .allowed
        alerts.refreshAccess()
        check(alerts.access == .allowed && sink.requests == [true,false])
        sink.hold = true
        alerts.set(settings)
        alerts.set(.init(week:10))
        alerts.refreshAccess()
        check(alerts.pending && !alerts.rules.enabled && sink.writes == 0 && sink.requests == [true,false,true])
        sink.pending?(.allowed)
        sink.hold = false
        check(!alerts.pending && alerts.rules == settings && sink.writes == 1)
        receive(1,[row(89.999),row(94.999,300)])
        check(sink.messages.isEmpty)
        receive(2,[row(95,300),row(90)])
        check(sink.messages.count == 1 && sink.messages[0].title == "周额度剩余 10%")
        check(sink.messages[0].body == "5 小时额度剩余 5%")
        for i in 3...102 { receive(Double(i),[row(90),row(95,300)]) }
        receive(103,[row(89),row(94,300)])
        receive(104,[row(91,10080,6000),row(96,300,5500)])
        check(sink.messages.count == 1)
        receive(105,[row(100),row(100,300)])
        receive(106,[])
        receive(107,[row(101),row(-1,300)])
        receive(108,[row(0,300,1)])
        receive(109,[row(0)],lag:301)
        receive(110,[row(0)],lag:-1)
        receive(104,[row(0),row(0,300)],lag:6)
        check(sink.messages.count == 1)
        receive(111,[row(100),row(0,300)])
        check(sink.messages.count == 2 && sink.messages[1].title == "5 小时额度已恢复，剩余 100%")
        receive(112,[row(0)])
        check(sink.messages.count == 3 && sink.messages.last?.title == "周额度已恢复，剩余 100%")
        receive(113,[row(98),row(100,300)])
        check(sink.messages.count == 4)
        receive(114,[row(0,300)],owner:"two")
        receive(115,[row(100,300)],owner:nil)
        receive(116,[row(0,300)])
        receive(117,[row(100,300)],plan:"team")
        receive(118,[row(0,300)])
        check(sink.messages.count == 4)
        alerts.clearAccount()
        receive(119,[row(100,300)])
        check(sink.messages.count == 4)
        let saved = sink.controller()
        saved.refreshAccess()
        saved.accept(owner:"one",plan:"plus",windows:[row(0,300)],at:time(120),now:time(120))
        check(saved.rules == settings && sink.messages.count == 4 && sink.requests.last == false)
        sink.success = false
        receive(121,[row(0,300)])
        check(alerts.failed && sink.messages.count == 5 && sink.requests.last == false)
        receive(122,[row(0,300)])
        check(sink.messages.count == 5)
        alerts.retryAccess()
        check(!alerts.failed)
        sink.hold = true
        alerts.refreshAccess()
        let count = sink.requests.count
        alerts.set(.init())
        sink.pending?(.denied)
        check(!sink.saved.enabled && sink.requests.count == count && alerts.access == .unknown)
        receive(123,[row(100,300)])
        receive(124,[row(0,300)])
        check(sink.messages.count == 5)

        // Compare unrounded readings on both sides of every threshold.
        var readings = 0
        for duration in [300,10080] {
            for limit in QuotaAlertRules.levels {
                let prefs = duration == 300 ? QuotaAlertRules(short:limit) : QuotaAlertRules(week:limit)
                let boundary = 100.0 - Double(limit)
                let points = [0.0, boundary-0.01, boundary, min(100,boundary+0.01), 100.0]
                for from in points {
                    for to in points {
                        var tracker = QuotaAlertTracker()
                        func read(_ seconds: Double, _ value: Double) -> [QuotaAlert] {
                            readings += 1
                            return tracker.observe(owner:"same",plan:nil,windows:[row(value,duration)],
                                at:time(seconds),now:time(seconds),rules:prefs)
                        }
                        check(read(0,from).isEmpty)
                        let events = read(1,to)
                        check(events.count == (from < boundary && to >= boundary ? 1 : 0))
                        check(events.allSatisfy { $0.kind == .low && $0.minutes == duration })
                        check(read(2,to).isEmpty)
                    }
                }
            }
        }
        var tracker = QuotaAlertTracker()
        func replay(_ seconds: Double, _ windows: [QuotaWindow]) -> [QuotaAlert] {
            tracker.observe(owner:"test",plan:nil,windows:windows,at:time(seconds),now:time(seconds),
                            rules:QuotaAlertRules(week:0,short:0,recovery:.both))
        }
        check(replay(1,[row(40),row(45,300)]).isEmpty)
        check(replay(2,[row(100),row(100,300)]).count == 2)
        check(replay(3,[row(0,300),row(100,300)]).isEmpty)
        check(replay(4,[row(0,60)]).isEmpty)
        check(replay(5000,[row(0),row(0,300)]).isEmpty)
        check(replay(5001,[row(0,10080,10000),row(0,300,10000)]).map(\.kind) == [.recovered,.recovered])
        check(replay(5002,[row(100,10080,10000),row(100,300,10000)]).count == 2)
        check(replay(24000,[row(0,300,25000)]).isEmpty)
        check(replay(5,[row(0)]).isEmpty)
        print("Alert sweep:",readings,"observations across",QuotaAlertRules.levels.count,"levels and 2 windows")
        print("Alert tests:",n,"checks passed, permissions and deliveries simulated")
    }
}
