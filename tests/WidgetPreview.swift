import AppKit
import SwiftUI
import WidgetKit

@main @MainActor
enum WidgetPreview {
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 0, minute: 4))!
    static func sample(age: Double = 600, left: Double = 145000, used: Double = 0.01,
                       monthly: Double = 1000000, minutes: Int = 10080, plan: String? = "prolite") -> WidgetData {
        WidgetData(week: QuotaWindow(usedPercent: used, windowDurationMins: minutes,
            resetsAt: now.addingTimeInterval(left).timeIntervalSince1970),
            synced: now.addingTimeInterval(-age), monthly: monthly, planType: plan)
    }

    static func pair(_ data: WidgetData?, _ scheme: ColorScheme, narrow: Bool = false, mono: Bool = false, at: Date? = nil) -> some View {
        HStack(spacing: 12) {
            ForEach([false, true], id: \.self) { medium in
                let entry = QuotaEntry(date: at ?? now, snapshot: data)
                Group {
                    if mono {
                        QuotaTileContent(entry: entry, medium: medium, colors: QuotaPalette(scheme: scheme), nativeColors: false)
                    } else {
                        QuotaTile(entry: entry, medium: medium)
                    }
                }
                    .padding(narrow ? 16 : 14)
                    .frame(width: medium ? 338 : 158, height: 158)
                    .background(QuotaPalette(scheme: scheme).surface, in: RoundedRectangle(cornerRadius: 21))
            }
        }
    }

    static func save(_ view: some View, _ name: String, _ scheme: ColorScheme) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = rep.representation(using: .png, properties: [:])!
        let path = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        try png.write(to: path)
    }

    static func main() throws {
        verify()
        _ = NSApplication.shared
        if CommandLine.arguments[2] == "America/Los_Angeles" {
            let sync = ISO8601DateFormatter().date(from: "2026-11-01T08:55:00Z")!
            let week = QuotaWindow(usedPercent: 0.01, windowDurationMins: 10080,
                                   resetsAt: sync.addingTimeInterval(600).timeIntervalSince1970)
            let data = WidgetData(week: week, synced: sync, monthly: 1000000)
            try save(pair(data, .light, narrow: true, at: sync).padding(12).background(Color.gray.opacity(0.3)),
                     "fallback", .light)
            return
        }
        for scheme in [ColorScheme.light, .dark] {
            let panel = VStack(spacing: 12) {
                pair(sample(), scheme, narrow: true)
                pair(sample(age: 1800, left: 3200, used: 99.99), scheme)
                pair(sample(age: -60), scheme)
                pair(sample(age: 0, left: 60, used: 100, plan: nil), scheme, narrow: true)
            }.padding(12).background(Color.gray.opacity(0.3))
            let mono = VStack(spacing: 12) {
                pair(sample(age: 0, left: 501000, used: 12.3, monthly: 690), scheme, mono: true)
                pair(sample(age: 1800, left: 602950, used: 0.01), scheme, narrow: true, mono: true)
                pair(sample(age: 0, left: 0), scheme, mono: true)
                pair(sample(age: 0, left: 59, used: 75, monthly: -1, plan: nil), scheme, mono: true)
            }.padding(12).background(Color.gray.opacity(0.3))
            try save(mono, scheme == .light ? "mono-light" : "mono-dark", scheme)
            try save(panel, scheme == .light ? "after-light" : "after-dark", scheme)
        }
    }
}
