import SwiftUI

// The same Model receives foreground replies and files written by the
// simulated guard. No app-server, guard, notification daemon or user files.
private final class AlertSource {
    private let lock = NSLock()
    private var provider = false
    private var calls = 0
    private var requests = 0
    private var backgroundReads = 0
    private var values = [20.0,90.0,90.0,100.0,100.0,0.0]
    var counts: [Int] { lock.withLock { [calls,requests,backgroundReads] } }
    func change(_ enabled: Bool) { lock.withLock { provider = enabled } }

    func service() -> ClockServices {
        ClockServices(read: {
            let used: Double = self.lock.withLock {
                self.calls += 1
                return self.values.removeFirst()
            }
            return self.sample(used)
        },close:{},settings:{
            .init(enabled:self.lock.withLock { self.provider },interval:300)
        },isLoaded:{ self.lock.withLock { self.provider } },report:{
            self.lock.withLock { self.backgroundReads += 1 }
            return nil
        },request:{ self.lock.withLock { self.requests += 1 } },apply:{ _,_ in preconditionFailure() })
    }

    func sample(_ used: Double) -> Snapshot {
        let reset = Date().timeIntervalSince1970 + 3600
        let week = QuotaWindow(usedPercent:used,windowDurationMins:10080,resetsAt:reset)
        let short = QuotaWindow(usedPercent:used,windowDurationMins:300,resetsAt:reset)
        return .init(accountId:"fixture",rateLimits:.init(primary:short,secondary:week),rateLimitsByLimitId:nil)
    }
}

@MainActor enum AlertIntegration {
    static func run() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:false)
        WidgetData.fixtureRoot = tmp
        defer {
            WidgetData.fixtureRoot = nil
            try? FileManager.default.removeItem(at:tmp)
        }
        func wait(_ ready: () -> Bool, _ line: Int = #line) {
            let deadline = Date().addingTimeInterval(5)
            while !ready() && Date()<deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.005)) }
            precondition(ready(),"AlertIntegration.swift line \(line)")
        }
        let source = AlertSource()
        let sink = AlertSink()
        sink.saved = .init(week:10,short:5,recovery:.both)
        let alerts = sink.controller()
        alerts.refreshAccess()
        let model = Model(source:source.service(),alerts:alerts)
        func refresh(_ used: Double, _ expected: Int) {
            model.refresh()
            wait { !model.fetching }
            precondition(model.snapshot?.week?.usedPercent == used && sink.messages.count == expected)
        }
        model.reconcile(forceCheck:true,restart:true)
        wait { !model.fetching && model.snapshot?.week?.usedPercent == 20 }
        precondition(sink.messages.isEmpty)
        refresh(90,1)
        refresh(90,1)
        let archive = QuotaArchive()
        func background(_ value: Double, _ expected: Int) {
            let before = source.counts[2]
            let date = Date()
            let output = archive.publish(source.sample(value),at:date,fromGuard:true)
            precondition(output.problem == nil && !output.superseded)
            model.reconcile(forceCheck:true,restart:true)
            wait { source.counts[2] > before && model.updated.map { abs($0.timeIntervalSince(date)) < 0.001 } == true }
            precondition(model.serviceLoaded && !model.fetching && sink.messages.count == expected)
        }
        source.change(true)
        background(95,2)
        background(95,2)
        background(100,2)
        background(0,3)
        precondition(sink.messages[2].title == "周额度已恢复，剩余 100%")
        precondition(sink.messages[2].body == "5 小时额度已恢复，剩余 100%")
        source.change(false)
        model.reconcile(forceCheck:true,restart:true)
        wait { !model.serviceLoaded && !model.fetching && model.snapshot?.week?.usedPercent == 100 }
        precondition(sink.messages.count == 4)
        refresh(100,4)
        refresh(0,5)
        precondition(source.counts == [6,0,4] && sink.requests == [false] && sink.writes == 0)
        print("Alert integration: 6 foreground samples, 4 guard samples, 5 messages, 0 extra requests")
        for (name,scheme) in [("light",ColorScheme.light),("dark",ColorScheme.dark)] {
            let io = AlertSink()
            let panel = io.controller()
            if scheme == .light {
                try OfflinePreview.save(QuotaAlertPanel(alerts:panel).background(Color(nsColor:.windowBackgroundColor)),
                                        "alerts-default",scheme)
                precondition(io.requests.isEmpty)
                io.permission = .denied
                panel.set(sink.saved)
                try OfflinePreview.save(QuotaAlertPanel(alerts:panel).background(Color(nsColor:.windowBackgroundColor)),
                                        "alerts-denied",scheme)
                precondition(!panel.rules.enabled)
                io.permission = .allowed
            }
            panel.set(.init(week:10, recovery:.init(short:true), renewal:.init(week:true)))
            precondition(panel.rules == io.saved && io.saved.renewal.week && !io.saved.renewal.short)
            try OfflinePreview.save(QuotaAlertPanel(alerts:panel).background(Color(nsColor:.windowBackgroundColor)),
                                    "alerts-" + name,scheme)
        }
    }
}
