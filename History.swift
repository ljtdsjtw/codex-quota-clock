import SwiftUI
import CryptoKit

struct WeekHistory: Codable {
    var reset: Double?
    var owner: String?
    var points = [Observation]()
    // Optional for archives written before daily reporting.
    var anchorReset: Double?
    var observedReset: Date?
    private static let drift: TimeInterval = 300
    private static let span: TimeInterval = 10080 * 60

    static func key(_ account: String?) -> String? {
        guard let account, !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func load(_ file: String = "history.json") -> Self {
        guard let url = try? WidgetData.sharedFile(file),
              let data = try? Data(contentsOf: url),
              let history = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return history
    }

    struct RecentUsage: Equatable {
        let period: String
        let detail: String
        var label: String { period + " · " + detail }

        // For a bounded interval round the endpoints outwards. Integer
        // percentages lose a few ulps on subtraction, e.g. 0.22 - 0.17.
        static func movement(low: Double, high: Double) -> String {
            if high == 0 { return "周读数未变" }
            if high < 0.001 - 1e-12 { return "周已用增加不足 0.1 个百分点" }
            let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
            if low == high {
                if high < 1 && high >= 0.9995 { return "周已用增加超过 99.9 个百分点" }
                return "周已用增加 " + (high * 100).formatted(style) + " 个百分点"
            }
            let a = max(0, floor(low * 1000 + 1e-10) / 10)
            let b = min(100, ceil(high * 1000 - 1e-10) / 10)
            if a == b { return "周已用增加约 " + a.formatted(style) + " 个百分点" }
            return "周已用增加 " + a.formatted(style) + "–" + b.formatted(style) + " 个百分点"
        }
    }

    // A cumulative meter brackets usage at the cutoff between the adjacent readings.
    func recentUsage(through end: Date, week: QuotaWindow, stale: Bool = false) -> RecentUsage? {
        guard week.windowDurationMins == 10080, let reset, reset == week.resetsAt,
              let owner, !owner.isEmpty, points.count >= 2,
              let latest = points.last, latest.date == end, latest.fraction == week.usedPercent / 100,
              week.progress(at: end) != nil else { return nil }
        let cutoff = end.addingTimeInterval(-5 * 3600)
        if reset - Self.span > cutoff.timeIntervalSince1970 {
            return RecentUsage(period: stale ? "上次同步" : "重置后", detail: "本周期已用 " + pct(latest.fraction))
        }
        var low = 0, high = points.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            if points[mid].date < cutoff { low = mid + 1 } else { high = mid }
        }
        let after = points[low]
        let before = after.date == cutoff ? after : (low == 0 ? nil : points[low - 1])
        let lower = latest.fraction - after.fraction
        let upper = latest.fraction - (before?.fraction ?? after.fraction)
        guard after.date <= end, (0...1).contains(lower), (lower...1).contains(upper) else { return nil }
        let period: String
        if before == nil {
            guard after.date < end else { return nil }
            period = (stale ? "上次观测 " : "已观测 ") + durationText(end.timeIntervalSince(after.date))
        } else {
            period = stale ? "上次同步前 5 小时" : "近 5 小时"
        }
        return RecentUsage(period: period, detail: RecentUsage.movement(low: lower, high: upper))
    }

