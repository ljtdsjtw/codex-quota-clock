import SwiftUI

enum FeeAnimation {
    static func enabled(clock: FeeClock, at date: Date, onAC: Bool, visible: Bool,
                        reduceMotion: Bool, lowPower: Bool) -> Bool {
        onAC && visible && !reduceMotion && !lowPower && clock.total > 0 &&
        date >= clock.start && date < clock.end
    }
}

// A visible panel can still have its price scrolled out of the viewport.
// Only run the per-second timeline while a part of the amount can be seen.
private struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    final class Probe: NSView {
        var update: (Bool) -> Void = { _ in }
        private var observers: [NSObjectProtocol] = []
        private var queued = false
        private var last: Bool?

        private func stopWatching() {
            for token in observers { NotificationCenter.default.removeObserver(token) }
            observers.removeAll()
        }

        private func watch(_ name: Notification.Name, object: AnyObject) {
            let token = NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) {
                [weak self] _ in self?.publish()
            }
            observers.append(token)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopWatching()
            if let window {
                watch(NSWindow.didChangeOcclusionStateNotification, object: window)
                watch(NSWindow.didMiniaturizeNotification, object: window)
                watch(NSWindow.didDeminiaturizeNotification, object: window)
                watch(NSWindow.didResizeNotification, object: window)
                postsFrameChangedNotifications = true
                watch(NSView.frameDidChangeNotification, object: self)
                if let clip = enclosingScrollView?.contentView {
                    clip.postsBoundsChangedNotifications = true
                    watch(NSView.boundsDidChangeNotification, object: clip)
                }
            }
            publish()
        }

        func publish() {
            guard !queued else { return }
            queued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                queued = false
                let shown = window?.isVisible == true && window?.occlusionState.contains(.visible) == true &&
                    window?.isMiniaturized == false && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
                guard shown != last else { return }
                last = shown
                update(shown)
            }
        }

        deinit { stopWatching() }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.update = { visible = $0 }
        return probe
    }

    func updateNSView(_ nsView: Probe, context: Context) { nsView.update = { visible = $0 } }
}

struct LiveFee: View {
    let clock: FeeClock
    let onAC: Bool
    let now: Date
    let size: CGFloat
    var rounded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var firstTick = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    var body: some View {
        Group {
            if FeeAnimation.enabled(clock: clock, at: now, onAC: onAC, visible: visible,
                                    reduceMotion: reduceMotion, lowPower: lowPower) {
                TimelineView(.periodic(from: firstTick, by: 1)) { tick in
                    ImpactAmount(previous: clock.digits(at: tick.date.addingTimeInterval(-1)),
                                 amount: clock.digits(at: tick.date), tickSecond: Int(tick.date.timeIntervalSince1970),
                                 size: size, rounded: rounded)
                }
            } else {
                Text(Cost.displayCNY(clock.value(at: now)))
                    .font(.system(size: size, weight: .semibold, design: rounded ? .rounded : .default))
                    .padding(.top, size * 0.27).padding(.bottom, size * 0.07)
            }
        }.monospacedDigit().background(WindowVisibility(visible: $visible))
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
    }
}

struct DesktopFeeCard: View {
    @ObservedObject var model: Model
    @AppStorage("monthlyCNY") private var monthly = Cost.defaultMonthly

    var body: some View {
        DesktopFeeContent(clock: model.snapshot?.week?.feeClock(monthly: monthly), pace: model.visibleWeek,
                          status: model.status, stale: model.stale, onAC: model.onAC, now: model.now)
    }
}

struct DesktopFeeContent: View {
    nonisolated static let cardSize = NSSize(width: 218, height: 116)
    static let inset: CGFloat = 15

    // Fit the longest four-decimal reading once per price, even across a carry.
    static func amountSize(for clock: FeeClock) -> CGFloat {
        switch clock.digits(at: clock.end).count {
        case ...9: return 30
        case ...11: return 24
        case 12: return 22
        default: return 21
        }
    }

    let clock: FeeClock?
    let pace: Pace?
    let status: WeekStatus
    let stale: Bool
    let onAC: Bool
    let now: Date

    private var hasReading: Bool {
        (status == .available || status == .outdated) && clock != nil && pace != nil
    }
    private var quotaLabel: String { stale || status == .outdated ? "上次剩余 " : "本周剩余 " }

    var weekMeter: WeekMeter? {
        guard hasReading, status == .available else { return nil }
        return WeekMeter(pace, stale: stale)
    }

    var spoken: String {
        guard hasReading, let clock, let pace else { return status.title }
        let amount = String(format: "%.2f 元", clock.value(at: now))
        let used = String(format: "%.2f 元", clock.total * pace.used)
        let quota = pct(pace.quotaLeft).replacingOccurrences(of: "<", with: "小于")
            .replacingOccurrences(of: ">", with: "大于")
        let balance = amount + "，" + quotaLabel + quota + "，已用分摊 " + used
        let detail = weekMeter.map { "。" + $0.spoken } ?? ""
        return balance + detail + (onAC ? "，接通电源" : "，电池供电")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Codex · 本周时间分摊")
                Spacer()
                Image(systemName: onAC ? "powerplug.fill" : "battery.75percent")
            }.font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.79))
            if hasReading, let pace, let clock {
                LiveFee(clock: clock, onAC: onAC, now: now,
                        size: Self.amountSize(for: clock), rounded: true)
                    .foregroundStyle(Color(red: 216/255, green: 1, blue: 228/255))
                    .frame(height: 46)
                Text(quotaLabel + pct(pace.quotaLeft) + " · 已用 " + Cost.displayCNY(clock.total * pace.used))
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .font(.caption).foregroundStyle(.white)
                if let weekMeter { DesktopWeekRail(meter: weekMeter) }
            } else {
                Text(status.title).foregroundStyle(.white)
            }
        }.padding(.horizontal, Self.inset).frame(width: Self.cardSize.width, height: Self.cardSize.height)
            .background(Color(red: 0.055, green: 0.18, blue: 0.18), in: RoundedRectangle(cornerRadius: 18))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Codex 本周时间分摊")
            .accessibilityValue(spoken)
    }
}
