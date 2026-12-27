import AppKit
import SwiftUI

struct ContrastSample: View {
    let dark: Bool
    let start = Date(timeIntervalSince1970: 1798732800)
    private var clock: FeeClock { FeeClock(start: start, end: start.addingTimeInterval(604800), total: 1) }
    private var points: [Observation] {
        if ContrastTests.noHue {
            return (0..<10080).map { i in
                Observation(date: start.addingTimeInterval(Double(i * 60)), fraction: Double(i) / 10080)
            }
        }
        return (0...1008).compactMap { i in
            if (130...244).contains(i) || (731...870).contains(i) { return nil }
            let x = Double(i) / 1008
            return Observation(date: start.addingTimeInterval(600 * Double(i)), fraction: 0.155 + x * 0.68)
        }
    }
    private var day: TokenCurveDay {
        let s = Int(start.timeIntervalSince1970)
        var minutes = [Int: Int64]()
        for h in 0..<24 { minutes[s + 3600 * h] = Int64(3000 + 1600 * ((h * 7) % 5)) }
        return TokenCurveDay(day: start, minutes: minutes, asOf: start.addingTimeInterval(86400))
    }
    var body: some View {
        let colors = QuotaPalette(scheme: dark ? .dark : .light)
        let left = [0.0, 0.001, 0.001, 0.51, 1.0], times = [0.001, 0.001, 0.55, 0.51, 0.999]
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 6) {
                ForEach(0..<5, id: \.self) { i in
                    HStack(spacing: 0) {
                        Text(pct(left[i])).font(.caption.monospacedDigit()).frame(width: 50, alignment: .leading)
                        RemainingScale(pace: Pace(duration: 1, remaining: times[i], used: 1 - left[i]), colors: colors)
                    }
                }
            }.padding(10).background(colors.surface)
            UsageChart(points: points, clock: clock).frame(height: 158)
            TokenConsumptionCurve(day: day, preview: .hour, bars: true, selected: day.start + 10 * 3600)
            TokenConsumptionCurve(day: day, preview: .hour, bars: false, selected: day.start + 10 * 3600)
        }.frame(width: 445).padding(14).background(Color(nsColor: .windowBackgroundColor))
    }
}

@main @MainActor enum ContrastTests {
    static var level = ColorSchemeContrast.standard
    static var noHue = false
    static func luma(_ col: NSColor) -> Double {
        let c = col.usingColorSpace(.sRGB)!
        func lin(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
    }
    static func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    static func save(_ dark: Bool, high: Bool) throws {
        level = high ? .increased : .standard
        let name = (dark ? "dark" : "light") + (high ? "-high" : noHue ? "-dense" : "")
        let host = NSHostingView(rootView: ContrastSample(dark: dark)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        let appearance: NSAppearance.Name = high ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
                                               : (dark ? .darkAqua : .aqua)
        host.appearance = NSAppearance(named: appearance)
        let frame = CGRect(origin: .zero, size: host.fittingSize)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.appearance = host.appearance
        panel.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.18))
        host.layoutSubtreeIfNeeded()
        precondition(!panel.isVisible)
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png"))
        let w = rep.pixelsWide, h = rep.pixelsHigh
        print(name, w, h)
        let gray = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                    samplesPerPixel: 1, hasAlpha: false, isPlanar: false, colorSpaceName: .calibratedWhite,
                                    bytesPerRow: w, bitsPerPixel: 8)!
        for y in 0..<h { for x in 0..<w {
            let l = luma(rep.colorAt(x: x, y: y)!)
            let v = l < 0.0031308 ? 12.92 * l : 1.055 * pow(l, 1 / 2.4) - 0.055
            gray.bitmapData![y * w + x] = UInt8(clamping: Int((255 * v).rounded()))
        } }
        try gray.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + "-gray.png"))
    }
    // Probe the core of each mark, excluding the selected bar and grid lines.
    // Sampling boxes are calibrated on the 473 x 760 point layout.
    static func probes(_ name: String, before: Bool) throws -> [Double]? {
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let rep = NSBitmapImageRep(data: try Data(contentsOf: url))!
        let scale = rep.pixelsWide / 473
        guard scale > 0, rep.pixelsHigh == 760 * scale else {
            print("Review new chart layout manually:", name, rep.pixelsWide, rep.pixelsHigh)
            return nil
        }
        func y(_ x: Int, _ row: Int) -> Double { luma(rep.colorAt(x: x, y: row)!) }
        let bg = y(5, 5)
        func core(_ x: Range<Int>, _ rows: Range<Int>) -> Double {
            var best = 1.0
            for j in rows.lowerBound * scale..<rows.upperBound * scale {
                for i in x.lowerBound * scale..<x.upperBound * scale {
                    best = max(best, ratio(bg, y(i, j)))
                }
            }
            return best
        }
        var difference = 0
        for row in 24 * scale..<42 * scale {
            for x in 74 * scale..<449 * scale {
                if abs(y(x, row) - y(x, row + 24 * scale)) > 0.001 { difference += 1 }
            }
        }
        let values = [core(174..<181, 373..<390), core(225..<231, 582..<612),
                      core(49..<93, 473..<484), core(86..<98, 300..<306),
                      core(before ? 153..<166 : 160..<177, 300..<306)]
        print(name, "bar/guide/axis/gap/pace", values.map { String(format: "%.2f", $0) }, "different", difference)
        if !before {
            guard difference > 0, values.allSatisfy({ $0 >= 3 }), values[2] >= 4.5 else {
                print("Contrast regression:", name, values, difference)
                exit(1)
            }
        }
        return values
    }

    static func checkTicks() {
        let start = dateOf(1798732800)
        let clock = FeeClock(start: start, end: start.addingTimeInterval(604800), total: 1)
        let points = (0..<10080).map { i in
            Observation(date: start.addingTimeInterval(Double(i * 60)), fraction: Double(i) / 10080)
        }
        let trace = WeeklyUsageTrace(points: points, clock: clock, connectGaps: true)
        let scale = CGAffineTransform(scaleX: 351, y: -80)
        func count(_ path: Path) -> Int {
            var n = 0
            path.forEach { if case .move = $0 { n += 1 } }
            return n
        }
        let ticks = count(trace.tickPath(scale: scale, showSamples: true))
        precondition((68...71).contains(ticks) && trace.readings == points && trace.samples.count == points.count)
        precondition(trace.tickPath(scale: scale, showSamples: false).isEmpty)
        let singles = WeeklyUsageTrace(points: [points[0], points[16], points[32]], clock: clock, connectGaps: false)
        precondition(count(singles.tickPath(scale: scale, showSamples: false)) == 3)
        print("tick marks", ticks, "readings", trace.readings.count)
    }

    static func main() throws {
        _ = NSApplication.shared
        checkTicks()
        let zone = TimeZone(identifier: "Asia/Shanghai")!
        let bin = TokenBucket(start: 1798732800, end: 1798736400, observedEnd: 1798734600,
                              tokens: 89, zone: zone, shift: false)
        precondition(bin.spoken(selected: true) == "所选时段，00:00–01:00，89 tokens，截至 00:30")
        precondition(bin.spoken(selected: false).hasPrefix("峰值，"))
        for dark in [false, true] {
            let name = dark ? "dark" : "light"
            noHue = false
            for high in [false, true] { try autoreleasepool { try save(dark, high: high) } }
            _ = try probes("before-" + name, before: true)
            let standard = try probes(name, before: false)
            let high = try probes(name + "-high", before: false)
            if let standard, let high { precondition(high[0] > standard[0]) }
            noHue = true
            try autoreleasepool { try save(dark, high: false) }
        }
    }
}
