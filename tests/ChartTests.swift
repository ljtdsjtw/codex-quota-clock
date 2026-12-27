import Foundation

enum ChartTests {
    static func run() {
        var checks = 0
        func check(_ ok: Bool, _ line: Int = #line) {
            precondition(ok, "ChartTests.swift line \(line)")
            checks += 1
        }
        let size = CGSize(width: 445, height: 110)
        let plot = WeekPlot.frame(in: size)
        check(WeekPlot.fraction(at: CGPoint(x: plot.minX, y: 9), in: size) == 0)
        check(WeekPlot.fraction(at: CGPoint(x: plot.maxX, y: 9), in: size) == 1)
        check(WeekPlot.fraction(at: CGPoint(x: plot.midX, y: 9), in: size) == 0.5)
        check(WeekPlot.fraction(at: CGPoint(x: plot.midX, y: 106), in: size) == nil)
        check(WeekPlot.fraction(at: CGPoint(x: 1, y: 20), in: size) == nil)
        check(WeekPlot.fraction(at: CGPoint(x: CGFloat.nan, y: 9), in: size) == nil)
        let samples = [CGPoint(x: 0.1, y: 0.05), CGPoint(x: 0.11, y: 0.1), CGPoint(x: 0.92, y: 0.6)]
        func find(_ x: Double?, snap: CGFloat = 0) -> WeekSelection? {
            WeekSelection.lookup(x, samples: samples, duration: 86400, snap: snap)
        }
        check(find(nil) == nil && find(.infinity) == nil && find(.nan) == nil)
        check(find(0.05) == nil && find(0.95) == nil)
        check(find(0.1) == .reading(0) && find(0.11) == .reading(1))
        check(find(0.104) == .reading(0) && find(0.108) == .reading(1))
        check(find(0.5) == .gap(1, 2))
        check(find(0.115, snap: 0.006) == .reading(1))
        check(find(0.915, snap: 0.006) == .reading(2))
        check(find(0.92) == .reading(2))
        let shortGap = [CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.252, y: 0.55)]
        check(WeekSelection.lookup(0.251, samples: shortGap, duration: 604800,
                                   snap: 3 / plot.width) == .gap(0, 1))
        check(WeekSelection.lookup(0.2502, samples: shortGap, duration: 604800,
                                   snap: 3 / plot.width) == .reading(0))
        check(WeekSelection.lookup(0.1, samples: [], duration: 1) == nil)
        check(WeekSelection.lookup(0.1, samples: samples, duration: 0) == nil)
        check(WeekSelection.lookup(0.1, samples: [samples[0]], duration: 1) == .reading(0))
        check(WeekSelection.step(from: nil, forward: true, count: 3) == 0)
        check(WeekSelection.step(from: nil, forward: false, count: 3) == 2)
        check(WeekSelection.step(from: .reading(0), forward: false, count: 3) == 0)
        check(WeekSelection.step(from: .reading(2), forward: true, count: 3) == 2)
        check(WeekSelection.step(from: .gap(1, 2), forward: false, count: 3) == 1)
        check(WeekSelection.step(from: .gap(1, 2), forward: true, count: 3) == 2)
        check(WeekSelection.step(from: nil, forward: false, count: 0) == nil)
        let clock = FeeClock(start: Date(timeIntervalSince1970: 1_800_000_000),
                             end: Date(timeIntervalSince1970: 1_800_086_400), total: 1)
        let text = WeekSelection.reading(2).description(samples: samples, clock: clock)
        check(text.contains("60%") && text.contains("40%"))
        let gap = WeekSelection.gap(1, 2).description(samples: samples, clock: clock)
        check(gap.contains("空档") && !gap.contains("%"))
        let dense = (0...10080).map { CGPoint(x: Double($0) / 10080, y: 0) }
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0...10080 {
            let result = WeekSelection.lookup(Double(i) / 10080, samples: dense, duration: 604800)
            precondition(result == .reading(i), "dense selection \(i)")
        }
        print("\(checks) chart checks passed, 10,081 lookups",
              String(format: "%.1f ms", 1000 * (ProcessInfo.processInfo.systemUptime - start)))
    }
}
