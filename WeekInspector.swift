import SwiftUI

// The hit testing and drawing code share point-space geometry. All readouts
// reference actual observations, including when the chart interpolates a gap.
enum WeekPlot {
    static func frame(in size: CGSize) -> CGRect {
        CGRect(x: 40, y: 9, width: max(1, size.width - 94), height: max(1, size.height - 30))
    }
    static func fraction(at point: CGPoint, in size: CGSize) -> Double? {
        let plot = frame(in: size)
        guard point.x.isFinite, point.y.isFinite, point.y >= 0, point.y <= plot.maxY + 5,
              point.x >= plot.minX - 3, point.x <= plot.maxX + 3 else { return nil }
        return min(1, max(0, (point.x - plot.minX) / plot.width))
    }
}

enum WeekSelection: Equatable {
    case reading(Int)
    case gap(Int, Int)

    static func lookup(_ target: Double?, samples: [CGPoint], duration: TimeInterval,
                       snap: CGFloat = 0) -> Self? {
        guard let target = target.map({ CGFloat($0) }), target.isFinite, duration.isFinite, duration > 0,
              let first = samples.first, let last = samples.last,
              first.x - snap <= target, target <= last.x + snap else { return nil }
        var low = 0, high = samples.count
        while low < high {
            let mid = low + (high - low) / 2
            if samples[mid].x < target { low = mid + 1 } else { high = mid }
        }
        if low == 0 { return .reading(0) }
        if low == samples.count { return .reading(low - 1) }
        let a = samples[low - 1], b = samples[low]
        let left = target - a.x, right = b.x - target
        // A three-point target covers over an hour on a compact weekly axis.
        // Keep the center of every unsampled interval selectable as a gap.
        let radius = min(snap, (b.x - a.x) * 0.15)
        if left > radius, right > radius, (b.x - a.x) * duration > WeeklyUsageTrace.gapInterval + 0.000001 {
            return .gap(low - 1, low)
        }
        return .reading(left <= right ? low - 1 : low)
    }

    static func step(from selection: Self?, forward: Bool, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let index: Int
        switch selection {
        case .reading(let i): index = i + (forward ? 1 : -1)
        case .gap(let a, let b): index = forward ? b : a
        case nil: index = forward ? 0 : count - 1
        }
        return min(count - 1, max(0, index))
    }

    static func spoken(_ selection: Self?, detail: String?, pinned: Bool, latest: CGPoint?) -> String {
        let value = detail ?? latest.map { "最新已用 " + pct($0.y) } ?? "等待采样"
        var text = pinned ? "已固定，" : ""
        if case .reading(let i) = selection { text += "第 \(i + 1) 个读数，" }
        return text + value.replacingOccurrences(of: "  ·  ", with: "，")
            .replacingOccurrences(of: " – ", with: " 至 ")
            .replacingOccurrences(of: "<", with: "小于")
            .replacingOccurrences(of: ">", with: "大于")
    }

    func description(samples: [CGPoint], clock: FeeClock) -> String {
        func stamp(_ index: Int) -> String {
            let date = clock.start.addingTimeInterval(samples[index].x * clock.end.timeIntervalSince(clock.start))
            return ClockStamp.short(date)
        }
        switch self {
        case .reading(let i):
            return stamp(i) + "  ·  已用 " + pct(samples[i].y) + "  ·  剩余 " + pct(1 - Double(samples[i].y))
        case .gap(let a, let b):
            return stamp(a) + " – " + stamp(b) + "  ·  采样空档"
        }
    }
}

struct WeekInspector<Plot: View, Legend: View>: View {
    let samples: [CGPoint]
    let readings: [Observation]
    @Binding var highlighted: Observation?
    let clock: FeeClock
    let preview: Double?
    let plot: Plot
    let legend: Legend
    @Environment(\.colorScheme) private var scheme
    @State private var hover: Double?
    @State private var pinned: Double?
    @FocusState private var focused: Bool

    private func lookup(_ x: Double?, snap: CGFloat = 0) -> WeekSelection? {
        WeekSelection.lookup(x, samples: samples, duration: clock.end.timeIntervalSince(clock.start), snap: snap)
    }

    private func select(_ index: Int) {
        guard samples.indices.contains(index) else { return }
        hover = nil
        pinned = samples[index].x
        highlighted = readings[index]
    }

    private func clearPin() {
        hover = nil
        pinned = nil
        highlighted = nil
    }

