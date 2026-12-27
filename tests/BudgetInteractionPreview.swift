import AppKit
import SwiftUI

@main @MainActor enum BudgetInteractionPreview {
    static let directory = URL(fileURLWithPath: CommandLine.arguments[1])

    static func render(_ name: String, date: String = "2027-01-15T16:00:00+08:00", seconds: Double = 302400,
                       used: Double = 22, reserve: Int = 5, zone: String = "Asia/Shanghai", dark: Bool = false,
                       stale: Bool = false, readOnly: Bool = false) throws {
        let model = Model()
        let now = ISO8601DateFormatter().date(from: date)!
        let week = QuotaWindow(usedPercent: used, windowDurationMins: 10080,
                               resetsAt: now.timeIntervalSince1970 + seconds)
        model.now = now
        model.snapshot = Snapshot(accountId: nil, rateLimits: Limit(primary: week, secondary: nil),
                                  rateLimitsByLimitId: nil)
        model.updated = now.addingTimeInterval(stale ? -1800 : 0)
        var value = reserve
        var writes = 0
        let binding = Binding(get: { value }, set: { value = $0; writes += 1 })
        let view = BudgetPopover(model: model, reserve: binding)
            .environment(\.timeZone, TimeZone(identifier: zone)!)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.colorScheme, dark ? .dark : .light).disabled(readOnly)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let frame = CGRect(origin: .zero, size: host.fittingSize)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.appearance = host.appearance
        panel.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        precondition(!panel.isVisible && frame.width == 350)
        try rep.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name + ".png"))
        print(name, frame.size)
        var sliders = 0
        func inspect(_ view: NSView) {
            if let slider = view as? NSSlider {
                sliders += 1
                precondition(slider.isEnabled == !readOnly && slider.numberOfTickMarks == 0)
                let position = (slider.doubleValue - slider.minValue) / (slider.maxValue - slider.minValue)
                precondition(abs(position * 100 - Double(reserve)) < 0.0001, "\(name): \(position), \(reserve)")
            } else if let stepper = view as? NSStepper {
                precondition(stepper.increment == 1 && stepper.isEnabled == !readOnly)
            } else { view.subviews.forEach(inspect) }
        }
        inspect(host)
        precondition(sliders == 1 && writes == 0)
        for up in [false, true, true, false] {
            let before = value
            let expected = readOnly ? before : min(100, max(0, before + (up ? 1 : -1)))
            writes = 0
            let result = BudgetPopover.step(binding, up: up, enabled: !readOnly)
            precondition(result == (readOnly ? .ignored : .handled))
            precondition(value == expected && writes == (before == expected ? 0 : 1))
        }
    }

    static func main() throws {
        _ = NSApplication.shared
        BudgetTests.run()
        try render("normal")
        try render("west", zone: "America/Los_Angeles")
        try render("midnight", date: "2027-01-15T23:55:00+08:00", seconds: 7200, used: 74, reserve: 8, dark: true)
        try render("fraction", seconds: 3601, used: 94.9801)
        try render("near", seconds: 35, used: 37.45, reserve: 0)
        try render("fold", date: "2026-11-01T01:45:00-07:00", seconds: 1800, zone: "America/Los_Angeles", dark: true)
        try render("all", used: 2, reserve: 100)
        try render("outdated", stale: true, readOnly: true)
        try render("readonly", reserve: 8, readOnly: true)
        try render("expired", seconds: 0)
        try render("under", seconds: 30, used: 94.999)
        try render("empty", used: 100, reserve: 0)
        try render("last-minute", date: "2027-01-15T23:59:45+08:00", seconds: 45, used: 80)
        try render("week", seconds: 604800, used: 0, reserve: 0)
        try render("threshold", used: 95, reserve: 5)
        let constant = Binding.constant(5)
        _ = BudgetPopover.step(constant, up: true, enabled: true)
        precondition(constant.wrappedValue == 5)
        print("Budget controls and offscreen checks passed")
    }
}
