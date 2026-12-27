import SwiftUI
import AppKit

@main enum Inspect {
    static var traces = 0, paints = 0, ranges = 0, views = 0
    static var selected: WeekSelection?
    static var tap: ((CGPoint) -> Void)!
    static var hover: ((HoverPhase) -> Void)!
    static var step: (() -> Void)!
    static var setStyle: ((WeeklyChartStyle) -> Void)!
    static var back, first, last, clear, gaps, ticks: (() -> Void)!
    static var pinned: (() -> (Double?, Observation?))!
    static func styles(_ set: @escaping (WeeklyChartStyle) -> Void,
                       _ gaps: @escaping () -> Void, _ ticks: @escaping () -> Void) {
        setStyle = set
        self.gaps = gaps
        self.ticks = ticks
    }
    static func bind(_ selection: WeekSelection?, tap: @escaping (CGPoint) -> Void,
                     hover: @escaping (HoverPhase) -> Void, step: @escaping () -> Void,
                     back: @escaping () -> Void, first: @escaping () -> Void,
                     last: @escaping () -> Void, clear: @escaping () -> Void,
                     pinned: @escaping () -> (Double?, Observation?)) {
        views += 1
        self.selected = selection
        self.tap = tap
        self.hover = hover
        self.step = step
        self.back = back
        self.first = first
        self.last = last
        self.clear = clear
        self.pinned = pinned
    }

