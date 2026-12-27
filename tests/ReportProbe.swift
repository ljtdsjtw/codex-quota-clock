import Foundation
import Darwin

// Standalone test executable. All default reads must resolve inside this fixture.
@main enum ReportProbe {
    static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        guard let path = ProcessInfo.processInfo.environment["REPORT_ROOT"] else { exit(70) }
        WidgetData.fixtureRoot = URL(fileURLWithPath:path,isDirectory:true)
        if CommandLine.arguments.dropFirst().first != "--self-test" {
            exit(QuotaReport.run(CommandLine.arguments.dropFirst(),read:{
                // Only our temporary JSONL peer, even if a test unexpectedly
                // attempts a live read. Never use executable discovery here.
                let peer = URL(fileURLWithPath:path).deletingLastPathComponent().appendingPathComponent("report-peer")
                let reader = Reader(executable:peer.path,timeout:1)
                defer { reader.close() }
                return try reader.read()
            }))
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let owner = String(repeating:"c",count:64)
        var count = 0
        func check(_ value: Bool, _ line: Int = #line) {
            precondition(value,"ReportProbe line \(line)")
            count += 1
        }
        func report(used: Double, stop: Int, age: Double = 0, reset: Double = 3600) throws -> QuotaReport.Report {
            let settings = QuotaReport.Options(["--quota-json","--stdin","--stop-at",String(stop)])!
            let week = QuotaWindow(usedPercent:used,windowDurationMins:10080,resetsAt:now.timeIntervalSince1970+reset)
            let item = WidgetData(week:week,synced:now.addingTimeInterval(-age),monthly:600,owner:owner)
            return QuotaReport.evaluate(try JSONEncoder().encode(item), at:now, options:settings,loginMark:nil)
        }
        for n in 0...100 {
            let line = Double(100-n)
            for point in [line.nextDown,line,line.nextUp] where (0...100).contains(point) {
                let r = try report(used:point,stop:n)
                check(r.status == "ok")
                check(r.exitCode == (point >= line ? 1 : 0))
                check(r.decision == (point >= line ? "stop" : "above"))
            }
        }
        for age in [-0.5,0,119.999,120,120.001,300] {
            let r = try report(used:95,stop:5,age:age)
            check(r.status == (age < 0 ? "invalid" : (age <= 120 ? "ok" : "stale")))
        }
        for seconds in [-1.0,0,0.001] {
            let r = try report(used:0,stop:5,age:10,reset:seconds)
            check(r.status == (seconds > 0 ? "ok" : "expired"))
        }
        print("\(count) report checks for 101 thresholds, exact neighbors, age and reset boundaries")
    }
}
