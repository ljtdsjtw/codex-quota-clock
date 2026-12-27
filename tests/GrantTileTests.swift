import AppKit
import SwiftUI

extension GrantTilePreview {
    static func verify() throws {
        var checks = 0
        func check(_ value: Bool, line: Int = #line) {
            precondition(value, "GrantTileTests.swift line \(line)")
            checks += 1
        }
        func linked(_ grants: [CreditGrant]) -> CreditLedger {
            var ledger = CreditLedger(grants: grants)
            if let index = grants.firstIndex(where: { $0.costs != nil }) {
                let id = UUID()
                ledger.link = CreditLink(id: id, grantID: grants[index].id)
                ledger.grants[index].costs?.connection = id
            }
            return ledger
        }
        func entries(_ grants: [CreditGrant], at date: Date = GrantTilePreview.now) -> [CreditEntry] {
            CreditEntry.entries(ledger: linked(grants), now: date)
        }
        let first = grant()
        let current = entries([first])
        check(current.map(\.date) == [now, first.expiry])
        check(current[0].reloadDate == now.addingTimeInterval(300))
        check(current[1].grant?.remaining == nil && GrantSummary(current[1]).main == nil)
        let summary = GrantSummary(current[0])
        check(summary.main?.time == "2026/12/31 22:03")
        check(summary.estimate?.time == "1/1 00:03")
        check(summary.expiry == "到期 1/1 00:03:45")
        check(summary.spoken(medium: false).contains("上次核对余额 62.00 美元"))
        check(summary.spoken(medium: false).contains("估算余额 45.00 美元，1/1 00:03"))
        check(summary.spoken(medium: true).contains("到账 100.00 美元"))
        check(summary.spoken(medium: false).contains("占本期到账的 62%"))
        check(GrantAmount(123456789).display == "$123,456,789.00")
        check(GrantSummary(CreditEntry(date: now, grant: first, unreadable: true)).issued == nil)
        check(GrantAmount(Decimal(string: "0.0000001")!).display == "<$0.000001")
        check(GrantAmount(Decimal(string: "0.0000001")!).speech == "小于0.000001 美元")
        check(GrantAmount(0).display == "$0.00")
        check(GrantAmount(Decimal(string: "123456789012345678901234567890.45")!).display == "约 $1.235E29")
        var future = first
        future.costs?.date = now.addingTimeInterval(2)
        check(entries([future]).allSatisfy { $0.grant?.costs == nil })
        check(entries([future], at: now.addingTimeInterval(2))[0].grant?.costs != nil)
        future.checked?.date = now.addingTimeInterval(1)
        check(entries([future]).allSatisfy { $0.grant?.remaining == nil })
        check(GrantSummary(CreditEntry(date: now, grant: future)).main == nil)
        future = first
        future.costs?.from = first.costStart.addingTimeInterval(-1)
        check(GrantSummary(entries([future])[0]).estimate == nil)
        future = first
        future.costs?.date = first.anchor.addingTimeInterval(15)
        check(GrantSummary(entries([future])[0]).estimate?.time == "2026/12/31 22:03:15")
        let negative = grant(10, checked: nil, cost: -20)
        check(GrantSummary(entries([negative])[0]).ratio == 1)
        check(GrantSummary(entries([grant(10, checked: nil, cost: 12)])[0]).ratio == 0)
        let next = CreditGrant(start: first.expiry, expiry: first.expiry.addingTimeInterval(3600), amount: 20)
        check(entries([next, first])[1].grant?.id == next.id)
        check(entries([next, first])[1].grant?.remaining == nil)
        check(entries([first, first])[0].unreadable)
        check(entries([grant(-1)])[0].unreadable)
        check(entries([grant(.nan)])[0].unreadable)
        check(entries([])[0].reloadDate == now.addingTimeInterval(3600))
        var far = first
        far.expiry = now.addingTimeInterval(9000)
        check(entries([far])[0].reloadDate == now.addingTimeInterval(1800))
        for distance in [0.0, 0.25, 1, 60, 300, 3600, 86400] {
            let start = first.expiry.addingTimeInterval(distance)
            let other = CreditGrant(start: start, expiry: start.addingTimeInterval(1000), amount: 10)
            let timeline = entries([other, first])
            check(timeline.map(\.date) == Array(Set([now, first.expiry, start, other.expiry])).sorted())
            for entry in timeline.dropFirst() {
                check(entry.grant?.id == other.id && entry.grant?.remaining == nil)
                check((GrantSummary(entry).issued != nil) == other.active(at: entry.date))
            }
        }
        // A private, temporary OFFLINE_PREVIEW root exercises real JSON decoding and recovery.
        WidgetData.fixtureRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        defer { WidgetData.fixtureRoot = nil }
        check(CreditEntry.read(now: now)[0].grant == nil)
        try CreditLedger(grants: [first]).save()
        check(CreditEntry.read(now: now)[0].grant?.id == first.id)
        try Data(#"{"grants":[{"amount":1}]}"#.utf8).write(to: WidgetData.sharedFile("api-credits.json"))
        let failed = CreditEntry.read(now: now)[0]
        check(failed.unreadable && failed.grant == nil && failed.reloadDate == now.addingTimeInterval(900))
        let other = grant(9, checked: nil, cost: 1)
        try linked([other]).save()
        let recovered = CreditEntry.read(now: now)[0]
        check(!recovered.unreadable && recovered.grant?.id == other.id)
        check(GrantSummary(recovered).main?.amount.display == "$8.00")
        check(GrantSummary(recovered).estimate == nil)
        try CreditLedger().save()
        check(CreditEntry.read(now: now)[0].grant == nil)
        if TimeZone.current.identifier == "America/Los_Angeles" {
            let repeated = repeatedEntry()
            let value = GrantSummary(repeated)
            check(value.main?.time.contains("GMT-7") == true)
            check(value.estimate?.time.contains("GMT-8") == true)
            check(value.main?.time != value.estimate?.time)
        }
        for scheme in [ColorScheme.light, .dark] {
            func luminance(_ color: Color) -> Double {
                let c = NSColor(color).usingColorSpace(.sRGB)!
                func channel(_ x: CGFloat) -> Double {
                    x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
            }
            let a = luminance(CreditTile.tint(scheme)), b = luminance(CreditTile.surface(scheme))
            let ratio = (max(a,b) + 0.05) / (min(a,b) + 0.05)
            print(scheme, String(format: "%.2f", ratio))
            check(ratio >= 4.5)
        }
        print(TimeZone.current.identifier, checks, "checks")
    }

    static func repeatedEntry() -> CreditEntry {
        let checked = ISO8601DateFormatter().date(from: "2026-11-01T08:30:00Z")!
        let date = checked.addingTimeInterval(3600)
        return CreditEntry(date: date, grant: CreditGrant(start: checked, expiry: date.addingTimeInterval(45), amount: 100,
            checked: CreditReading(amount: 62, date: checked), costs: CreditReading(amount: 15, date: date)))
    }
}
