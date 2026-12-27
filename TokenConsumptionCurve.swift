import SwiftUI
import Charts

enum TokenGrain: Int, CaseIterable {
    case hour = 60, quarterHour = 15, fiveMinutes = 5, minute = 1

    var label: String { self == .hour ? "1 小时" : "\(rawValue) 分钟" }
    var showsOneHour: Bool { self == .fiveMinutes || self == .minute }
}

enum TokenTime {
    static func clock(_ stamp: Int, zone: TimeZone) -> String {
        let local = stamp + zone.secondsFromGMT(for: dateOf(stamp))
        let seconds = ((local % 86400) + 86400) % 86400
        return String(format: "%02d:%02d", seconds / 3600, seconds % 3600 / 60)
    }

    static func offset(_ stamp: Int, zone: TimeZone) -> String {
        let seconds = zone.secondsFromGMT(for: dateOf(stamp))
        let minutes = abs(seconds) / 60 % 60
        return "GMT" + (seconds >= 0 ? "+" : "−") + String(abs(seconds) / 3600)
            + (minutes > 0 ? String(format: ":%02d", minutes) : "")
    }

    static func span(_ start: Int, _ end: Int, zone: TimeZone, shift: Bool) -> String {
        let left = clock(start, zone: zone)
        let stop = clock(end, zone: zone)
        let right = stop == "00:00" ? "24:00" : stop
        guard shift else { return left + "–" + right }
        let a = offset(start, zone: zone), b = offset(end, zone: zone)
        if a == b { return left + "–" + right + " " + a }
        return left + " " + a + "–" + right + " " + b
    }
}

func curveTokens(_ tokens: Int64) -> String {
    if tokens >= 999_999_500_000 {
        return (Double(tokens) / 1e12).formatted(.number.precision(.fractionLength(0...2))) + " 万亿"
    }
    if tokens >= 99_999_950 && tokens < 100_000_000 { return "1 亿" }
    return shortTokens(tokens)
}

struct TokenBucket: Identifiable {
    let start, end, observedEnd: Int
    let tokens: Int64
    let zone: TimeZone
    let shift: Bool
    var id: Int { start }
    var mid: Date { Date(timeIntervalSince1970: Double(start) + Double(observedEnd - start) / 2) }
    var timeLabel: String { TokenTime.span(start, end, zone: zone, shift: shift) }
    func spoken(selected: Bool) -> String { (selected ? "所选时段，" : "峰值，") + description }
    var description: String {
        timeLabel + "，" + tokens.formatted() + " tokens" +
        (observedEnd < end ? "，截至 " + TokenTime.clock(observedEnd, zone: zone) : "")
    }
}

enum TokenInspection {
    static func step(_ bins: [TokenBucket], from current: Int, forward: Bool) -> Int? {
        guard let index = bins.firstIndex(where: { $0.start == current }) else { return nil }
        let next = index + (forward ? 1 : -1)
        return bins.indices.contains(next) ? bins[next].start : nil
    }

    static func lookup(_ time: TimeInterval, in span: Range<Int>, through: Int, grain: TokenGrain) -> Int? {
        guard let stamp = Int(exactly: time.rounded(.down)), span.contains(stamp), stamp <= through else { return nil }
        let width = grain.rawValue * 60
        return span.lowerBound + (stamp - span.lowerBound) / width * width
    }
}

// Build prefix sums for the selected local day. Changing grain or inspecting a point only
// visits the visible bins, even when the session index covers several months.
struct TokenCurveDay {
    let start, end, through: Int
    let zone: TimeZone
    private let prefix: [Int64]

    init(day: Date, minutes: [Int: Int64], asOf: Date, calendar: Calendar = .current) {
        zone = calendar.timeZone
        let interval = calendar.dateInterval(of: .day, for: day)!
        start = Int(interval.start.timeIntervalSince1970)
        end = Int(interval.end.timeIntervalSince1970)
        through = min(end, Int(asOf.timeIntervalSince1970.rounded(.down)))
        var counts: [Int64] = [0]
        var sum: Int64 = 0
        for minute in stride(from: start, to: min(end, through + 1), by: 60) {
            sum += minutes[minute, default: 0]
            counts.append(sum)
        }
        prefix = counts
    }

    func buckets(_ grain: TokenGrain, in range: Range<Int>) -> [TokenBucket] {
        let lower = max(start, range.lowerBound), upper = min(end, range.upperBound)
        guard upper > lower, lower <= through else { return [] }
        let seconds = 60 * grain.rawValue
        return stride(from: lower, to: min(upper, through + 1), by: seconds).map { begin in
            let stop = min(begin + seconds, upper)
            let left = (begin - start) / 60
            let right = min((stop - start + 59) / 60, prefix.count - 1)
            return TokenBucket(start: begin, end: stop, observedEnd: min(stop, through),
                               tokens: prefix[right] - prefix[left], zone: zone, shift: end - start != 86400)
        }
    }
}

