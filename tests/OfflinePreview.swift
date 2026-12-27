import AppKit
import SwiftUI
import WidgetKit

@main @MainActor
enum OfflinePreview {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static var measuredPanelHeight: CGFloat?
    static var directory: URL { URL(fileURLWithPath: CommandLine.arguments[1]) }

    static func save<V: View>(_ view: V, _ name: String, _ scheme: ColorScheme) throws {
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
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("bitmap") }
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = rep.representation(using: .png, properties: [:])!
        try png.write(to: directory.appendingPathComponent(name + ".png"))
        if name == "light-panel" { measuredPanelHeight = size.height }
        if name == "small-viewport" || name == "compact-viewport" {
            func findScroll(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView { return scroll }
                for child in view.subviews {
                    if let scroll = findScroll(child) { return scroll }
                }
                return nil
            }
            guard let scroll = findScroll(host), let document = scroll.documentView else {
                fatalError("small screen scroll view")
            }
            let offset = document.bounds.height - scroll.contentView.bounds.height
            guard let panelHeight = measuredPanelHeight else { fatalError("missing full panel") }
            let expected: CGFloat = name == "small-viewport" ? 564 : 444
            precondition(abs(scroll.contentView.bounds.height - expected) <= 1)
            precondition(abs(document.bounds.height - panelHeight) <= 1)
            precondition(offset > 0 && abs(offset - (panelHeight - expected)) <= 1)
            print("viewport", expected, "content", panelHeight, "travel", offset)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? offset : 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            host.layoutSubtreeIfNeeded()
            let visible = scroll.documentVisibleRect
            precondition(document.isFlipped ? visible.maxY >= document.bounds.maxY - 1 : visible.minY < 1)
            host.cacheDisplay(in: host.bounds, to: rep)
            let bottom = rep.representation(using: .png, properties: [:])!
            precondition(png != bottom)
            try bottom.write(to: directory.appendingPathComponent(name + "-bottom.png"))
        }
        print(name, size)
    }

    static func tile(_ entry: QuotaEntry, medium: Bool, scheme: ColorScheme) -> some View {
        QuotaTile(entry: entry, medium: medium)
            .padding(14).frame(width: medium ? 338 : 158, height: 158)
            .background(QuotaPalette(scheme: scheme).surface, in: RoundedRectangle(cornerRadius: 21))
    }

    static func resetSamples() throws {
        let rows = [("正常",22.0,80.0), ("五小时用尽",22,100),
                    ("本周用尽",100,80), ("两个窗口用尽",100,100), ("重置后",22,0)]
        let labels = rows.map { _, weekly, short in
            MenuDisplay.both.text(week:Pace(duration:604800,remaining:302400,used:weekly / 100),
                                  short:Pace(duration:18000,remaining:8100,used:short / 100), stale:false)
        }
        let font = Font(NSFont.menuBarFont(ofSize:0))
        let widths = (labels + ["周 ↻ 6天23时 · 5h ↻ 4时59分","周 >99.9% · 5h <0.1%"]).map {
            NSHostingView(rootView:Text($0).font(font).monospacedDigit().fixedSize()).fittingSize.width
        }
        precondition(widths.max()! <= 210)
        print("Reset menu widths",widths)
        let content = VStack(alignment:.leading,spacing:14) {
            Text("周额度与五小时额度").font(.headline)
            Divider()
            ForEach(rows.indices,id:\.self) { i in
                HStack {
                    Text(rows[i].0).foregroundStyle(.secondary)
                    Spacer()
                    Text(labels[i]).monospacedDigit().fixedSize()
                }
            }
        }.font(font).padding(20).frame(width:370)
            .background(Color(nsColor:.windowBackgroundColor))
        try save(content,"menu-reset",.light)
        try save(content,"menu-reset-dark",.dark)
    }

    static func menuBudgetSamples() throws {
        let now = Date(timeIntervalSince1970:1_800_000_000)
        let font = Font(NSFont.menuBarFont(ofSize:0))
        let rows = [("正常",22.0), ("接近预留",93.7), ("不足 0.01%",94.999), ("刚到预留",95.0),
                    ("刚低于预留",95.001),
                    ("低于预留",97.0), ("同步失败",93.7), ("等待新周期",100.0)]
        let models = rows.map { name, used in
            let m = Model()
            m.now = now
            m.updated = now.addingTimeInterval(-30)
            m.onAC = false
            let q = QuotaWindow(usedPercent:used, windowDurationMins:10080,
                                resetsAt:now.timeIntervalSince1970 + (name == "等待新周期" ? 0 : 86400))
            m.snapshot = Snapshot(accountId:nil,rateLimits:Limit(primary:q,secondary:nil),rateLimitsByLimitId:nil)
            if name == "同步失败" { m.problem = "fixture" }
            return m
        }
        let labels = models.map { model in
            MenuDisplay.budget.text(week:model.visibleWeek,short:nil,stale:model.stale,
                                    budget:model.menuBudget(.budget,reserve:5))
        }
        let measures = (labels + ["周预算 99.99%","周预算 100%","上次余 >99.9%"]).map { label in
            NSHostingView(rootView:Text(label).monospacedDigit().font(font).fixedSize()).fittingSize.width
        }
        precondition(measures.max()! <= 114)
        print("Menu budget width",measures)
        let content = VStack(alignment:.leading,spacing:11) {
            HStack {
                Text("周预算").font(.headline)
                Spacer()
                Text("预留目标 5%").foregroundStyle(.secondary)
            }
            Divider()
            ForEach(rows.indices,id:\.self) { i in
                HStack(spacing:12) {
                    Text(rows[i].0).foregroundStyle(.secondary).frame(width:104,alignment:.leading)
                    let remaining = models[i].menuBudget(.budget,reserve:5)?.balanceText ??
                        models[i].visibleWeek.map { pct($0.quotaLeft) }
                    Text(remaining.map { "余 " + $0 } ?? "—").frame(width:74,alignment:.trailing)
                    Spacer(minLength:6)
                    MenuReadout(model:models[i],display:.budget)
                }
            }
        }.font(font).monospacedDigit().padding(18).frame(width:370)
            .background(Color(nsColor:.windowBackgroundColor))
        try save(content,"menu-budget",.light)
        try save(content,"menu-budget-dark",.dark)
    }

    static func main() throws {
        if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--csv" {
            try ExportTests.writeSample(to: .standardOutput)
            return
        }
        if CommandLine.arguments.contains("--archive-bench") {
            try ArchiveBench.run()
            return
        }
        try QuotaTests.run()
        try ArchiveTests.run()
        ChartTests.run()
        BudgetTests.run()
        MotionTests.run()
        try ChangeTests.run()
        try CheckpointTests.run()
        _ = NSApplication.shared
        MenuTests.run()
        try resetSamples()
        try menuBudgetSamples()
        try AlertTests.run()
        try AlertMatrix.run()
        try AlertIntegration.run()
        try RefreshTests.run()
        try ServiceTests.run()
        RangeTests.run()
        try LoginTests.run()
        try ReserveTests.run()
        precondition(Cost.displayCNY(999.999) == "¥1,000.00")
        precondition(Cost.displayCNY(999999.999) == "¥1,000,000.00")
        for i in 0...1000 {
            let amount = Double(i * 99743) / 100
            let label = Cost.displayCNY(amount)
            precondition(label.replacingOccurrences(of:",", with:"") == Cost.cny(amount))
            precondition(AmountField.monthly(label) == amount)
        }
        print("2004 grouped amount and rounding checks passed")
        try WakeTests.run()
        try AccountDayTests.run()
        try AccountDayTests.preview()
        RecoveryTests.run()
        AmountTests.run()
        try IndexTests.run()
        try ExportTests.run()
        let reports = try AccountTests.run()
        try save(AccountTokenDays(store: reports).padding(20).frame(width: 650, height: 390, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)), "account-daily", .light)
        reports.close()
        for (name, points, scheme) in [("range", RangeTests.regular, ColorScheme.light),
                                       ("night", RangeTests.overnight, ColorScheme.dark),
                                       ("unchanged", Array(RangeTests.regular.prefix(2)), ColorScheme.light)] {
            let series = RangeTests.create(points)!
            let index = LocalMinutes(series: series, minutes: RangeTests.minutes, partial: name == "night",
                                     updated: points.last!.date)
            let view = WeekRangePanel(series: series, pinned: points.first, store: TokenHistoryStore(), index: index,
                                      exporter: ReadingExport(loginMark:{ nil }) { _ in series })
            try save(view.background(Color(nsColor: .windowBackgroundColor)), name, scheme)
            if name == "range" {
                let destination = ReadingDestination(verifyAccount: { preconditionFailure("offline preview") })
                let verify = ReadingExport(destination:destination, loginMark:{ nil }) { _ in series }
                let checked = WeekRangePanel(series: series, pinned: points.first, store: TokenHistoryStore(),
                                              index:index, exporter:verify)
                try save(checked.background(Color(nsColor: .windowBackgroundColor)), "range-verify", scheme)
            }
        }
        for (draft, name, scheme) in [("￥１，２３４．５０", "monthly", ColorScheme.light),
                                      ("1,000,000.00", "monthly-large", ColorScheme.dark),
                                      ("¥12.123", "monthly-invalid", ColorScheme.light)] {
            let editor = MonthlyFeeEditor(initial: draft, used: 0.97) { _ in preconditionFailure("no live edits") }
            try save(editor.background(Color(nsColor: .windowBackgroundColor)), name, scheme)
        }
        let sampleReview = GuardReview(saved: GuardSettings(enabled: true, threshold: 12, interval: 300), loaded: true)
        try save(ProtectionForm(model: Model(), review: sampleReview)
            .background(Color(nsColor: .windowBackgroundColor)), "guard-settings", .light)
        let credits = APICreditStore(ledger: CreditLedger())
        for scheme in [ColorScheme.light, .dark] {
            let panel = QuotaChangePanel(changes: ChangeTests.examples())
                .background(Color(nsColor: .windowBackgroundColor))
            try save(panel, (scheme == .light ? "light" : "dark") + "-changes", scheme)
        }
        for (name, scheme, used, age) in [("light", ColorScheme.light, 22.0, 0.0),
                                          ("dark", .dark, 93.7, 0.0),
                                          ("stale", .dark, 0.0, 86400.0),
                                          ("expired", .light, 100.0, 300.0),
                                          ("pending", .dark, 100.0, 60.0),
                                          ("edge", .light, 0.1, 5.0)] {
            let reset = now.timeIntervalSince1970 + (name == "expired" ? 0 : (name == "edge" ? 604740 : 302400))
            let week = QuotaWindow(usedPercent: used, windowDurationMins: 10080, resetsAt: reset)
            let short = QuotaWindow(usedPercent: name == "pending" ? 100 : 37, windowDurationMins: 300,
                                    resetsAt: now.timeIntervalSince1970 + (name == "pending" ? -1 : 7200))
            let model = Model()
            model.onAC = false
            let pair = name == "light" || name == "edge" || name == "pending"
            model.snapshot = Snapshot(accountId: nil, rateLimits: Limit(planType: pair ? "plus" : "prolite",
                                      primary: pair ? short : week, secondary: pair ? week : nil),
                                      rateLimitsByLimitId: nil)
            model.now = now
            let date = now.addingTimeInterval(-age)
            model.updated = date
            if name == "stale" { model.problem = "后台刷新超时，请重试。" }
            var points = [Observation]()
            let length = name == "edge" ? 1 : 336
            for i in 0...length where i < 160 || i > 194 {
                let x = Double(i) / Double(length)
                let y = x - sin(x * 6 * .pi) / (6 * .pi)
                let time = date.addingTimeInterval(Double(i - length) * (name == "edge" ? 30 : 900))
                points.append(Observation(date: time, fraction: y * used / 100))
            }
            model.history = WeekHistory(reset: reset, owner: "fixture", points: points)
            let monthly = scheme == .dark ? 1000000.0 : 690
            UserDefaults.standard.register(defaults: ["monthlyCNY": monthly])
            if name == "edge" { model.fetching = true }
            let panel = Panel(model: model, apiCredits: credits, showMenuBarQuota: .constant(true), showDesktopFee: .constant(true))
            try save(panel, name + "-panel", scheme)
            if ["light", "dark", "edge", "stale"].contains(name) {
                try save(BudgetPopover(model: model, reserve: .constant(name == "dark" ? 8 : 5)), name + "-budget", scheme)
            }
            if name == "light" {
                let compact = ClockViewport(heightLimit: 600) { panel }
                try save(compact, "small-viewport", scheme)
                try save(ClockViewport(heightLimit:480) { panel }, "compact-viewport", scheme)
                let modes = VStack(alignment: .leading, spacing: 10) {
                    ForEach(MenuDisplay.allCases, id: \.self) { mode in
                        HStack(spacing: 6) {
                            Text(mode.title).foregroundStyle(.secondary)
                            Spacer()
                            MenuReadout(model: model, display: mode)
                        }
                    }
                }.padding(16).frame(width: 330).background(Color(nsColor: .windowBackgroundColor))
                try save(modes, "menu-options", scheme)
            }
            if (name == "dark" || name == "light"), let clock = week.feeClock(monthly: monthly) {
                let position = name == "light" ? 0.36 : 0.26
                let chart = UsageChart(points: points, clock: clock, preview: position)
                    .frame(width: 445).padding(20).background(Color(nsColor: .windowBackgroundColor))
                try save(chart, name + "-inspect", scheme)
            }
            let data = WidgetData(week: week, synced: date, monthly: monthly, planType: pair ? "plus" : "prolite")
            let entry = QuotaEntry(date: now, snapshot: data)
            let group = HStack(spacing: 14) {
                tile(entry, medium: false, scheme: scheme)
                tile(entry, medium: true, scheme: scheme)
            }.padding(16).background(Color.gray.opacity(0.4))
            try save(group, name + "-widgets", scheme)
        }
    }
}