    mutating func append(week: QuotaWindow, account: String?, at date: Date, calendar: Calendar = .current) {
        guard week.windowDurationMins == 10080, let end = week.resetsAt,
              let pace = week.progress(at: date), end - date.timeIntervalSince1970 <= Self.span
        else { self = Self(); return }

        let key = Self.key(account)
        let sameOwner = key != nil && key == owner
        let last = points.last
        if sameOwner, last?.date == date, last?.fraction == pace.used, reset == end { return }
        let oldEnd = reset ?? end
        let anchor = anchorReset ?? oldEnd
        // Compare with both the original boundary and the previous one. A chain of
        // small corrections must never carry a baseline across a reset.
        let continuous = sameOwner && reset != nil && date.timeIntervalSince1970 < oldEnd
            && abs(oldEnd - end) < Self.drift && abs(anchor - end) < Self.drift
            && (last.map { $0.date < date && $0.fraction <= pace.used } ?? false)
        if !continuous {
            let crossed = sameOwner && last.map {
                $0.date.timeIntervalSince1970 < oldEnd && oldEnd <= date.timeIntervalSince1970
                    && abs(end - Self.span - oldEnd) < Self.drift
            } == true
            self = Self(reset: end, owner: key, anchorReset: end,
                        observedReset: crossed ? Date(timeIntervalSince1970: oldEnd) : nil)
        } else { anchorReset = anchor }
        reset = end
        let point = Observation(date: date, fraction: pace.used)
        // Preserve the first sample of each local day and of each new segment,
        // even when the next poll falls in that same minute.
        if let last = points.last, points.count > 1,
           floor(date.timeIntervalSince1970 / 60) == floor(last.date.timeIntervalSince1970 / 60),
           calendar.isDate(points[points.count - 2].date, inSameDayAs: date) {
            points[points.count - 1] = point
        } else { points.append(point) }
    }

    func dailyUsage(week: QuotaWindow?, synced: Date?, account: String?, at now: Date,
                    calendar: Calendar = .current) -> DailyQuota {
        let state = WeekStatus(week: week, synced: synced, at: now)
        if state == .expired { return .awaitingWeek }
        if state == .empty { return .empty }
        guard state == .available || state == .outdated, let week, let synced, let reset,
              week.resetsAt == reset, reset - synced.timeIntervalSince1970 <= Self.span,
              let last = points.last, last.date == synced, last.fraction == week.usedPercent / 100
        else { return .unavailable }
        // Restored guard snapshots omit the ID. Only use a tagged history with
        // the very same timestamp, reset and cumulative value in that case.
        guard let owner, !owner.isEmpty, account == nil || Self.key(account) == owner else { return .unknownOwner }
        let midnight = calendar.startOfDay(for: now)
        guard synced >= midnight else { return .empty }
        var first = last
        var before: Observation?
        for prior in points.dropLast().reversed() {
            guard first.date > midnight, prior.date < first.date, (0...first.fraction).contains(prior.fraction),
                  prior.date.timeIntervalSince1970 >= reset - Self.span - Self.drift else { break }
            if prior.date < midnight { before = prior; break }
            first = prior
        }
        guard first.date != synced else { return .first(synced) }
        let lower = (last.fraction - first.fraction) * 100
        if first.date == midnight || before != nil {
            let upper = (last.fraction - (before ?? first).fraction) * 100
            return .usage(lower: lower, upper: upper, since: midnight, through: synced, basis: .day)
        }
        let crossed = observedReset.map { $0 >= midnight && $0 <= first.date } ?? false
        return .usage(lower: lower, upper: lower, since: first.date, through: synced,
                      basis: crossed ? .afterReset : .observed)
    }
}

enum DailyQuota: Equatable {
    enum Basis { case day, observed, afterReset }
    case empty, unavailable, unknownOwner, awaitingWeek
    case first(Date)
    case usage(lower: Double, upper: Double, since: Date, through: Date, basis: Basis)
}

// Coordinates are fractions of the week and of the total quota. Scale to the canvas only when drawing.
struct WeeklyUsageTrace {
    static let gapInterval: TimeInterval = 15 * 60
    private struct Knot {
        let point: CGPoint
        let followsGap: Bool
    }

    private(set) var samples: [CGPoint] = []
    private(set) var readings: [Observation] = []
    private(set) var hasGaps = false
    let isolatedSamples: [CGPoint]
    let curve: Path
    let gapEstimates: Path
    let areaUnderCurve: Path
    private let sampledPaceArea: Path

