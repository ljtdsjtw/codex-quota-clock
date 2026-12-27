import AppKit
import SwiftUI

private final class IssuesSource {
    let lock = NSLock()
    private var queue: [Result<Data, QuotaError>] = []
    private var reads = 0
    var count: Int { lock.withLock { reads } }
    func enqueue(_ item: Result<Data, QuotaError>) { lock.withLock { queue.append(item) } }
    func sources(at date: Date) -> HistorySources {
        HistorySources(local: { _, _ in
            try self.lock.withLock {
                self.reads += 1
                return try self.queue.removeFirst().get()
            }
        }, account: { _ in throw QuotaError("synthetic") }, login: { nil }, date: { date })
    }
}

@main @MainActor
enum IssuesPreview {
    static let problems = ["部分历史目录无法读取", "部分本机记录暂时无法读取。",
                           "部分压缩记录需要 zstd 或 Python 3.14 才能读取。", "部分周额度读数无效"]
    static func index(_ problems: [String], retry: Bool = false, empty: Bool = false) throws -> Data {
        let stamp = Int(DailyFixture.midnight.timeIntervalSince1970) + 3600
        let chat: [String: Any] = ["id":"sample", "account":"", "total":6500, "turnTokens":6500,
            "turnAt":stamp, "latestAt":stamp, "latest":6500, "weeks":[String(stamp + 86400):[stamp, 32]],
            "mtime":0, "size":0, "minutes":[String(stamp):6500], "hours":[String(stamp):6500]]
        let files = empty ? [:] : ["sample":chat]
        let chosen = empty ? [:] : ["sample":"sample"]
        let index: [String: Any] = ["files": files, "chosen": chosen, "names":["sample":"合成用量"],
                                    "home":"fixture", "directories":[:], "issues":problems, "retry":retry]
        return try JSONSerialization.data(withJSONObject: index)
    }

    static func wait(_ store: TokenHistoryStore) {
        let limit = Date().addingTimeInterval(3)
        while store.busy && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        precondition(!store.busy)
    }

    static var actions: [String: () -> Void] = [:]
    static func button(_ title: String, action: @escaping () -> Void) -> some View {
        actions[title] = action
        return Button(title, action: action)
    }

