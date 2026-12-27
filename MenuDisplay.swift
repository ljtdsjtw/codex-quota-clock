import SwiftUI

enum MenuDisplay: String, CaseIterable {
    case standard, compact, time, both, pace, budget

    var title: String {
        switch self {
        case .standard: return "周余额和时间刻度"
        case .compact: return "仅周余额"
        case .time: return "周余额和倒计时"
        case .pace: return "周余额和进度差（pp 为百分点）"
        case .both: return "周余额和 5 小时余额"
        case .budget: return "周预算（扣除预留）"
        }
    }

    static func countdown(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0, seconds <= 604800 else { return "—" }
        if seconds < 60 { return "<1分" }
        let minutes = Int(seconds / 60)
        if minutes >= 24 * 60 {
            let hours = minutes / 60
            return "\(hours / 24)天" + (hours % 24 == 0 ? "" : "\(hours % 24)时")
        }
        return minutes >= 60 ? "\(minutes / 60)时" + (minutes % 60 == 0 ? "" : "\(minutes % 60)分")
                             : "\(minutes)分"
    }

    func text(week: Pace?, short: Pace?, stale: Bool, budget: WeeklyBudget.Remainder? = nil,
              resetWhenEmpty: Bool = true) -> String {
        let last = stale ? "上次 " : ""
        func lane(_ value: Pace) -> String {
            if resetWhenEmpty && !stale && value.used == 1 {
                return "↻ " + Self.countdown(value.remaining)
            }
            return pct(value.quotaLeft)
        }
        guard let week else {
            if self == .both, let short { return last + "5h " + lane(short) }
            return "额度"
        }
        // Reserving the last few percent can exhaust the budget before the quota itself.
        if self != .both && resetWhenEmpty && !stale && week.used == 1 { return lane(week) }
        let balance = pct(week.quotaLeft)
        switch self {
        case .standard: return (stale ? "上次余 " : "") + balance
        case .compact: return last + balance
        case .time: return last + balance + " · " + Self.countdown(week.remaining)
        case .budget:
            if stale { return "上次余 " + balance }
            guard let budget else { return "余 " + balance }
            return "周预算 " + budget.text
        case .pace:
            guard !stale else { return last + balance }
            // Match Pace.comparison at the same tenth of a percentage point.
            let points = (abs(week.reserve) * 1000).rounded() / 10
            guard points != 0 else { return balance + " 持平" }
            let amount = points.formatted(.number.precision(.fractionLength(0...1)))
            return balance + (week.reserve > 0 ? " 多" : " 少") + amount + "pp"
        case .both:
            let weekly = last + "周 " + lane(week)
            return short.map { weekly + " · 5h " + lane($0) } ?? weekly
        }
    }
}

extension Model {
    var visibleWeek: Pace? {
        guard status == .available || status == .outdated else { return nil }
        return snapshot?.week?.progress(at: now)
    }

    var shortPace: Pace? {
        guard let updated, updated <= now, let window = snapshot?.windows.first(where: { $0.windowDurationMins == 300 }),
              window.progress(at: updated) != nil else { return nil }
        return window.progress(at: now)
    }

    func menuMeter(_ display: MenuDisplay, resetWhenEmpty: Bool) -> WeekMeter? {
        guard display == .standard, status == .available, let week = visibleWeek,
              !(resetWhenEmpty && week.used == 1) else { return nil }
        return WeekMeter(week, stale: stale)
    }

    func menuBudget(_ display: MenuDisplay, reserve: Int) -> WeeklyBudget.Remainder? {
        // Use the original percentage. A round trip through Pace.used can
        // turn an exact hundredth into a value just above the boundary.
        guard display == .budget, !stale, status == .available, let week = snapshot?.week else { return nil }
        return WeeklyBudget.Remainder(used:week.usedPercent, reserve:reserve)
    }

