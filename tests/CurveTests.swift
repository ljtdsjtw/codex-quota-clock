import Foundation

@MainActor
enum CurveTests {
    static func run() throws {
        var checks = 0
        func check(_ ok: Bool, line: Int = #line) {
            precondition(ok, "CurveTests.swift line \(line)")
            checks += 1
        }
        func date(_ stamp: String) -> Date { ISO8601DateFormatter().date(from: stamp)! }
        for (name, first, bins) in [
            ("Asia/Shanghai", "2026-11-01T00:00:00+08:00", 24),
            ("America/Los_Angeles", "2026-03-08T00:00:00-08:00", 23),
            ("America/Los_Angeles", "2026-11-01T00:00:00-07:00", 25),
            ("Asia/Kathmandu", "2026-11-01T00:00:00+05:45", 24),
            ("Australia/Lord_Howe", "2026-10-04T00:00:00+10:30", 24)
        ] {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: name)!
            let start = date(first), stop = cal.date(byAdding: .day, value: 1, to: start)!
            let s = Int(start.timeIntervalSince1970), e = Int(stop.timeIntervalSince1970)
            var minutes = Dictionary(uniqueKeysWithValues: stride(from: s, to: e, by: 60).map { ($0, Int64(1)) })
            minutes[s - 60] = 500
            minutes[e] = 400
            let day = TokenCurveDay(day: start, minutes: minutes, asOf: stop, calendar: cal)
            let hours = day.buckets(.hour, in: s..<e)
            check(hours.count == bins && hours.first?.start == s && hours.last?.end == e)
            for grain in TokenGrain.allCases {
                let values = day.buckets(grain, in: s..<e)
                check(values.reduce(Int64(0)) { $0 + $1.tokens } == Int64((e - s) / 60))
                check(Set(values.map(\.start)).count == values.count)
                check(values.last!.timeLabel.contains("24:00"))
            }
            let index = TokenDayIndex(minutes: minutes, asOf: stop.addingTimeInterval(-1), daysBack: 1, calendar: cal)
            check(index.dates == [start] && index.totals[start] == Int64((e - s) / 60))
            check(index.peakHour?.value == 60)
            check(TokenInspection.step(hours, from: s, forward: false) == nil)
            check(TokenInspection.step(hours, from: s, forward: true) == s + 3600)
            check(TokenInspection.step(hours, from: s + 3600, forward: false) == s)
            check(TokenInspection.step(hours, from: hours.last!.start, forward: true) == nil)
            check(TokenInspection.lookup(Double(s) + 3599.99, in: s..<e, through: e, grain: .hour) == s)
            check(TokenInspection.lookup(Double(e), in: s..<e, through: e, grain: .hour) == nil)
            check(TokenInspection.lookup(Double(e - 5), in: s..<e, through: e - 10, grain: .minute) == nil)
            check(TokenInspection.lookup(.nan, in: s..<e, through: e, grain: .minute) == nil)
            if bins == 25 {
                check(hours[1].timeLabel.contains("GMT−7") && hours[1].timeLabel.contains("GMT−8"))
                check(hours[2].timeLabel.contains("GMT−8") && hours[2].timeLabel != hours[1].timeLabel)
            }
            if bins == 23 { check(hours[1].timeLabel.contains("03:00")) }
            let partial = TokenCurveDay(day: start, minutes: minutes, asOf: start.addingTimeInterval(65), calendar: cal)
            let short = partial.buckets(.minute, in: s..<e)
            check(short.count == 2 && short[1].observedEnd == s + 65 && short[1].description.contains("截至"))
            check(partial.buckets(.hour, in: e..<(e + 3600)).isEmpty)
            let future = TokenCurveDay(day: start, minutes: minutes, asOf: start.addingTimeInterval(-1), calendar: cal)
            check(future.buckets(.hour, in: s..<e).isEmpty)
        }
        check(curveTokens(9999) == Int64(9999).formatted())
        check(curveTokens(12345).contains("1.23"))
        check(curveTokens(99999999) == "1 亿")
        check(curveTokens(Int64.max).contains("万亿"))
        let empty = try CurvePreview.fixture("empty", count: 0)
        check(ConversationMatches(history: empty, query: "").chat(nil) == nil)
        let sample = try CurvePreview.fixture("chat", count: 100)
        let first = ConversationMatches(history: sample, query: " 最终核对 ")
        check(first.rows.count == 1 && first.chat(nil)?.id == "demo-00000000")
        check(ConversationMatches(history: sample, query: "DeMo-00000099").chat(nil)?.id == "demo-00000099")
        check(ConversationMatches(history: sample, query: "no result").rows.isEmpty)
        print("\(checks) curve checks passed")
        guard CurvePreview.zone == "Asia/Shanghai" else { return }
        let history = try CurvePreview.fixture("chat", count: 10000)
        let term = "示例对话"
        let target = "demo-00009999"
        let t0 = ProcessInfo.processInfo.systemUptime
        var sum = 0
        for _ in 0..<20 {
            let filtered = history.chats.filter {
                history.name($0).localizedCaseInsensitiveContains(term) || $0.id.localizedCaseInsensitiveContains(term)
            }
            sum += filtered.first(where: { $0.id == target })?.id.count ?? 0
        }
        let t1 = ProcessInfo.processInfo.systemUptime
        let matches = ConversationMatches(history: history, query: term)
        let t2 = ProcessInfo.processInfo.systemUptime
        for _ in 0..<20 { sum -= matches.chat(target)?.id.count ?? 0 }
        let t3 = ProcessInfo.processInfo.systemUptime
        precondition(sum == 0 && matches.rows.count == 9999 && matches.chat(target)?.id == target)
        print(String(format: "10k chats, 20 selections. before %.3f ms, filter %.3f ms, indexed selection %.3f ms",
                     (t1-t0)*1000, (t2-t1)*1000, (t3-t2)*1000))
    }
}
