import AppKit
import SwiftUI

@main @MainActor
enum CurvePreview {
    static let zone = CommandLine.arguments[2]
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }
    static var today: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))! }
    static var midnight: Int { Int(today.timeIntervalSince1970) }
    static var asOf: Date { calendar.date(byAdding: .day, value: 1, to: today)!.addingTimeInterval(-1) }
    static func fixture(_ name: String, count: Int = 12) throws -> LocalTokenHistory {
        var files = [String: Any](), names = [String: String](), chosen = [String: String]()
        for i in 0..<count {
            let key = String(format: "demo-%08d", i)
            let title = i == 0 ? String(repeating: "跨年对话 · 图片和统计表 ", count: 7) + "最终核对" : "示例对话 \(i)"
            var minutes = [Int: Int64]()
            if i == 0 && name != "nodata" {
                if name == "fold" {
                    minutes = [midnight + 4200: 123456, midnight + 7800: 105000, midnight + 19800: 14000]
                } else {
                    for hour in 0..<24 {
                        let n = Int64(3000 + (hour * 3301 % 15000))
                        minutes[midnight + hour * 3600 + 600] = n
                    }
                    minutes[midnight + 23 * 3600 + 600] = name == "large" ? 9_200_000_100_000_000 : 45678
                    minutes[midnight - 365 * 86400 + 3600] = 86
                    for j in 1...10 { minutes[midnight - j * 86400] = Int64(8700 * j / 3) }
                }
            }
            var hours = [Int: Int64]()
            for (minute, count) in minutes { hours[(minute / 3600) * 3600, default: 0] += count }
            let latest = minutes.keys.max() ?? 0
            let total = minutes.values.reduce(0, +)
            let file: [String: Any] = ["id":key, "account":"", "total":total, "turnTokens":total,
                "turnAt":midnight - i, "latestAt":latest, "latest":minutes[latest] ?? 0, "weeks":[:], "mtime":0, "size":0,
                "minutes":Dictionary(uniqueKeysWithValues: minutes.map { (String($0.key), $0.value) }),
                "hours":Dictionary(uniqueKeysWithValues: hours.map { (String($0.key), $0.value) })]
            files[key] = file
            names[key] = title
            chosen[key] = key
        }
        let index: [String: Any] = ["home":"/", "files":files, "chosen":chosen, "names":names, "directories":[:], "issues":[]]
        return try LocalTokenHistory(data: JSONSerialization.data(withJSONObject: index))
    }

    static func save<V: View>(_ view: V, _ name: String, _ scheme: ColorScheme) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "zh_CN")).environment(\.timeZone, calendar.timeZone))
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let url = folder.appendingPathComponent(name + ".png")
        if name.hasPrefix("minute") {
            // A vertical bar must extend from its value to the baseline. The old
            // automatic dimensions produced short horizontal dashes instead.
            let reference = folder.appendingPathComponent("before-" + name + ".png")
            if let data = try? Data(contentsOf: reference), let previous = NSBitmapImageRep(data: data) {
                let before = longestBar(previous), after = longestBar(rep)
                print("bar height fraction", before, "->", after)
                precondition(after > 0.27 && after > before * 2)
            }
        }
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        print(name, size)
    }

    static func longestBar(_ image: NSBitmapImageRep) -> Double {
        let width = image.pixelsWide, height = image.pixelsHigh
        var best = 0
        for x in (width / 10)..<(width * 97 / 100) {
            var run = 0
            for y in (height / 5)..<(height * 7 / 10) {
                if let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   c.greenComponent - c.redComponent > 0.18 && c.blueComponent > c.redComponent + 0.1 {
                    run += 1
                    best = max(best, run)
                } else { run = 0 }
            }
        }
        return Double(best) / Double(height)
    }

    static func main() throws {
        _ = NSApplication.shared
        print("calendar", Calendar.current.timeZone.identifier, "requested", zone)
        let fold = zone == "America/Los_Angeles"
        let names = fold ? ["fold"] : ["hour", "chat", "large", "nodata", "empty"]
        for name in names {
            let history = try fixture(name, count: name == "empty" ? 0 : 12)
            let store = TokenHistoryStore()
            store.previewWeeks(history, asOf: asOf)
            let view = TokenHistoryPanel(store: store, model: Model(), initialTab: ["chat", "nodata"].contains(name) ? .chat : .hourly)
            try save(view, name, ["large", "chat"].contains(name) ? .dark : .light)
        }
        let stamp = midnight + (fold ? 7800 : 85800)
        let data = [stamp: Int64(654321), stamp + 60: 432109, stamp + 120: 703555]
        let day = TokenCurveDay(day: today, minutes: data, asOf: asOf, calendar: calendar)
        let chart = TokenConsumptionCurve(day: day, preview: .minute, bars: true, selected: stamp)
            .frame(width: 438, height: 231).padding(15).background(Color(nsColor: .windowBackgroundColor))
        try save(chart, fold ? "minute-fold" : "minute", fold ? .dark : .light)
        try CurveTests.run()
    }
}
