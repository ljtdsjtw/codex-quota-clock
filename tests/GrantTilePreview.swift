import AppKit
import SwiftUI

@main @MainActor
enum GrantTilePreview {
    nonisolated static let now = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0, minute: 3))!
    static func grant(_ amount: Decimal = 100, checked: Decimal? = 62, cost: Decimal? = 17) -> CreditGrant {
        CreditGrant(start: now.addingTimeInterval(-172800), expiry: now.addingTimeInterval(45), amount: amount,
                    checked: checked.map { CreditReading(amount: $0, date: now.addingTimeInterval(-7200)) },
                    costs: cost.map { CreditReading(amount: $0, date: now) })
    }
    static func pair(_ entry: CreditEntry, _ scheme: ColorScheme, mono: Bool = false) -> some View {
        HStack(spacing: 12) {
            ForEach([false, true], id: \.self) { medium in
                Group {
                    if mono {
                        GrantTileContent(summary: GrantSummary(entry), medium: medium, tint: CreditTile.tint(scheme), fullColor: false)
                    } else {
                        CreditTile(entry: entry, medium: medium)
                    }
                }
                    .padding(16).frame(width: medium ? 338 : 158, height: 158)
                    .background(CreditTile.surface(scheme), in: RoundedRectangle(cornerRadius: 21))
            }
        }
    }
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
    static func loadTest() throws {
        // Reproduce the previous full scan at each timestamp for a repeatable comparison.
        func baseline(_ ledger: CreditLedger) -> [CreditEntry] {
            ([now] + ledger.boundaries(after: now)).map { CreditEntry(date: $0, grant: ledger.display(at: $0)) }
        }
        func measure(_ label: String, _ operation: () throws -> [CreditEntry]) rethrows {
            var results: [Double] = []
            var count = 0
            for _ in 0..<7 {
                let start = DispatchTime.now().uptimeNanoseconds
                let entries = try operation()
                count = entries.count
                results.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            print(label, "entries", count, "median ms", results.sorted()[3])
        }
        for (label, indices) in [("future", 0..<1200), ("history", -1199..<1)] {
            let grants = indices.map { index in
                let start = now.addingTimeInterval(Double(index) * 86400)
                return CreditGrant(start: start, expiry: start.addingTimeInterval(86400), amount: 100)
            }
            let ledger = CreditLedger(grants: grants.reversed())
            let data = try JSONEncoder().encode(ledger)
            print(label, data.count, "bytes")
            measure("old") { baseline(ledger) }
            measure("new") { CreditEntry.entries(ledger: ledger, now: now) }
            try measure("old with decode") { baseline(try JSONDecoder().decode(CreditLedger.self, from: data)) }
            try measure("new with decode") {
                CreditEntry.entries(ledger: try JSONDecoder().decode(CreditLedger.self, from: data), now: now)
            }
            precondition(CreditEntry.entries(ledger: ledger, now: now).count <= 25)
        }
    }

    static func main() throws {
        try verify()
        _ = NSApplication.shared
        guard CommandLine.arguments[2] == "Asia/Shanghai" else {
            try save(pair(repeatedEntry(), .light).padding(12).background(Color.gray.opacity(0.3)), name: "dst", scheme: .light)
            return
        }
        try loadTest()
        var late = grant()
        late.costs?.date = now.addingTimeInterval(20)
        let timeline = CreditEntry.entries(ledger: CreditLedger(grants: [late]), now: now)
        print("future estimate displayed", timeline.contains { $0.grant?.separateEstimate != nil })
        let huge = grant(Decimal(string: "123456789012345678901234567890.45")!,
                         checked: Decimal(string: "123456789012345678901234567890.12")!, cost: 999)
        for scheme in [ColorScheme.light, .dark] {
            let panel = VStack(spacing: 12) {
                pair(CreditEntry(date: now, grant: grant()), scheme)
                pair(CreditEntry(date: now, grant: huge), scheme)
                pair(CreditEntry(date: now, grant: grant(5, checked: nil, cost: Decimal(string: "4.9999999"))), scheme)
                pair(CreditEntry(date: now, grant: nil, unreadable: true), scheme)
            }.padding(12).background(Color.gray.opacity(0.3))
            let states = VStack(spacing: 12) {
                pair(CreditEntry(date: now, grant: grant(checked: nil, cost: nil)), scheme, mono: true)
                pair(CreditEntry(date: now, grant: grant(123456789, checked: 12345678, cost: 222222)), scheme, mono: true)
                pair(CreditEntry(date: grant().start.addingTimeInterval(-1), grant: grant()), scheme, mono: true)
                pair(CreditEntry(date: grant().expiry, grant: grant()), scheme, mono: true)
                pair(CreditEntry(date: now, grant: nil), scheme, mono: true)
            }.padding(12).background(Color.gray.opacity(0.3))
            try save(states, name: scheme == .light ? "states-light" : "states-dark", scheme: scheme)
            try save(panel, name: scheme == .light ? "after-light" : "after-dark", scheme: scheme)
        }
    }
}
