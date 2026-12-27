import AppKit
import SwiftUI

@main @MainActor
enum CreditPreview {
    static func save<V: View>(_ content: V, name: String, scheme: ColorScheme) throws {
        let host = NSHostingView(rootView: content.environment(\.colorScheme, scheme)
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
        let out = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        try rep.representation(using: .png, properties: [:])!.write(to: out)
        print(name, size)
    }

    static func main() async throws {
        let failures = await CreditCostsTests.run()
        precondition(failures == 0)
        try await CreditStoreTests.run()
        _ = NSApplication.shared
        let now = Date(timeIntervalSince1970: 1800000000)
        let start = now.addingTimeInterval(-4 * 86400), expiry = now.addingTimeInterval(10 * 86400)
        let amount = Decimal(string: "52.74")!
        let checked = CreditReading(amount: Decimal(string: "41.65")!, date: now.addingTimeInterval(-36000))
        let costs = CreditReading(amount: Decimal(string: "4.12851")!, date: now)
        let grant = CreditGrant(start: start, expiry: expiry, amount: amount, checked: checked, costs: costs)
        for existing in [false, true] {
            let env = CreditHarness()
            let store = APICreditStore(offline: CreditLedger(grants: [grant]), connected: existing, services: env.services)
            let connection = CreditConnection(store: store, selected: grant, done: {})
                .padding(22).frame(width: 460).background(Color(nsColor: .windowBackgroundColor))
            try save(connection, name: existing ? "reuse" : "new", scheme: existing ? .dark : .light)
            if existing {
                let active = env.linked(CreditLedger(grants: [grant]), grant: grant)
                let bound = APICreditStore(offline: active, connected: true, services: env.services)
                let editor = VStack(alignment: .leading, spacing: 16) {
                    BalanceEditor(store: bound, grant: grant, done: {})
                }.padding(22).frame(width: 460).background(Color(nsColor: .windowBackgroundColor))
                try save(editor, name: "edit-balance", scheme: .light)
                let legacy = APICreditPanel(store: store, pro100MonthlyCNY: nil, previewTime: now)
                    .background(Color(nsColor: .windowBackgroundColor))
                try save(legacy, name: "legacy", scheme: .light)
            }
        }
        let old = CreditGrant(start: start.addingTimeInterval(-86400), expiry: start, amount: 50)
        let tiny = CreditGrant(start: start, expiry: expiry, amount: 100,
                               costs: CreditReading(amount: Decimal(string: "99.996")!, date: now))
        let issued = CreditGrant(start: start, expiry: expiry, amount: 75)
        let long = CreditGrant(start: start, expiry: expiry, amount: Decimal(string: "9999999999.99")!,
                               costs: CreditReading(amount: 1, date: now))
        for (name, scheme, grants, time) in [
            ("checked", ColorScheme.light, [grant, old], now), ("dark", .dark, [grant], now),
            ("issued", .light, [issued], now), ("small", .dark, [tiny], now),
            ("expired", .dark, [grant], expiry), ("future", .light, [grant], start.addingTimeInterval(-1)),
            ("empty", .light, [], now), ("long", .light, [long], now), ("failed", .light, [grant], now)
        ] {
            let env = CreditHarness()
            var ledger = CreditLedger(grants: grants)
            if let active = grants.first(where: { $0.active(at: time) }) {
                ledger = env.linked(ledger, grant: active)
            }
            env.now = time
            let store = APICreditStore(offline: ledger, connected: !["empty", "issued"].contains(name), services: env.services)
            if name == "failed" {
                store.refresh(force: true)
                await env.wait(1)
                env.fail()
                await store.finishOfflineRefresh()
            }
            let entry = CreditEntry.entries(ledger: ledger, now: time)[0]
            let content = VStack(spacing: 14) {
                APICreditRow(store: store, now: time, pro100MonthlyCNY: 690).frame(width: 420)
                APICreditPanel(store: store, pro100MonthlyCNY: 690, previewTime: time)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
                HStack(spacing: 14) {
                    ForEach([false, true], id: \.self) { medium in
                        CreditTile(entry: entry, medium: medium).padding(15)
                            .frame(width: medium ? 338 : 158, height: 158)
                            .background(CreditTile.surface(scheme), in: RoundedRectangle(cornerRadius: 21))
                    }
                }
            }.padding(16).background(Color(nsColor: .controlBackgroundColor))
            try save(content, name: name, scheme: scheme)
        }
    }
}
