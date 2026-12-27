import AppKit
import SwiftUI

@main @MainActor
enum DailyPreview {
    static func weeks(asOf now: Date) throws -> LocalTokenHistory {
        let end = Int(now.timeIntervalSince1970) - 86400
        let rows = Dictionary(uniqueKeysWithValues: [93.7, 82, 95.5, 78.2].enumerated().map { i, value in
            let reset = end - i * 604800
            return (String(reset), [Double(reset - 900), value])
        })
        let chat: [String: Any] = ["id": "sample", "account": "A", "total": 0, "latest": 0, "turnTokens": 0,
                                   "latestAt": 0, "turnAt": 0, "size": 0, "mtime": 0, "hours": [:],
                                   "minutes": [:], "weeks": rows]
        let index: [String: Any] = ["files": ["sample": chat], "chosen": ["sample": "sample"],
                                    "home": "/", "names": [:], "directories": [:], "issues": []]
        return try LocalTokenHistory(data: JSONSerialization.data(withJSONObject: index))
    }

    static func main() throws {
        try DailyFixture.run()
        _ = NSApplication.shared
        let now = DailyFixture.midnight.addingTimeInterval(14 * 3600)
        let nine = DailyFixture.midnight.timeIntervalSince1970 + 32400
        var exact = DailyFixture(), range = DailyFixture(), reset = DailyFixture(), partial = DailyFixture()
        exact.add(0, 30)
        exact.add(50400, 35)
        range.add(-600, 29)
        range.add(600, 31)
        range.add(50400, 35)
        reset.add(32100, 96, nine)
        let expired = reset
        reset.add(33000, 2, nine + 604800)
        let first = reset
        reset.add(50400, 7, nine + 604800)
        partial.add(600, 31)
        partial.add(50400, 35)
        var anonymous = DailyFixture()
        anonymous.add(50400, 31, owner: nil)
        var long = DailyFixture()
        long.add(-600, 0.0001)
        long.add(600, 38.1012)
        long.add(50400, 99.9999)
        for (name, sample, scheme) in [
            ("exact", exact, ColorScheme.light), ("range", range, .dark), ("partial", partial, .light),
            ("expired", expired, .dark), ("reset", reset, .light), ("first", first, .dark),
            ("empty", DailyFixture(), .light), ("failed", range, .light), ("retry", expired, .dark),
            ("anonymous", anonymous, .light), ("precision", long, .dark)
        ] {
            let model = Model()
            model.now = now
            model.updated = sample.stamp
            model.history = sample.history
            model.snapshot = Snapshot(accountId: sample.account, rateLimits: Limit(primary: nil, secondary: sample.week),
                                      rateLimitsByLimitId: nil)
            if name == "failed" || name == "retry" { model.problem = "offline" }
            model.fetching = name == "retry"
            let store = TokenHistoryStore()
            store.previewWeeks(try weeks(asOf: now), asOf: now)
            let view = TokenHistoryPanel(store: store, model: model, initialTab: .weeks)
            let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "zh_CN")))
            host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let size = host.fittingSize
            precondition(size == CGSize(width: 650, height: 490))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.appearance = host.appearance
            window.contentView = host
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            host.layoutSubtreeIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            let destination = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
            try rep.representation(using: .png, properties: [:])!.write(to: destination)
            print(name, size)
        }
    }
}