    // Even-odd filling cancels the area shared by usage and pace, including at crossings.
    var differenceFromPace: Path {
        var difference = areaUnderCurve
        difference.addPath(sampledPaceArea)
        return difference
    }

    init(points: [Observation], clock: FeeClock, connectGaps: Bool) {
        let measured = CGMutablePath(), estimates = CGMutablePath(), area = CGMutablePath()
        let paceArea = CGMutablePath()
        let duration = clock.end.timeIntervalSince(clock.start)
        guard duration.isFinite, duration > 0 else {
            curve = Path()
            gapEstimates = Path()
            areaUnderCurve = Path()
            sampledPaceArea = Path()
            isolatedSamples = []
            return
        }
        var previous: Observation?
        var run: [Knot] = []
        var singles: [CGPoint] = []
        func finishRun() {
            if run.count == 1 {
                singles.append(run[0].point)
            } else if let first = run.first?.point, let last = run.last?.point {
                Self.appendCurve(run, measured: measured, estimates: estimates, area: area)
                // Restrict the comparison to the same observed time span as the fitted run.
                paceArea.move(to: CGPoint(x: first.x, y: 0))
                paceArea.addLine(to: CGPoint(x: first.x, y: first.x))
                paceArea.addLine(to: CGPoint(x: last.x, y: last.x))
                paceArea.addLine(to: CGPoint(x: last.x, y: 0))
                paceArea.closeSubpath()
            }
            run.removeAll(keepingCapacity: true)
        }
        for sample in points {
            let elapsed = sample.date.timeIntervalSince(clock.start)
            guard (0...duration).contains(elapsed), (0...1).contains(sample.fraction) else { continue }
            var gap = false
            if let previous {
                let interval = sample.date.timeIntervalSince(previous.date)
                guard interval > 0 else { continue }
                if sample.fraction < previous.fraction {
                    finishRun()
                } else if interval > Self.gapInterval {
                    gap = true
                    hasGaps = true
                    if !connectGaps { finishRun() }
                }
            }
            let position = CGPoint(x: elapsed / duration, y: sample.fraction)
            samples.append(position)
            readings.append(sample)
            run.append(Knot(point: position, followsGap: gap))
            previous = sample
        }
        finishRun()
        isolatedSamples = singles
        curve = Path(measured)
        gapEstimates = Path(estimates)
        areaUnderCurve = Path(area)
        sampledPaceArea = Path(paceArea)
    }

    // Monotone cubic Hermite interpolation. Flat intervals have zero slope at both ends.
    // A shared tangent joins the measured and estimated strokes. Each run has its own fill.
    private static func appendCurve(_ run: [Knot], measured: CGMutablePath, estimates: CGMutablePath, area: CGMutablePath) {
        guard run.count >= 2 else { return }
        let first = run[0].point, second = run[1].point
        area.move(to: first)
        var startSlope = (second.y - first.y) / (second.x - first.x)
        var previousGap: Bool?
        for i in 0..<(run.count - 1) {
            let a = run[i].point, b = run[i + 1].point
            let gap = run[i + 1].followsGap
            let path = gap ? estimates : measured
            if previousGap != gap { path.move(to: a) }
            let width = b.x - a.x
            let slope = (b.y - a.y) / width
            var endSlope = slope
            if i + 2 < run.count {
                let next = run[i + 2].point
                let nextWidth = next.x - b.x
                let nextSlope = (next.y - b.y) / nextWidth
                let leftWeight = 2 * nextWidth + width
                let rightWeight = nextWidth + 2 * width
                endSlope = slope > 0 && nextSlope > 0
                    ? (leftWeight + rightWeight) / (leftWeight / slope + rightWeight / nextSlope)
                    : 0
            }
            let third = width / 3
            let c1 = CGPoint(x: a.x + third, y: a.y + third * startSlope)
            let c2 = CGPoint(x: b.x - third, y: b.y - third * endSlope)
            path.addCurve(to: b, control1: c1, control2: c2)
            area.addCurve(to: b, control1: c1, control2: c2)
            startSlope = endSlope
            previousGap = gap
        }
        area.addLine(to: CGPoint(x: run[run.count - 1].point.x, y: 0))
        area.addLine(to: CGPoint(x: first.x, y: 0))
        area.closeSubpath()
    }
}

