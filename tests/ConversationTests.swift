import AppKit
import SwiftUI

@main @MainActor
enum ConversationTests {
    static var navigate: ((Bool) -> Void)!
    static var submit: (() -> Void)!
    static var opened: String?
    static func bind(navigate: @escaping (Bool) -> Void, submit: @escaping () -> Void) {
        self.navigate = navigate
        self.submit = submit
    }

    static func fixture() throws -> LocalTokenHistory {
        var files = [String: Any](), chosen = [String: String](), names = [String: String]()
        let local = CurvePreview.midnight
        let autumn = CurvePreview.zone == "America/Los_Angeles"
        let dates = [local + (autumn ? 9000 : 5400), local + 5400, local - 60, local - 365 * 86400 - 60,
                     local - 366 * 86400, local - 367 * 86400]
        let titles = ["统计表校对", "统计表校对", "统计表校对", "回归结果", "", "待处理"]
        for i in dates.indices {
            let id = "sample-private-\(i)", t = dates[i]
            let amount = i == 5 ? 0 : (i + 1) * 13910
            let turn = i == 0 ? local - 60 : t
            let minute = amount > 0 ? [String(t): amount] : [:]
            let hour = amount > 0 ? [String(t / 3600 * 3600): amount] : [:]
            files[id] = ["id": id, "account": "fake-account-id", "total": amount, "turnTokens": amount,
                         "turnAt": turn, "latestAt": amount > 0 ? t : 0, "latest": amount,
                         "minutes": minute, "hours": hour, "weeks": [:], "size": 0, "mtime": 0] as [String: Any]
            if !titles[i].isEmpty { names[id] = titles[i] }
            chosen[id] = id
        }
        let sample = URL(fileURLWithPath: "/Users").appendingPathComponent("example/demo.csv")
        names["sample-private-3"] = "回归结果 \(sample.path) sample-private-3 fake-account-id"
        let index: [String: Any] = ["home": "/", "files": files, "chosen": chosen, "names": names,
                                    "directories": [:], "issues": []]
        return try LocalTokenHistory(data: JSONSerialization.data(withJSONObject: index))
    }

    static func performance() throws {
        let history = try CurvePreview.fixture("chat", count: 10000)
        let terms = ["示例对话", "示例对话 9", "示例对话 98", "示例对话 989", "最终核对", "DEMO-00009999", "无匹配"]
        for term in terms + ["  最终核对  ", "dEmO", "abc123", "示例", "对话 1", "示例对话 9999", ""] {
            let q = term.trimmingCharacters(in: .whitespacesAndNewlines)
            let before = history.chats.filter {
                q.isEmpty || history.name($0).localizedCaseInsensitiveContains(q) || $0.id.localizedCaseInsensitiveContains(q)
            }.map(\.id)
            let after = ConversationMatches(history: history, query: term)
            precondition(before == after.rows.map(\.id))
        }
        let t = ProcessInfo.processInfo.systemUptime
        var count = 0
        for _ in 0..<3 {
            for text in terms { count += ConversationMatches(history: history, query: text).rows.count }
        }
        precondition(count == 33702)
        print("21 queries", count, String(format: "%.2f ms", 1000 * (ProcessInfo.processInfo.systemUptime - t)))
    }

    static func main() throws {
        _ = NSApplication.shared
        let history = try fixture()
        let store = TokenHistoryStore()
        store.previewWeeks(history, asOf: CurvePreview.asOf)
        store.selectedChat = "sample-private-2"
        let panel = TokenHistoryPanel(store: store, model: Model(), initialTab: .chat)
        let host = NSHostingView(rootView: panel.environment(\.timeZone, CurvePreview.calendar.timeZone))
        let frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = frame
        func check(_ ok: Bool, _ line: Int = #line) {
            if !ok { print("Failure", line); exit(1) }
        }
        func flush(_ delay: Double = 0.12) {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            host.layoutSubtreeIfNeeded()
        }
        func save(_ name: String) throws {
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
            check(!window.isVisible && host.bounds.size == NSSize(width: 650, height: 490))
            try rep.representation(using: .png, properties: [:])!.write(to: file)
        }
        func update(_ query: String, _ index: Int?) {
            store.chatQuery = query
            flush()
            check(store.selectedChat == index.map { "sample-private-\($0)" })
        }
        let dark = CurvePreview.zone == "America/Los_Angeles"
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.appearance = window.appearance
        let zone = CurvePreview.calendar.timeZone
        let d = CurvePreview.midnight
        let stamp = ConversationDisplay.time(d + 5400, asOf: CurvePreview.asOf, zone: zone)
        check(stamp.hasPrefix("11/1 01:30"))
        if dark {
            check(stamp.contains("GMT−7"))
            check(ConversationDisplay.time(d + 9000, asOf: CurvePreview.asOf, zone: zone).contains("GMT−8"))
            check(ConversationDisplay.peak(d + 3600, zone: zone).contains("01:00 GMT−7–01:00 GMT−8"))
        }
        let results = ConversationMatches(history: history, query: "统计表")
        check(results.rows.count == 3)
        check(results.adjacent(results.rows.first!.id, forward: false) == results.rows.first?.id)
        check(results.adjacent(results.rows.last!.id, forward: true) == results.rows.last?.id)
        let unnamed = ConversationMatches(history: history, query: "未命名").rows
        check(unnamed.count == 1 && ConversationDisplay.title(unnamed[0], history: history) == "未命名对话")
        let older = ConversationMatches(history: history, query: "sAmPlE-pRiVaTe-3").rows[0]
        check(ConversationDisplay.time(older.latestAt, asOf: CurvePreview.asOf, zone: zone).hasPrefix("2025/"))
        let name = ConversationDisplay.title(older, history: history)
        check(name.contains("回归结果") && !name.contains("/") && !name.contains("private") && !name.contains("account"))
        update("", 2)
        update("无结果", nil)
        update("", 2)
        update("回归", 3)
        update("", 2)
        update("  统计表 ", 2)
        navigate(false); flush()
        check(store.selectedChat == "sample-private-1")
        update("", 1)
        navigate(false); flush()
        check(store.selectedChat == "sample-private-0")
        try save(dark ? "fold" : "same-title")
        update("待处理", 5)
        submit(); flush()
        check(opened == nil)
        update("SAMPLE-private-3", 3)
        submit(); flush()
        check(opened == older.id)
        update("", 3)
        opened = nil
        if !dark {
            let long = try CurvePreview.fixture("chat", count: 12)
            store.previewWeeks(long, asOf: CurvePreview.asOf.addingTimeInterval(1))
            flush()
            try save("long")
            let many = try CurvePreview.fixture("chat", count: 10000)
            store.previewWeeks(many, asOf: CurvePreview.asOf.addingTimeInterval(2))
            store.chatQuery = "最终核对"
            flush(0.02)
            submit()
            store.chatQuery = "示例对话 9901"
            flush(0.35)
            check(opened == nil && store.selectedChat == "demo-00009901")
            store.chatQuery = "最终核对"
            flush(0.02)
            submit()
            flush(0.35)
            check(opened == "demo-00000000")
            try performance()
        }
        check(!window.isVisible)
        try CurveTests.run()
        print("PASS", zone.identifier, "selection, metadata, keys, submit")
    }
}
