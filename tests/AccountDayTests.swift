import SwiftUI

@MainActor enum AccountDayTests {
    typealias Day = AccountTokenHistory.Day

    static func make(_ rows: [(String, Int64)]?, peak: Int64? = nil,
                     total: Int64? = 70_000_000) throws -> AccountTokenHistory {
        try AccountTokenHistory(
            dailyUsageBuckets: rows?.map { Day(startDate: $0.0, tokens: $0.1) },
            summary: .init(lifetimeTokens: total, peakDailyTokens: peak)).validated()
    }

    static func run() throws {
        var n = 0
        func check(_ ok: Bool, _ line: Int = #line) {
            precondition(ok, "Account days line \(line)")
            n += 1
        }
        let a = "2026-12-12", b = "2026-11-15"
        check(try make(nil).dateLabel == "未提供日报")
        check(try make([]).dateLabel == "暂无日报")
        let missing = try make([("", 8)])
        check(missing.dateLabel == "日期待核" && missing.summary.lifetimeTokens == 70_000_000)
        let mixed = try make([(a, 10), (a,5), (b,15), ("2026-02-29",4)])
        check(mixed.dailyUsageBuckets?.map(\.startDate) == [a,b])
        check(mixed.dailyUsageBuckets?.map(\.tokens) == [15,15])
        check(mixed.unknownDates.count == 1 && mixed.dateLabel == "最近可读日期 " + a)
        check(mixed.peakReading.tokens == nil && mixed.peakReading.detail == "")
        let duplicate = try mixed.validated()
        check(duplicate.unknownDates.count == 1 && duplicate.dailyUsageBuckets?[0].parts == [10,5])
        check(try make([(a, 37), (a,37)]).dailyUsageBuckets?.first?.tokens == 74)
        let several = try make([(a,7),(b,14),(a,7)],peak:14)
        check(several.dateLabel == "最新日报 " + a)
        check(several.peakReading.detail == "2 天并列" && several.peakReading.title == "账户日峰值")
        let summary = try make([(a, 7),(b,14)],peak:7_000_000_000)
        check(summary.peakReading.detail == "" && summary.peakReading.tokens == 7_000_000_000)
        let computed = try make([(a,15),(b,31)])
        check(computed.peakReading.title == "列表最高值" && computed.peakReading.detail == b)
        check(try make([(a,0)]).peakReading.detail.isEmpty)
        let saturated = try make([(a,.max), (b,.max),(b,1)])
        check(saturated.dailyUsageBuckets?[0].overflow == false)
        check(saturated.dailyUsageBuckets?[1].overflow == true)
        check(saturated.dailyUsageBuckets?[1].value.first == ">")
        check(saturated.dailyUsageBuckets?.sorted(by: Day.higher).first?.startDate == b)
        check(saturated.peakReading.tokens == nil)
        let negative = try? make([(a,-1)])
        check(negative == nil)
        let bad = ["0000-01-02", "2026-9-01", "2026-09-2", "2025-02-29", "2024-02-30",
                   "2026-12-17T03:00:00Z", "2026/12/17", "２０２６-01-01", "2026-01-01 ",
                   "-026-12-12","0000-00-00","2026-00-00","2026-12-00","9999-13-02"]
        for label in bad { check(!Day.valid(label)) }
        check(Day.valid("0001-01-01") && Day.valid("9999-12-31"))
        // Use Foundation as an independent Gregorian oracle over one 400-year cycle.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        for year in 2000...2399 {
            for month in 1...12 {
                let start = calendar.date(from: DateComponents(year: year, month: month, day: 1))!
                let count = calendar.range(of: .day, in: .month, for: start)!.count
                let prefix = "\(year)-" + (month < 10 ? "0" : "") + "\(month)-"
                check(Day.valid(prefix + "\(count)"))
                check(!Day.valid(prefix + "\(count+1)"))
            }
        }
        var generator: UInt64 = 19070
        func dice(_ bound: Int) -> Int {
            generator = generator &* 6364136223846793005 &+ 1
            return Int((generator >> 24) % UInt64(bound))
        }
        for _ in 0..<200 {
            var expected = [String: Int64]()
            var events = [(String, Int64)]()
            for _ in 0...dice(180) {
                let key = "2026-09-" + String(10+dice(21))
                let tokens = Int64(dice(1_000_000))
                expected[key, default: 0] += tokens
                events.append((key,tokens))
            }
            let rows = try make(events).dailyUsageBuckets!
            check(rows.map(\.startDate) == expected.keys.sorted(by: >))
            check(rows.allSatisfy { expected[$0.startDate] == $0.tokens })
            check(rows.map(\.tokens).reduce(0,+) == events.map(\.1).reduce(0,+))
            let ordered = rows.sorted(by: Day.higher)
            check(ordered.map(\.tokens) == expected.values.sorted(by: >))
        }
        print("\(n) account day checks including 400 Gregorian years and 200 grouped datasets")
    }

    // Read the actual rendered fill, including the conditional detail control.
    // This catches cases where identical totals were given different plot widths.
    static func checkTiedBars() throws {
        let url = OfflinePreview.directory.appendingPathComponent("daily-ties.png")
        let image = NSBitmapImageRep(data: try Data(contentsOf: url))!
        let scale = CGFloat(image.pixelsWide) / 650
        func tinted(_ x: Int, _ y: Int) -> Bool {
            guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return color.greenComponent - color.redComponent > 0.16
        }
        var lengths: [Int] = []
        var previous = -20
        let x = Int(118 * scale)
        for y in 0..<image.pixelsHigh where tinted(x, y) {
            var left = x, right = x
            while left > 0 && tinted(left-1,y) { left -= 1 }
            while right + 1 < image.pixelsWide && tinted(right+1,y) { right += 1 }
            let width = right - left + 1
            if CGFloat(width) < 70 * scale { continue }
            if y > previous + 1 { lengths.append(width) }
            else { lengths[lengths.count - 1] = max(lengths.last!, width) }
            previous = y
        }
        lengths.sort(by: >)
        precondition(lengths.count == 3 && abs(lengths[0] - lengths[1]) <= 1, "\(lengths)")
        precondition(abs(Double(lengths[2]) / Double(lengths[0]) - 8.0 / 15) < 0.012)
        print("Daily rendered bars (15, 15, 8): \(lengths) px")
    }

    static func preview() throws {
        let a = "2026-12-12", b = "2026-12-11"
        let normal = try make([(a,10),(a,5),(b,15),("2026-12-10",0),("2026-12-09",8)], peak: 15)
        let broken = try make([(a,0), (b,84), ("2026-02-29",1),("2026-7-1",8)], peak:7_000_000_000)
        let large = try make([(a,.max),(a,90),(b,0),("2026-12-10",.max)],total: .max)
        for (name, value, scheme) in [("daily-ties",normal,ColorScheme.dark), ("daily-other",broken,.light),
                                       ("daily-overflow",large,.dark), ("daily-missing",try make(nil),.light),
                                       ("daily-empty",try make([]),.dark)] {
            let store = TokenHistoryStore()
            store.previewAccount(value, at: ISO8601DateFormatter().date(from:"2026-12-15T06:02:00Z")!)
            try OfflinePreview.save(AccountTokenDays(store: store).padding(20)
                .frame(width:650, height:390, alignment:.topLeading)
                .background(Color(nsColor:.windowBackgroundColor)), name,scheme)
        }
        try checkTiedBars()
        let dated = [875,1402,31,710,615,230,185,1590,1,0,965,500,2100,845,280,1160,950,22,110,980]
        let stores = TokenHistoryStore()
        let dates = dated.enumerated().map { ("2026-12-\(10 + $0.offset)", Int64(100 * $0.element)) }
        let group = dates + [("2026-12-12",17000),("2026-12-12",9000)]
        let report = try make(group, peak:210000, total:8132800)
        stores.previewAccount(report, at:ISO8601DateFormatter().date(from:"2026-12-29T10:15:00Z")!)
        for high in [false,true] {
            try OfflinePreview.save(AccountTokenDays(store:stores,byUsage:high).padding(20)
                .frame(width:650,height:390,alignment:.topLeading)
                .background(Color(nsColor:.windowBackgroundColor)), high ? "daily-high" : "daily-recent", high ? .dark : .light)
        }
        try OfflinePreview.save(AccountReadings(heading:"2026-12-12 · 3 条读数",
            entries:[("第 1 条",3100),("第 2 条",17000),("第 3 条",9000)])
            .background(Color(nsColor:.windowBackgroundColor)), "daily-readings",.light)
    }
}
