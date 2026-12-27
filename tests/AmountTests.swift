import Foundation

enum AmountTests {
    static func run() {
        var n = 0
        func check(_ value: Bool, _ line: Int = #line) {
            precondition(value, "AmountTests.swift line \(line)")
            n += 1
        }
        for (value, number) in [("0.00", 0.0), ("￥１，２３４．５０", 1234.5), ("¥ 690 元", 690),
                ("人民币 1,000,000.00", 1000000), ("RMB 1,200", 1200), ("CNY 20.05", 20.05),
                ("  33.1 \n", 33.1), ("0.01", 0.01), ("００６８．０９ 元", 68.09)] {
            check(AmountField.monthly(value) == number)
        }
        for candidate in ["1e3", "0x1p2", "NaN", "inf", "$99", "US$200", "1,23", "1,2,3", "01,234", "0,001",
                          " 1 000 ", "-0", "-1", "1,000,000.01", "CNY", "12.001", "12.0.1", "1.23元2", ".",
                          "￥", "", " ", "12,345.678", "2.99\n3.99", "¥ ¥22.22", "12,", ",1", ",", ".00",
                          "1.000,23", "¥1.23.00", "+12", "1.2.3.4", "100USD", "¥1$2", "US$ 2.30",
                          String(repeating: "0", count: 2048)] {
            check(AmountField.monthly(candidate) == nil)
        }
        for i in 0...1000 {
            let value = Double(i * 99743) / 100
            check(AmountField.monthly(Cost.cny(value)) == value)
        }
        for text in ["USD 1,200.000005", "ＵＳ＄１，２００．０００００５", "＄1200.000005"] {
            check(AmountField.creditUSD.parse(text) == Decimal(string: "1200.000005"))
        }
        for text in ["1.0000001", "¥2", "3元", "RMB 2", "CNY 2", "1,20.12", "$00,001", "1e-2",
                     "10000000000", "-0.00", "1..2", "USD 1.5€", "2.00\n3.50", "USD.3"] {
            check(AmountField.creditUSD.parse(text) == nil)
        }
        check(Cost.cny(Cost.weekly(520)) == "¥120.00")
        check(Cost.cny(Cost.weekly(520) * 0.23) == "¥27.60")
        let week = QuotaWindow(usedPercent: 50, windowDurationMins: 10080, resetsAt: 1800000000)
        for invalid in [Double.nan, .infinity, -1, 1_000_000.01] {
            check(week.feeClock(monthly: invalid) == nil)
        }
        check(week.feeClock(monthly: 0)?.total == 0)
        check(week.feeClock(monthly: 520)?.total == 120)
        check(QuotaWindow(usedPercent: 0, windowDurationMins: 300, resetsAt: 100).feeClock(monthly: 1) == nil)
        check(QuotaWindow(usedPercent: 0, windowDurationMins: 10080, resetsAt: .nan).feeClock(monthly: 1) == nil)
        print("\(n) amount input checks passed")
    }
}