    private func move(_ forward: Bool, from current: WeekSelection?) {
        // Key repeats can arrive before SwiftUI has rendered the previous selection.
        let latest = lookup(pinned) ?? current
        if let index = WeekSelection.step(from: latest, forward: forward, count: samples.count) {
            select(index)
        }
    }

    private func tap(_ x: Double?, snap: CGFloat) {
        // In a 351-point plot a three-point radius spans 86 minutes.
        let target = lookup(x, snap: snap)
        if target == lookup(pinned) {
            clearPin()
            hover = x
        } else if case .reading(let index) = target {
            select(index)
        } else {
            clearPin()
            if target != nil { pinned = x }
        }
    }

    private func cursor(_ current: WeekSelection, in size: CGSize) -> some View {
        let rect = WeekPlot.frame(in: size)
        let palette = QuotaPalette(scheme: scheme)
        func x(_ index: Int) -> CGFloat { rect.minX + samples[index].x * rect.width }
        return Canvas { ctx, _ in
            func dot(_ index: Int) {
                let y = rect.maxY - samples[index].y * rect.height
                let spot = CGRect(x: x(index) - 3.5, y: y - 3.5, width: 7, height: 7)
                ctx.fill(Path(ellipseIn: spot.insetBy(dx: -1.5, dy: -1.5)), with: .color(palette.surface))
                ctx.fill(Path(ellipseIn: spot), with: .color(palette.accent))
            }
            switch current {
            case .reading(let i):
                let line = CGRect(x: x(i) - 0.5, y: rect.minY, width: 1, height: rect.height)
                ctx.fill(Path(line), with: .color(palette.accent.opacity(0.6)))
                dot(i)
            case .gap(let a, let b):
                let range = CGRect(x: x(a), y: rect.minY, width: x(b) - x(a), height: rect.height)
                ctx.fill(Path(range), with: .color(palette.marker.opacity(0.12)))
                dot(a)
                dot(b)
            }
        }.allowsHitTesting(false)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = CGSize(width: geometry.size.width, height: 110)
            let snap = 3 / WeekPlot.frame(in: size).width
            let selected = lookup(pinned) ?? lookup(hover ?? preview, snap: snap)
            let detail = selected?.description(samples: samples, clock: clock)
            VStack(alignment: .leading, spacing: 3) {
                plot
                    .frame(height: size.height)
                    .overlay { if let selected { cursor(selected, in: size) } }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard pinned == nil else { return }
                        switch phase {
                        case .active(let point):
                            // Preserve the exact position if new readings fill this gap.
                            hover = WeekPlot.fraction(at: point, in: size)
                        case .ended: hover = nil
                        }
                    }
                    .onTapGesture { point in
                        tap(WeekPlot.fraction(at: point, in: size), snap: snap)
                        focused = true
                    }
                    .focusable(!samples.isEmpty)
                    .focused($focused)
                    .onKeyPress(.leftArrow) { move(false, from: selected); return .handled }
                    .onKeyPress(.rightArrow) { move(true, from: selected); return .handled }
                    .onKeyPress(.home) { select(0); return .handled }
                    .onKeyPress(.end) { select(samples.count - 1); return .handled }
                    .onKeyPress(.escape) {
                        guard pinned != nil else { return .ignored }
                        clearPin()
                        return .handled
                    }
                    .onChange(of: readings) { _, fresh in
                        guard let pinned else { return }
                        switch lookup(pinned) {
                        case .reading(let i) where fresh[i] == highlighted: break
                        case .gap where highlighted == nil: break
                        default: clearPin()
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("本周累计用量，共 \(samples.count) 个实测点")
                    .accessibilityValue(WeekSelection.spoken(selected, detail: detail, pinned: pinned != nil,
                                                             latest: samples.last))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: move(true, from: selected)
                        case .decrement: move(false, from: selected)
                        @unknown default: break
                        }
                    }
                    .accessibilityActions {
                        if !samples.isEmpty {
                            Button("首个读数") { select(0) }
                            Button("最新读数") { select(samples.count - 1) }
                        }
                        if pinned != nil { Button("取消固定") { clearPin() } }
                    }
                    .accessibilityHidden(samples.isEmpty)
                    .help("单击固定，左右键逐点查看，Home / End 跳至首尾，Esc 取消固定")
                if let detail {
                    HStack(spacing: 4) {
                        if pinned != nil { Image(systemName: "pin.fill") }
                        Text(detail).lineLimit(1).minimumScaleFactor(0.82)
                    }
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(QuotaPalette(scheme: scheme).accent)
                    .accessibilityHidden(true)
                } else {
                    legend
                }
            }
        }.frame(height: 130)
    }
}