enum WeeklyChartStyle: String, CaseIterable {
    case line, area, difference

    var title: String {
        switch self {
        case .line: return "极简曲线"
        case .area: return "渐变面积"
        case .difference: return "进度差"
        }
    }
}

struct UsageChart: View, Equatable {
    let points: [Observation]
    let clock: FeeClock
    var preview: Double? = nil
    var owner: String? = nil
    var tokenStore: TokenHistoryStore? = nil
    var exporter: ReadingExport? = nil

    static func == (a: Self, b: Self) -> Bool {
        a.clock == b.clock && a.preview == b.preview && a.points == b.points &&
            a.owner == b.owner && a.tokenStore === b.tokenStore && a.exporter === b.exporter
    }
    @AppStorage("connectWeeklyUsageGaps") private var connectGaps = true

    var body: some View {
        let trace = WeeklyUsageTrace(points: points, clock: clock, connectGaps: connectGaps)
        let series = tokenStore != nil && points.count == trace.readings.count
            ? WeekRange(owner: owner, reset: clock.end, points: points) : nil
        WeeklyChartContent(trace: trace, clock: clock, preview: preview, owner: owner,
                           tokenStore: tokenStore, exporter: exporter, series: series,
                           connectGaps: $connectGaps)
    }
}

extension WeeklyUsageTrace {
    // Thin only the decorative ticks in screen space. Never hide a standalone
    // sample, which has no measured stroke of its own.
    func tickPath(scale: CGAffineTransform, showSamples: Bool) -> Path {
        var ticks = Path()
        func tick(_ p: CGPoint) {
            ticks.move(to: CGPoint(x: p.x, y: p.y - 3))
            ticks.addLine(to: CGPoint(x: p.x, y: p.y + 3))
        }
        if showSamples {
            var last: CGPoint?
            for sample in samples {
                let p = sample.applying(scale)
                if let last, abs(p.x - last.x) < 5, abs(p.y - last.y) < 7 { continue }
                tick(p)
                last = p
            }
        }
        for single in isolatedSamples { tick(single.applying(scale)) }
        return ticks
    }
}

// Style, tick marks and selection don't change the trace or comparison index.
private struct WeeklyChartContent: View {
    let trace: WeeklyUsageTrace
    let clock: FeeClock
    let preview: Double?
    let owner: String?
    let tokenStore: TokenHistoryStore?
    let exporter: ReadingExport?
    let series: WeekRange?
    @Binding var connectGaps: Bool
    @State private var highlighted: Observation?
    @State private var comparing = false
    @AppStorage("showWeeklyUsageSamples") private var showSamples = false
    @AppStorage("weeklyUsageChartStyle") private var style = WeeklyChartStyle.line
    @Environment(\.colorScheme) private var scheme
    private var measured: Color { QuotaPalette(scheme: scheme).accent }
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    private var strong: Bool { contrast == .increased || differentiate }
    private var readingStroke: StrokeStyle { StrokeStyle(lineWidth: strong ? 2.8 : 2.25, lineCap: .butt, lineJoin: .round) }
    private var gapStroke: StrokeStyle { StrokeStyle(lineWidth: strong ? 2.6 : 2.1, lineCap: .round, dash: [0.3, 4.5]) }
    private var guideStroke: StrokeStyle { StrokeStyle(lineWidth: strong ? 2.2 : 1.8, dash: [6, 3]) }
    private var pace: Color { QuotaPalette(scheme: scheme).marker }
    private let faster = Color(red: 0.80, green: 0.44, blue: 0.20)
    private let slower = Color(red: 0.22, green: 0.59, blue: 0.52)
    private var axis: Color { .primary.opacity(0.72) }