    func menuAccessibility(_ display: MenuDisplay, budget: WeeklyBudget.Remainder? = nil,
                           resetWhenEmpty: Bool = true) -> String {
        var phrases = [String]()
        if let week = visibleWeek {
            if resetWhenEmpty && !stale && week.used == 1 {
                phrases.append("本周额度已用尽，" + durationText(week.remaining) + "后重置")
            } else {
                phrases.append(menuSummary(using:display == .budget && !stale ? budget : nil))
                if let meter = menuMeter(display, resetWhenEmpty: resetWhenEmpty) {
                    phrases.append(meter.spoken)
                }
                if display == .pace && !stale { phrases.append(week.comparison) }
                if display == .budget, !stale, let budget { phrases.append(budget.menuDetail) }
                if display == .time { phrases.append(durationText(week.remaining) + "后重置") }
            }
        }
        if display == .both, let short = shortPace {
            let summary = resetWhenEmpty && !stale && short.used == 1
                ? "五小时额度已用尽"
                : (stale ? "五小时上次剩余 " : "五小时剩余 ") + pct(short.quotaLeft)
            phrases.append(summary + "，" + durationText(short.remaining) + "后重置")
        }
        if phrases.isEmpty { return status.title }
        return phrases.joined(separator: "。")
            .replacingOccurrences(of: "<", with: "小于")
            .replacingOccurrences(of: ">", with: "大于")
    }

    var menuSummary: String { menuSummary(using:nil) }

    func menuSummary(using budget: WeeklyBudget.Remainder?) -> String {
        guard let p = visibleWeek, let reset = snapshot?.week?.resetsAt else { return status.title }
        let date = Date(timeIntervalSince1970: reset)
        let stamp = ClockStamp.short(date)
        let balance = budget?.balanceText ?? pct(p.quotaLeft)
        return (stale ? "上次剩余 " : "本周剩余 ") + balance + "  ·  " + stamp + " 重置"
    }
}

extension WeeklyBudget.Remainder {
    var menuDetail: String { "预留目标 \(reserve)%  ·  本周可分配 " + text }
}

struct MenuReadout: View {
    @ObservedObject var model: Model
    let display: MenuDisplay
    @AppStorage("weeklyBudgetReserve") private var reserve = 5
    @AppStorage("menuResetWhenEmpty") private var resetWhenEmpty = true
    var body: some View {
        let budget = model.menuBudget(display, reserve:reserve)
        let title = display.text(week: model.visibleWeek, short: model.shortPace, stale: model.stale,
                                 budget: budget, resetWhenEmpty: resetWhenEmpty)
        let spoken = model.menuAccessibility(display, budget: budget, resetWhenEmpty: resetWhenEmpty)
        if let meter = model.menuMeter(display, resetWhenEmpty: resetWhenEmpty) {
            Image(nsImage: WeekSymbol(meter).image).accessibilityHidden(true)
        }
        Text(title)
            .monospacedDigit()
            .accessibilityLabel(spoken)
            .onChange(of: spoken, initial: true) { _, label in
                // MenuBarExtra can expose just the visual title. Wait for AppKit
                // to install it, then label only this app's own matching extra.
                DispatchQueue.main.async {
                    guard let bar = NSApp?.accessibilityExtrasMenuBar() as? NSAccessibilityProtocol,
                          let items = bar.accessibilityChildren(), items.count == 1,
                          let item = items.first as? NSAccessibilityProtocol,
                          item.accessibilityRole() == .menuBarItem,
                          item.accessibilityTitle() == title else { return }
                    item.setAccessibilityLabel(label)
                }
            }
    }
}

private struct PanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// A single scroll view preserves the panel and open sheets as data arrives.
// Only scroll when the content exceeds the usable height on this display.
struct ClockViewport<Content: View>: View {
    var heightLimit: CGFloat?
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat = 0
    @State private var screenHeight = NSScreen.main?.visibleFrame.height ?? 800

    static func height(measured: CGFloat, available: CGFloat) -> CGFloat {
        let cap = max(120, floor(available) - 36)
        return min(cap, measured > 0 ? ceil(measured) : 620)
    }

