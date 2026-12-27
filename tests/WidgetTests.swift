import SwiftUI
import WidgetKit
import AppKit

extension WidgetPreview {
    static func verify() {
        var checks = 0
        func check(_ passed: Bool, line: Int = #line) {
            precondition(passed, "WidgetTests.swift line \(line)")
            checks += 1
        }
        func reading(_ data: WidgetData?, offset: Double = 0) -> QuotaReading? {
            QuotaReading(QuotaEntry(date: now.addingTimeInterval(offset), snapshot: data))
        }
        func timeline(_ data: WidgetData?) -> [Double] {
            Provider.dates(for: data, now: now).map { $0.timeIntervalSince(now) }
        }
        let empty = WidgetData(week: nil, synced: now, monthly: 690)
        for data in [nil, empty, sample(age: -1), sample(left: 0), sample(left: -1),
                     sample(used: -1), sample(used: 101), sample(used: .nan), sample(left: .infinity),
                     sample(minutes: 300), sample(age: 301, left: 604800)] {
            check(timeline(data) == [0])
            check(reading(data) == nil)
        }
        check(QuotaEntry(date: now, snapshot: sample(age: -1)).message == "同步时间在未来")
        check(QuotaEntry(date: now, snapshot: sample(left: 0)).status == .expired)
        check(timeline(sample(age: 0, left: 302400)) == [0,300,600,900,1200,1500,1800,302400])
        check(timeline(sample(age: 1800)) == [0,145000])
        check(timeline(sample(age: 0, left: 60)) == [0,60])
        check(timeline(sample(age: 0, left: 1800)) == [0,300,600,900,1200,1500,1800])
        check(timeline(sample(age: 1799, left: 2)) == [0,1,2])
        for age in stride(from: 0, through: 2100, by: 37) {
            for left in [0.5, 5, 299, 300, 301, 599, 600, 1799, 1800, 1801, 310000] {
                let data = sample(age: Double(age), left: left)
                let times = timeline(data)
                check(times.first == 0 && times.last == left && times.count <= 8)
                check(Set(times).sorted() == times)
                if age < 1800 && 1800 - Double(age) < left {
                    check(times.contains(1800 - Double(age)))
                }
                for time in times.dropLast() {
                    check(reading(data, offset: time)?.old == (time + Double(age) >= 1800))
                }
                check(reading(data, offset: left) == nil)
            }
        }
        for (last, delay) in [(0.0,1800.0),(4,300),(898,898),(86400,1800)] {
            check(Provider.reloadDate(now: now, last: now.addingTimeInterval(last)) == now.addingTimeInterval(delay))
        }
        let fresh = reading(sample())!
        check(fresh.sync == "12/25 23:54" && fresh.reset == "12/27 16:20:40")
        check(reading(sample(left: 59))?.reset == "12/26 00:04:59")
        check(fresh.spoken(medium: false).contains("大于99.9%"))
        check(fresh.spoken(medium: true).contains("每周分摊"))
        for plan in ["prolite", "pro", "proplus", "plus", "unknown"] {
            let value = reading(sample(used: 100, monthly: 520, plan: plan))!
            check(value.extra?.0 == "每周分摊" && value.extra?.1 == "¥120.00")
            check(!value.spoken(medium: true).contains("Plus"))
        }
        let stale = reading(sample(age: 1800, used: 99.99))!
        check(stale.old && stale.spoken(medium: true).contains("上次剩余 小于0.1%"))
        check(!stale.spoken(medium: false).contains("分摊"))
        check(!stale.spoken(medium: true).contains("均匀"))
        check(stale.timed == reading(sample(age: 1800), offset: 50)?.timed)
        check(stale.pace.remaining == 146800)
        check(reading(sample(age: 1799.99))?.old == false)
        check(reading(sample(age: 300, left: 604800))?.pace.timeLeft == 1)
        check(reading(sample(used: 100, plan: nil))?.spent == "¥230769.23")
        check(reading(sample(monthly: 0))?.timed == 0)
        for price in [-1.0, 1000001, .nan, .infinity] {
            let invalid = reading(sample(monthly: price, plan: nil))
            check(invalid != nil && invalid?.timed == nil && invalid?.extra == nil && invalid?.spent == nil)
        }
        if TimeZone.current.identifier == "America/Los_Angeles" {
            for (iso, before, after) in [("2026-03-08T09:55:00Z","3/8 01:55","3/8 03:05"),
                                        ("2026-11-01T08:55:00Z","11/1 01:55 UTC-07","11/1 01:05 UTC-08")] {
                let sync = ISO8601DateFormatter().date(from: iso)!
                let end = sync.addingTimeInterval(600)
                let week = QuotaWindow(usedPercent: 95, windowDurationMins: 10080, resetsAt: end.timeIntervalSince1970)
                let data = WidgetData(week: week, synced: sync, monthly: 100)
                let r = QuotaReading(QuotaEntry(date: sync, snapshot: data))!
                check(r.sync == before && r.reset == after)
                check(Provider.dates(for: data, now: sync) == [sync, sync.addingTimeInterval(300), end])
            }
        }
        check(QuotaTile.usePalette(.fullColor, background: true, contrast: .standard))
        check(!QuotaTile.usePalette(.fullColor, background: false, contrast: .standard))
        check(!QuotaTile.usePalette(.fullColor, background: true, contrast: .increased))
        check(!QuotaTile.usePalette(.accented, background: true, contrast: .standard))
        check(!QuotaTile.usePalette(.vibrant, background: true, contrast: .standard))
        for scheme in [ColorScheme.light, .dark] {
            func luminance(_ color: Color) -> Double {
                let c = NSColor(color).usingColorSpace(.sRGB)!
                func channel(_ x: CGFloat) -> Double {
                    x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
            }
            let palette = QuotaPalette(scheme: scheme)
            let bg = luminance(palette.surface)
            for color in [palette.accent, palette.marker] {
                let fg = luminance(color)
                let ratio = (max(fg,bg) + 0.05) / (min(fg,bg) + 0.05)
                print(scheme, String(format: "%.2f", ratio))
                check(ratio >= 4.5)
            }
        }
        print(TimeZone.current.identifier, checks, "checks")
    }
}