    private func key(_ label: String, _ color: Color, stroke: StrokeStyle) -> some View {
        HStack(spacing: 4) {
            Path { path in
                path.move(to: CGPoint(x: 1, y: 2))
                path.addLine(to: CGPoint(x: 16, y: 2))
            }.stroke(color, style: stroke).frame(width: 17, height: 4)
            Text(label)
        }
    }

    private func directionKey(_ label: String, above: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: above ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                .font(.system(size: 9)).foregroundStyle(above ? pace : measured)
                .accessibilityHidden(true)
            Text(label)
        }
    }

    private func drawDifference(_ ctx: GraphicsContext, trace: WeeklyUsageTrace, scale: CGAffineTransform) {
        let difference = trace.differenceFromPace.applying(scale)
        for (corner, tint) in [(CGPoint(x: 0, y: 1), faster), (CGPoint(x: 1, y: 0), slower)] {
            let half = Path { path in
                path.move(to: .zero)
                path.addLine(to: corner)
                path.addLine(to: CGPoint(x: 1, y: 1))
                path.closeSubpath()
            }
            var layer = ctx
            layer.clip(to: half.applying(scale))
            layer.fill(difference, with: .color(tint.opacity(0.23)), style: FillStyle(eoFill: true))
            if corner.y == 1 {
                // The region above the pace line remains distinct without hue.
                layer.clip(to: difference, style: FillStyle(eoFill: true))
                let box = CGRect(x: 0, y: 0, width: 1, height: 1).applying(scale)
                var hatch = Path()
                for x in stride(from: box.minX - box.height, to: box.maxX, by: 7) {
                    hatch.move(to: CGPoint(x: x, y: box.maxY))
                    hatch.addLine(to: CGPoint(x: x + box.height, y: box.minY))
                }
                layer.stroke(hatch, with: .color(pace.opacity(strong ? 0.72 : 0.40)), lineWidth: strong ? 1.5 : 1)
            }
        }
    }

    private func drawChart(_ ctx: GraphicsContext, size: CGSize, trace: WeeklyUsageTrace) {
        let valueFont = Font.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit()
        let axisFont = Font.system(size: 11).monospacedDigit()
        // Leave room for a direct label even when the last reading falls exactly at the end of the week.
        let plot = WeekPlot.frame(in: size)
        let scale = CGAffineTransform(a: plot.width, b: 0, c: 0, d: -plot.height, tx: plot.minX, ty: plot.maxY)
        for y in [0.0, 0.5, 1] {
            let at = CGPoint(x: 0, y: y).applying(scale)
            var grid = Path()
            grid.move(to: at)
            grid.addLine(to: CGPoint(x: plot.maxX, y: at.y))
            ctx.stroke(grid, with: .color(axis.opacity(0.16)), lineWidth: 0.6)
            ctx.draw(Text(pct(y)).font(axisFont).foregroundColor(axis),
                     at: CGPoint(x: at.x - 6, y: at.y), anchor: .trailing)
        }
        let week = clock.end.timeIntervalSince(clock.start)
        for x in [0.0, 2.0 / 7, 4.0 / 7, 1.0] {
            let date = clock.start.addingTimeInterval(x * week)
            let label = Text(date, format: .dateTime.month(.defaultDigits).day()).font(axisFont).foregroundColor(axis)
            let at = CGPoint(x: plot.minX + x * plot.width, y: plot.maxY + 7)
            ctx.draw(label, at: at, anchor: x == 0 ? .topLeading : .top)
        }

        switch style {
        case .line:
            break
        case .area:
            let top = trace.samples.lazy.map(\.y).max() ?? 1
            let height = max(1, top * plot.height)
            ctx.fill(trace.areaUnderCurve.applying(scale), with: .linearGradient(
                Gradient(colors: [slower.opacity(0.32), slower.opacity(0.03)]),
                startPoint: CGPoint(x: 0, y: plot.maxY - height), endPoint: CGPoint(x: 0, y: plot.maxY)))
        case .difference:
            drawDifference(ctx, trace: trace, scale: scale)
        }

        var guide = Path()
        guide.move(to: CGPoint(x: plot.minX, y: plot.maxY))
        guide.addLine(to: CGPoint(x: plot.maxX, y: plot.minY))
        ctx.stroke(guide, with: .color(pace), style: guideStroke)
        // Flush caps keep subpixel measurement intervals from looking like dots on the weekly axis.
        ctx.stroke(trace.gapEstimates.applying(scale), with: .color(measured), style: gapStroke)
        ctx.stroke(trace.curve.applying(scale), with: .color(measured), style: readingStroke)

        let ticks = trace.tickPath(scale: scale, showSamples: showSamples)
        ctx.stroke(ticks, with: .color(measured), lineWidth: strong ? 2 : 1.4)
        if let latest = trace.samples.last {
            let tip = latest.applying(scale)
            let label = ctx.resolve(Text(pct(latest.y)).font(valueFont).foregroundColor(measured))
            let bounds = label.measure(in: size)
            let x = tip.x + 6
            let guideY = plot.maxY - (x + bounds.width / 2 - plot.minX) * plot.height / plot.width
            var y = tip.y
            if x < plot.maxX, abs(y - guideY) < bounds.height / 2 + 2 {
                let step = bounds.height / 2 + 3
                y += y > guideY && y + step <= plot.maxY ? step : -step
            }
            ctx.draw(label, at: CGPoint(x: x, y: min(plot.maxY, max(bounds.height / 2, y))), anchor: .leading)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("本周累计已用").font(.headline)
                Spacer()
                if let tokenStore, let series {
                    Button("时段对比") { comparing = true }
                        .buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(measured)
                        .help("对比两次采样，单击曲线可固定起点")
                        .popover(isPresented: $comparing) {
                            WeekRangePanel(series: series, pinned: highlighted, store: tokenStore, exporter: exporter)
                        }
                }
                Menu {
                    Picker("图表样式", selection: $style) {
                        ForEach(WeeklyChartStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.inline)
                    Divider()
                    if trace.hasGaps { Toggle("连接采样空档", isOn: $connectGaps) }
                    Toggle("显示采样刻度", isOn: $showSamples)
                } label: {
                    Text(style.title).foregroundStyle(axis)
                }
                .menuStyle(.borderlessButton).controlSize(.small).fixedSize()
                .accessibilityLabel("图表样式").accessibilityValue(style.title)
                .help("切换图表样式和采样刻度")
            }
            WeekInspector(samples: trace.samples, readings: trace.readings, highlighted: $highlighted,
                          clock: clock, preview: preview,
                          plot: Canvas { ctx, size in drawChart(ctx, size: size, trace: trace) },
                          legend: HStack(spacing: 12) {
                    if trace.samples.count < 2 {
                        Text(trace.samples.isEmpty ? "等待首次采样" : "已记录首次采样")
                    } else {
                        if !trace.curve.isEmpty { key("实际已用", measured, stroke: readingStroke) }
                        if !trace.gapEstimates.isEmpty { key("空档估算", measured, stroke: gapStroke) }
                        key("均匀进度", pace, stroke: guideStroke)
                        if style == .difference {
                            directionKey("偏快", above: true)
                            directionKey("偏慢", above: false)
                        }
                    }
                }.font(.caption2).foregroundStyle(strong ? Color.primary : axis))
                .id(clock.end)
            if !comparing, let exporter, let owner {
                ReadingExportReceipt(exporter: exporter, scope: .init(owner: owner, reset: clock.end))
            }
        }.accessibilityElement(children: .contain)
    }
}