    @MainActor static func main() throws {
        ChartTests.run()
        RangeTests.run()
        _ = NSApplication.shared
        let start = Date(timeIntervalSince1970: 1800000000)
        let clock = FeeClock(start: start, end: start.addingTimeInterval(604800), total: 1)
        let points = (0..<10080).map { i in
            Observation(date: start.addingTimeInterval(Double(i * 60)), fraction: pow(Double(i) / 10080, 1.65))
        }
        let store = TokenHistoryStore()
        func chart(_ rows: [Observation], owner: String = "offline", dark: Bool = false) -> some View {
            UsageChart(points: rows, clock: clock, owner: owner, tokenStore: store)
                .equatable().id(WeekRange.Scope(owner: owner, reset: clock.end))
                .frame(width: 445).padding(12)
                .background(dark ? Color.black : Color.white)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.locale, Locale(identifier: "zh_CN"))
        }
        let host = NSHostingView(rootView: chart(points))
        let frame = CGRect(origin: .zero, size: host.fittingSize)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        host.frame = frame
        func flush() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            host.needsLayout = true
            host.layoutSubtreeIfNeeded()
            _ = host.fittingSize
            host.displayIfNeeded()
            CATransaction.flush()
        }
        flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        let plot = WeekPlot.frame(in: CGSize(width: 445, height: 110))
        func point(_ index: Int) -> CGPoint {
            CGPoint(x: plot.minX + plot.width * Double(index) / 10080, y: 45)
        }
        func measure(_ name: String, count: Int = 100, _ op: (Int) -> Void) {
            traces = 0; ranges = 0; views = 0; paints = 0
            let t = ProcessInfo.processInfo.systemUptime
            for i in 0..<count { autoreleasepool { op(i); flush() } }
            let ms = 1000 * (ProcessInfo.processInfo.systemUptime - t)
            print(name, count, String(format: "%.2f ms", ms), "trace", traces, "range", ranges, "view", views,
                  "paint", paints, "selection", String(describing: selected))
        }
        func save(_ name: String) throws {
            flush()
            precondition(!panel.isVisible)
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
            try rep.representation(using: .png, properties: [:])!.write(to: file)
        }
        func check(_ ok: Bool, _ line: Int = #line) {
            if !ok { print("Failed line", line, String(describing: selected)); exit(1) }
        }
        measure("hover") { hover(.active(point(10 + $0 * 97))) }
        check(selected == .reading(9613) && traces == 0)
        measure("pin", count: 1) { _ in tap(point(4000)) }
        check(pinned().1 == points[4000])
        measure("nearby", count: 1) { _ in tap(point(4040)) }
        check(selected == .reading(4040) && pinned().1 == points[4040])
        try save("fixed")
        let series = WeekRange(owner: "offline", reset: clock.end, points: points)!
        let range = series.selection(pinned: pinned().1)
        check(range.from == 4040 && range.until == 10079)
        let csv = try ReadingCSV(range)
        check(csv.rows == 6040 && csv.gaps == 0)
        tap(point(4040)); flush()
        check(pinned().0 == nil && pinned().1 == nil)
        hover(.ended); flush()
        check(selected == nil)
        measure("pin sequence") { tap(point(500 + $0 * 90)) }
        check(selected == .reading(9410) && traces == 0)
        measure("pinned hover") { hover(.active(point(10 + $0 * 97))) }
        check(selected == .reading(9410) && views == 0 && traces == 0)
        measure("arrow") { _ in step() }
        check(selected == .reading(9510) && traces == 0)
        measure("rapid keys", count: 10) { _ in for _ in 0..<5 { step() } }
        check(selected == .reading(9560) && pinned().1 == points[9560])
        measure("styles", count: 12) { setStyle(WeeklyChartStyle.allCases[($0 + 1) % 3]) }
        check(traces == 0 && ranges == 0 && selected == .reading(9560))
        measure("ticks", count: 4) { _ in ticks() }
        check(traces == 0 && ranges == 0)
        var tx = Transaction()
        tx.disablesAnimations = true
        measure("no animation", count: 10) { _ in withTransaction(tx) { for _ in 0..<5 { back() } } }
        check(selected == .reading(9510) && pinned().1 == points[9510] && traces == 0)
        first(); back(); flush()
        check(selected == .reading(0))
        last(); step(); flush()
        check(selected == .reading(10079))
        clear(); flush()
        let cut = Array(points[...3000]) + Array(points[5400...])
        host.rootView = chart(cut, dark: true)
        flush()
        setStyle(.difference); flush()
        tap(point(4000)); flush()
        check(selected == .gap(3000, 3001) && pinned().1 == nil)
        try save("gap")
        gaps(); flush()
        check(selected == .gap(3000, 3001) && pinned().1 == nil)
        setStyle(.area); flush()
        try save("area")
        step(); flush()
        check(pinned().1 == points[5400])
        tap(point(4000)); flush(); back(); flush()
        check(pinned().1 == points[3000])
        tap(point(4000)); flush()
        host.rootView = chart(points)
        flush(); flush()
        check(selected == nil && pinned().0 == nil && pinned().1 == nil)
        host.rootView = chart(cut)
        flush()
        hover(.active(point(4000))); flush()
        hover(.active(point(4580))); flush()
        check(selected == .gap(3000, 3001) && pinned().0 == nil)
        host.rootView = chart(points)
        flush()
        check(selected == .reading(4580) && pinned().1 == nil)
        tap(point(2000)); flush()
        host.rootView = chart(points, owner: "other")
        flush()
        check(selected == nil && pinned().0 == nil && pinned().1 == nil)
        tap(point(2000)); flush()
        host.rootView = chart(Array(points[3000...]), owner: "other")
        flush(); flush()
        check(selected == nil && pinned().0 == nil && pinned().1 == nil)
        let tiny = CGPoint(x: 0.1, y: 0.0001)
        let detail = WeekSelection.reading(0).description(samples: [tiny], clock: clock)
        let spoken = WeekSelection.spoken(.reading(0), detail: detail, pinned: true, latest: tiny)
        check(spoken.contains("已固定，第 1 个读数") && spoken.contains("小于0.1%") && spoken.contains("大于99.9%"))
        let gap = WeekSelection.spoken(.gap(0, 1), detail: "开始 – 结束  ·  采样空档", pinned: true, latest: tiny)
        check(gap.contains("开始 至 结束") && !gap.contains("%"))
        check(!panel.isVisible)
        print("PASS: bounds, dense tap, rapid keys, styles, gaps, refresh, scope, speech, CSV", csv.rows)
    }
}