struct TokenConsumptionCurve: View {
    let day: TokenCurveDay
    @Binding var grain: TokenGrain
    @State private var hourStart: Int?
    @State private var inspected: Int?
    @State private var showBars = false
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool

    init(day: TokenCurveDay, grain: Binding<TokenGrain>) {
        self.day = day
        _grain = grain
    }

    #if OFFLINE_PREVIEW
    init(day: TokenCurveDay, preview grain: TokenGrain, bars: Bool, selected: Int) {
        self.init(day: day, grain: .constant(grain))
        _showBars = State(initialValue: bars)
        _inspected = State(initialValue: selected)
        _hourStart = State(initialValue: day.start + (selected - day.start) / 3600 * 3600)
    }
    #endif

    var body: some View {
        let hours = day.buckets(.hour, in: day.start..<day.end)
        if let hour = hours.first(where: { $0.start == hourStart }) ?? hours.max(by: { $0.tokens < $1.tokens }) {
            let span = grain.showsOneHour ? hour.start..<hour.end : day.start..<day.end
            let bins = grain == .hour ? hours : day.buckets(grain, in: span)
            if let focus = bins.first(where: { $0.start == inspected }) ?? bins.max(by: { $0.tokens < $1.tokens }) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        if !grain.showsOneHour {
                            Text(LocalLabel.date.string(from: dateOf(day.start))).font(.subheadline.weight(.semibold))
                        } else {
                            Picker("查看小时", selection: Binding(get: { hour.start }, set: { hourStart = $0; inspected = nil })) {
                                ForEach(hours) { bin in Text(hourLabel(bin)).tag(bin.start) }
                            }
                            .labelsHidden().fixedSize().controlSize(.small)
                            .accessibilityLabel("查看小时")
                        }
                        Spacer(minLength: 2)
                        Picker("时间粒度", selection: Binding(get: { grain }, set: { newGrain in
                            if newGrain.showsOneHour && !grain.showsOneHour {
                                hourStart = hours.first { $0.start <= focus.start && focus.start < $0.end }?.start
                            }
                            if inspected != nil && newGrain.rawValue < grain.rawValue {
                                let children = day.buckets(newGrain, in: focus.start..<focus.end)
                                inspected = children.max { $0.tokens < $1.tokens }?.start
                            } else if inspected != nil || (grain.showsOneHour && !newGrain.showsOneHour) {
                                let width = 60 * newGrain.rawValue
                                inspected = day.start + (focus.start - day.start) / width * width
                            }
                            grain = newGrain
                        })) {
                            ForEach(TokenGrain.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                        .accessibilityLabel("时间粒度")
                        Picker("图表样式", selection: $showBars) {
                            Text("曲线").tag(false)
                            Text("柱形").tag(true)
                        }
                        .labelsHidden().controlSize(.small).fixedSize().accessibilityLabel("图表样式")
                    }
                    plot(bins, span: span, focus: focus)
                        .focusable()
                        .focused($focused)
                        .onKeyPress(.leftArrow) { move(bins, focus, forward: false); return .handled }
                        .onKeyPress(.rightArrow) { move(bins, focus, forward: true); return .handled }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(LocalLabel.date.string(from: dateOf(day.start)) + "，" + grain.label + "用量")
                        .accessibilityValue(focus.spoken(selected: inspected == focus.start))
                        .accessibilityAdjustableAction { direction in
                            move(bins, focus, forward: direction == .increment)
                        }
                    HStack(spacing: 6) {
                        Text(inspected == focus.start ? "所选时段" : "峰值").foregroundStyle(.secondary)
                        Text(focus.timeLabel)
                        Spacer(minLength: 0)
                        Text(focus.tokens.formatted() + " tokens").fontWeight(.semibold).foregroundStyle(tokenTeal)
                    }
                    .font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).textSelection(.enabled)
                    HStack(spacing: 8) {
                        if grain.showsOneHour { Text(LocalLabel.date.string(from: dateOf(day.start))) }
                        if focus.observedEnd < focus.end {
                            Text("截至 " + TokenTime.clock(focus.observedEnd, zone: day.zone))
                        }
                        Spacer(minLength: 0)
                        if inspected == focus.start {
                            Button("回到峰值") { inspected = nil }.buttonStyle(.link)
                        }
                        stepButton(bins, focus, forward: false)
                        stepButton(bins, focus, forward: true)
                    }
                    .font(.caption).foregroundStyle(.secondary).controlSize(.small)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onChange(of: day.start) { _, _ in hourStart = nil; inspected = nil }
            }
        } else { Text("该日期尚无可显示的记录。").foregroundStyle(.secondary) }
    }

    private func hourLabel(_ bin: TokenBucket) -> String {
        TokenTime.clock(bin.start, zone: bin.zone) + (bin.shift ? " " + TokenTime.offset(bin.start, zone: bin.zone) : "")
    }

    private func move(_ bins: [TokenBucket], _ focus: TokenBucket, forward: Bool) {
        if let next = TokenInspection.step(bins, from: focus.start, forward: forward) { inspected = next }
    }

    private func stepButton(_ bins: [TokenBucket], _ focus: TokenBucket, forward: Bool) -> some View {
        let label = forward ? "后一时段" : "前一时段"
        return Button { move(bins, focus, forward: forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left").frame(width: 17)
        }
        .accessibilityLabel(label)
        .help(label)
        .disabled(TokenInspection.step(bins, from: focus.start, forward: forward) == nil)
    }

    private func plot(_ bins: [TokenBucket], span: Range<Int>, focus: TokenBucket) -> some View {
        let lower = span.lowerBound, upper = span.upperBound
        let ticks = stride(from: lower, to: upper, by: grain.showsOneHour ? 900 : 4 * 3600)
            .filter { upper - $0 >= (upper - lower) / 10 }.map(dateOf)
        let peak = Double(bins.map(\.tokens).max() ?? 0)
        let increased = contrast == .increased
        let axis = Color.primary.opacity(increased ? 1 : 0.84)
        return Chart {
            if showBars {
                ForEach(bins.filter { $0.tokens > 0 }) { bin in
                    let inset = Double(bin.observedEnd - bin.start) * 0.12
                    RectangleMark(xStart: .value("开始", dateOf(bin.start).addingTimeInterval(inset)),
                                  xEnd: .value("结束", dateOf(bin.observedEnd).addingTimeInterval(-inset)),
                                  yStart: .value("基线", Int64(0)), yEnd: .value("Tokens", bin.tokens))
                        .foregroundStyle(bin.id == focus.id ? tokenTeal : tokenTeal.opacity(increased ? 0.94 : 0.81)).cornerRadius(2)
                        .accessibilityLabel(bin.timeLabel).accessibilityValue(bin.tokens.formatted() + " tokens")
                }
            } else if bins.count == 1 {
                RuleMark(xStart: .value("开始", dateOf(focus.start)), xEnd: .value("已观测至", dateOf(focus.observedEnd)),
                         y: .value("Tokens", focus.tokens))
                    .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round)).foregroundStyle(tokenTeal)
                    .accessibilityLabel(focus.timeLabel).accessibilityValue(focus.tokens.formatted() + " tokens")
            } else {
                ForEach(bins) { bin in
                    AreaMark(x: .value("时段", bin.mid), y: .value("Tokens", bin.tokens))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [tokenTeal.opacity(0.17), tokenTeal.opacity(0.015)],
                                                        startPoint: .top, endPoint: .bottom))
                        .accessibilityHidden(true)
                    LineMark(x: .value("时段", bin.mid), y: .value("Tokens", bin.tokens))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)).foregroundStyle(tokenTeal)
                        .accessibilityLabel(bin.timeLabel).accessibilityValue(bin.tokens.formatted() + " tokens")
                }
                RuleMark(x: .value("选中时段", focus.mid))
                    .lineStyle(StrokeStyle(lineWidth: increased ? 2 : 1.5, dash: [4, 3])).foregroundStyle(tokenTeal)
                    .accessibilityHidden(true)
            }
            PointMark(x: .value("选中时段", focus.mid), y: .value("Tokens", focus.tokens))
                .symbol {
                    Circle().fill(tokenTeal)
                        .overlay { Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2) }
                        .frame(width: increased ? 10 : 9, height: increased ? 10 : 9)
                }
                .accessibilityHidden(true)
        }
        .chartXScale(domain: dateOf(lower)...dateOf(upper))
        .chartYScale(domain: 0...max(1, peak * 1.08))
        .chartXAxis {
            AxisMarks(values: ticks) { mark in
                if let date = mark.as(Date.self) { AxisValueLabel { Text(clockText(date)).foregroundStyle(axis) } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { mark in
                AxisGridLine()
                if let n = mark.as(Double.self), let integer = Int64(exactly: n) {
                    AxisValueLabel { Text(curveTokens(integer)).foregroundStyle(axis) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let frame = geometry[anchor]
                    Color.clear.contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in
                            inspect(tap.location, frame: frame, proxy: proxy, span: span)
                        })
                        .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { drag in
                            inspect(drag.location, frame: frame, proxy: proxy, span: span)
                        })
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: 129)
    }

    private func inspect(_ point: CGPoint, frame: CGRect, proxy: ChartProxy, span: Range<Int>) {
        guard frame.contains(point),
              let time = proxy.value(atX: point.x - frame.minX, as: Date.self) else { return }
        guard let bucket = TokenInspection.lookup(time.timeIntervalSince1970, in: span,
                                                  through: day.through, grain: grain) else { return }
        if !focused { focused = true }
        if inspected != bucket { inspected = bucket }
    }
}