    var body: some View {
        let visibleHeight = Self.height(measured: contentHeight, available: heightLimit ?? screenHeight)
        ScrollView(.vertical) {
            content().fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { size in
                    Color.clear.preference(key: PanelHeightKey.self, value: size.size.height)
                })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 485, height: visibleHeight)
        .background(Color(nsColor: .windowBackgroundColor))
        .onPreferenceChange(PanelHeightKey.self) { height in
            if height > 0, height != contentHeight { contentHeight = height }
        }
        .background {
            if heightLimit == nil { ClockWindowProbe(value:$screenHeight) }
        }
    }
}

enum WindowPlacement {
    // All coordinates are global AppKit points, including displays left of or below the primary.
    static func resolve(_ frame: NSRect, size: NSSize, visibleFrames: [NSRect]) -> NSRect? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let screens = visibleFrames.filter {
            !$0.isInfinite && $0.size.width > 0 && $0.size.height > 0 &&
                $0.minX.isFinite && $0.maxX.isFinite &&
                $0.minY.isFinite && $0.maxY.isFinite
        }
        guard let first = screens.first else { return nil }
        let origin = frame.origin.x.isFinite && frame.origin.y.isFinite ? frame.origin :
            NSPoint(x: first.minX + 20, y: first.minY + 22)
        let rect = NSRect(origin: origin, size: size)
        if screens.contains(where: { $0.contains(rect) }) { return rect }

        let fitting = screens.filter { $0.width >= size.width && $0.height >= size.height }
        var best: NSRect?
        var mostVisible: CGFloat = -1
        var leastMove = CGFloat.infinity
        for screen in fitting.isEmpty ? screens : fitting {
            let overlap = rect.intersection(screen)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            let x = max(screen.minX, min(rect.minX, screen.maxX - size.width))
            let y = min(screen.maxY - size.height, max(rect.minY, screen.minY))
            let distance = hypot(x - rect.minX, y - rect.minY)
            if area > mostVisible || (area == mostVisible && distance < leastMove) {
                best = NSRect(origin: NSPoint(x: x, y: y), size: size)
                mostVisible = area
                leastMove = distance
            }
        }
        return best
    }
}

// AppKit keeps the title bar reachable but the bottom can slip under the
// screen when SwiftUI restores an older frame or the content grows.
struct ClockWindowProbe: NSViewRepresentable {
    @Binding var value: CGFloat

    final class Probe: NSView {
        var publish: ((CGFloat) -> Void)?
        private var repair: DispatchWorkItem?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            repair?.cancel()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            for name in [NSWindow.didChangeScreenNotification, NSWindow.didResizeNotification,
                         NSWindow.didEndLiveResizeNotification, NSWindow.didEndSheetNotification,
                         NSWindow.didBecomeKeyNotification] {
                center.addObserver(self, selector:#selector(update), name:name, object:window)
            }
            center.addObserver(self, selector:#selector(update),
                               name:NSApplication.didChangeScreenParametersNotification, object:nil)
            update(nil)
        }

        @objc private func update(_ notification: Notification?) {
            guard let window else { return }
            if notification?.name != NSWindow.didResizeNotification {
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.window === window, let screen = window.screen else { return }
                    self.publish?(screen.visibleFrame.height)
                }
            }
            scheduleRepair()
        }

        private func scheduleRepair() {
            repair?.cancel()
            let job = DispatchWorkItem { [weak self] in
                guard let self, let window = self.window, !window.inLiveResize,
                      window.attachedSheet == nil, !window.styleMask.contains(.fullScreen) else { return }
                if NSEvent.pressedMouseButtons & 1 != 0 {
                    self.scheduleRepair()
                    return
                }
                let frame = window.frame
                guard let result = WindowPlacement.resolve(frame, size:frame.size,
                    visibleFrames:NSScreen.screens.map(\.visibleFrame)), result.origin != frame.origin else { return }
                window.setFrameOrigin(result.origin)
            }
            repair = job
            DispatchQueue.main.asyncAfter(deadline:.now() + 0.18, execute:job)
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.publish = { height in if value != height { value = height } }
    }
}
