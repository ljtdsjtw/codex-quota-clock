import SwiftUI

/// Both quantities are fractions **remaining** in the same week.
/// The desktop rail and menu icon never substitute a shorter window.
struct WeekMeter {
    private let pace: Pace
    var balance: Double { pace.quotaLeft }
    var time: Double { pace.timeLeft }
    var detail: String { "时间剩余 " + pct(time) + "  ·  " + pace.comparison }
    var spoken: String {
        ("本周时间剩余 " + pct(time) + "，" + pace.comparison)
            .replacingOccurrences(of: "<", with: "小于")
            .replacingOccurrences(of: ">", with: "大于")
    }

    init?(_ pace: Pace?, stale: Bool) {
        guard !stale, let pace, pace.duration == 604800, pace.remaining > 0,
              (0...1).contains(pace.timeLeft), (0...1).contains(pace.quotaLeft) else { return nil }
        self.pace = pace
    }

    // Snap both marks to the same grid. Only the two endpoints can produce
    // an empty or a completely full rail, even for very small remainders.
    func positions(columns: Int) -> (fill: Int, mark: Int) {
        precondition(columns >= 2)
        func snap(_ fraction: Double) -> Int {
            if fraction == 0 { return 0 }
            if fraction == 1 { return columns }
            return min(columns - 1, max(1, Int((fraction * Double(columns)).rounded())))
        }
        return (snap(balance), snap(time))
    }
}

struct WeekSymbol: Equatable, Sendable {
    let fill: Int
    let mark: Int
    // Half-point steps leave the silhouette unchanged on a Retina display
    // until either quantity reaches the next visible column.
    static let columns = 28

    init(_ meter: WeekMeter) {
        (fill, mark) = meter.positions(columns: Self.columns)
    }

    // MenuBarExtra can ask for the same icon on each model update. Keep
    // only the most recent template, independent of the selected appearance.
    @MainActor private static var last: (value: Self, image: NSImage)?
    @MainActor var image: NSImage {
        if let last = Self.last, last.value == self { return last.image }
        let symbol = NSImage(size: NSSize(width: 18, height: 14), flipped: false) { _ in
            let span = CGFloat(Self.columns) / 2
            let track = NSRect(x: 2, y: 6, width: span, height: 6)
            let rail = NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5)
            NSColor.black.withAlphaComponent(0.46).setFill()
            rail.fill()
            NSColor.black.setFill()
            if fill > 0 {
                NSGraphicsContext.saveGraphicsState()
                rail.addClip()
                NSRect(x: 2, y: 6, width: CGFloat(fill) / 2, height: 6).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            let x = 2 + CGFloat(mark) / 2
            let pointer = NSBezierPath()
            pointer.move(to: NSPoint(x: x - 2, y: 1))
            pointer.line(to: NSPoint(x: x, y: 4.5))
            pointer.line(to: NSPoint(x: x + 2, y: 1))
            pointer.close()
            pointer.fill()
            return true
        }
        symbol.isTemplate = true
        Self.last = (self, symbol)
        return symbol
    }
}

struct DesktopWeekRail: View {
    let meter: WeekMeter
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { box in
            let grid = max(1, scale)
            let columns = max(2, Int(((box.size.width - 6) * grid).rounded(.down)))
            let pos = meter.positions(columns: columns)
            let width = CGFloat(columns) / grid
            let x = CGFloat(pos.mark) / grid
            let high = contrast == .increased
            let ink = high ? Color.white : Color(red: 0.52, green: 0.95, blue: 0.82)
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color(red: 0.25, green: 0.50, blue: 0.47))
                    .frame(width: width, height: 4)
                Capsule().fill(ink)
                    .frame(width: CGFloat(pos.fill) / grid, height: 4)
                Path { pointer in
                    pointer.move(to: CGPoint(x: x, y: 5.5))
                    pointer.addLine(to: CGPoint(x: x + 3, y: 10))
                    pointer.addLine(to: CGPoint(x: x - 3, y: 10))
                    pointer.closeSubpath()
                }.fill(high ? Color.white : Color(red: 1, green: 0.81, blue: 0.51))
            }
            .offset(x: 3)
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }
}