    static func capture<V: View>(_ view: V, _ name: String, _ scheme: ColorScheme, press: String? = nil) throws {
        actions.removeAll()
        defer { actions.removeAll() }
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        if name.hasPrefix("details-") {
            precondition(size.width == 344 && size.height <= 285, "detail layout: \(size)")
        } else { precondition(size == CGSize(width: 650, height: 490), "panel layout: \(size)") }
        let frame = CGRect(origin: .zero, size: size)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.appearance = host.appearance
        panel.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.20))
        host.layoutSubtreeIfNeeded()
        func find<T: NSView>(_ view: NSView, _ match: (T) -> Bool) -> T? {
            if let sub = view as? T, match(sub) { return sub }
            for child in view.subviews {
                if let hit = find(child, match) { return hit }
            }
            return nil
        }
        if name == "details-many" {
            let scroll = find(host) { (view: NSScrollView) in
                (view.documentView?.frame.height ?? 0) > view.contentView.bounds.height
            }!
            let bottom = scroll.documentView!.frame.height - scroll.contentView.bounds.height
            scroll.contentView.scroll(to: CGPoint(x: 0, y: bottom))
            scroll.reflectScrolledClipView(scroll.contentView)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            precondition(abs(scroll.contentView.bounds.minY - bottom) <= 1)
            print("Scrolled detail list to", bottom)
        }
        precondition(!panel.isVisible)
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
        if let press {
            guard let action = actions[press] else { fatalError("Missing action: \(press) in \(name)") }
            action()
            precondition(!panel.isVisible)
            print("Invoked local action", press, name)
        }
        print(name, size)
    }

    static func main() throws {
        _ = NSApplication.shared
        let now = DailyFixture.midnight.addingTimeInterval(14 * 3600)
        var sample = DailyFixture()
        sample.add(0, 30)
        sample.add(50400, 35)
        let model = Model(source: ClockServices(read: { fatalError() }, close: {}, settings: { fatalError() },
                          isLoaded: { fatalError() }, report: { fatalError() }, request: { fatalError() }, apply: { _,_ in fatalError() }))
        model.now = now
        model.updated = sample.stamp
        model.history = sample.history
        model.snapshot = Snapshot(accountId: sample.account, rateLimits: Limit(primary: nil, secondary: sample.week),
                                  rateLimitsByLimitId: nil)
        let fixture = IssuesSource()
        let store = TokenHistoryStore(sources: fixture.sources(at: now))
        defer { store.close() }
        func save(_ name: String, _ tab: HistoryTab = .hourly, dark: Bool = false, press: String? = nil) throws {
            let panel = TokenHistoryPanel(store: store, model: model, initialTab: tab)
            try capture(panel, name, dark ? .dark : .light, press: press)
        }
        let failure = QuotaError("本机用量读取超时")
        fixture.enqueue(.failure(failure))
        store.open()
        wait(store)
        func state(_ tab: HistoryTab = .hourly) -> HistoryIssues { HistoryIssues(tab: tab, store: store) }
        func details(_ name: String, dark: Bool = false) throws {
            try capture(HistoryIssuesDetail(issues: state())
                .background(Color(nsColor: .windowBackgroundColor)), "details-" + name, dark ? .dark : .light)
        }
        precondition(state().showFailure && state().action == "重试" && state(.weeks).showFailure)
        precondition(state(.account).count == 0 && state(.account).showFailure == false)
        try save("week-first", .weeks, dark: true)
        fixture.enqueue(.success(try index(problems, retry: true)))
        try save("first", press: "重试")
        wait(store)
        precondition(fixture.count == 2)
        precondition(state().count == 4 && !state().showFailure && state().action == "重试")
        precondition(store.history?.chats.first?.total == 6500 && store.history?.weeks.first?.used == 32)
        try save("partial")
        try details("partial")
        fixture.enqueue(.failure(failure))
        store.refresh()
        precondition(store.busy)
        store.refresh()
        wait(store)
        precondition(fixture.count == 3)
        precondition(state().count == 5 && state().problem == failure.message && !state(.weeks).showFailure)
        precondition(Set(state().warnings) == Set(problems) && state(.account).count == 0)
        precondition(store.updated == now && store.history?.chats.first?.total == 6500)
        try save("retained", .chat, dark: true)
        try details("retained", dark: true)
        fixture.enqueue(.success(try index([], empty: true)))
        try save("week-retained", .weeks, press: "重新读取本机记录")
        wait(store)
        precondition(state().count == 0 && !state().showFailure && state().action == "刷新")
        try save("empty")
        fixture.enqueue(.success(try index(problems, retry: true, empty: true)))
        store.refresh()
        wait(store)
        precondition(state().showFailure && state(.chat).showFailure && state(.weeks).showFailure)
        try save("no-results", .chat, dark: true)
        let many = problems + ["部分用量记录超过 4 MiB，已跳过。", "部分子会话暂时无法读取。",
                               "未计入版本不明的对话", "部分明文记录为空或尚未写完。", "部分用量记录不完整",
                               "部分对话的用量记录不完整", "部分对话历史不完整", "部分对话索引无法读取"]
        fixture.enqueue(.success(try index(many + [many[0]])))
        store.refresh()
        wait(store)
        precondition(state().count == many.count && Set(state().warnings) == Set(many))
        try details("many")
        fixture.enqueue(.success(try index(["部分用量记录不完整"])))
        store.refresh()
        wait(store)
        precondition(state().count == 1 && state().action == "刷新")
        try save("one", .weeks, dark: true)
        try details("one")
        model.problem = "offline"
        try save("both", .weeks)
        model.problem = nil
        try save("account", .account)
        store.leaveAccount()
        fixture.enqueue(.success(try index([])))
        store.refresh()
        wait(store)
        precondition(state().count == 0 && fixture.count == 8 && store.problem == nil)
        try save("recovered")
        store.close()
        store.refresh()
        precondition(fixture.count == 8 && !store.busy)
        let account = try AccountTests.run()
        account.close()
        print("8 local reads, issue visibility, recovery, isolation, and close checks passed")
    }
}
