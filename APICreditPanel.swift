import SwiftUI

private let creditTint = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 0.47, green: 0.92, blue: 0.78, alpha: 1)
        : NSColor(srgbRed: 0.03, green: 0.39, blue: 0.36, alpha: 1)
})
private let grantsURL = URL(string: "https://platform.openai.com/settings/organization/billing/credit-grants")!
private let adminKeysURL = URL(string: "https://platform.openai.com/settings/organization/admin-keys")!
private let benefitURL = URL(string: "https://developers.openai.com/api/docs/guides/chatgpt-api-credits")!

func creditDate(_ date: Date, calendar: Calendar = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = calendar.timeZone
    let shiftDay = calendar.dateInterval(of: .day, for: date)?.duration != 86400
    formatter.dateFormat = shiftDay ? "yyyy/M/d HH:mm O" : "yyyy/M/d HH:mm"
    return formatter.string(from: date)
}

struct APICreditRow: View {
    @ObservedObject var store: APICreditStore
    let now: Date
    let pro100MonthlyCNY: Double?
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "gift").foregroundStyle(creditTint)
                Text("OpenAI API 赠额").fontWeight(.semibold)
                Spacer()
                let grant = store.ledger.display(at: now)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(grant?.summary(at: now) ?? "登记本期赠额").lineLimit(1).minimumScaleFactor(0.8)
                    if let grant, grant.active(at: now), let stamp = grant.balanceDate {
                        Text(creditDate(stamp) + (grant.checked == nil ? " 估算" : " 核对")).font(.caption2)
                    }
                }.foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            .font(.callout).padding(.horizontal, 11).padding(.vertical, 8)
            .background(creditTint.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .sheet(isPresented: $open) { APICreditPanel(store: store, pro100MonthlyCNY: pro100MonthlyCNY) }
        .onOpenURL { url in
            if url.scheme == Bundle.main.bundleIdentifier, url.host == "api-credits" { open = true }
        }
    }
}

private enum CreditPage {
    case overview, grant(CreditGrant?), balance(CreditGrant), connection(CreditGrant?)
}

struct APICreditPanel: View {
    @ObservedObject var store: APICreditStore
    let pro100MonthlyCNY: Double?
    #if OFFLINE_PREVIEW
    var previewTime: Date? = nil
    #endif
    @State private var page = CreditPage.overview
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch page {
            case .overview:
                HStack {
                    Label("OpenAI API 赠额", systemImage: "gift").font(.title3.bold())
                    Spacer()
                    Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                let current = Date()
                TimelineView(.explicit([current] + store.ledger.boundaries(after: current))) { time in
                    #if OFFLINE_PREVIEW
                    let date = previewTime ?? time.date
                    #else
                    let date = time.date
                    #endif
                    ScrollView { overview(at: date) }.frame(height: height(at: date))
                }
            case .grant(let existing):
                GrantEditor(store: store, existing: existing) { page = .overview }
            case .balance(let grant):
                BalanceEditor(store: store, grant: grant) { page = .overview }
            case .connection(let selected):
                CreditConnection(store: store, selected: selected) { page = .overview }
            }
        }
        .padding(22).frame(width: 460).tint(creditTint)
    }

    private func height(at date: Date) -> CGFloat {
        let past: CGFloat = (store.ledger.grants.contains { $0.expiry <= date } ? 42 : 0)
            + (store.ledger.priorEstimates(at: date).isEmpty ? 0 : 44)
        guard let grant = store.ledger.display(at: date), grant.active(at: date) else { return 182 + past }
        var size: CGFloat = 257
        if grant.remaining != nil { size += 24 }
        if grant.remaining != nil && pro100MonthlyCNY != nil { size += 22 }
        if grant.separateEstimate != nil { size += 24 }
        if grant.costs != nil { size += 24 }
        return size + past + (store.problem == nil ? 0 : 18)
    }

    private func balance(_ grant: CreditGrant) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(grant.remaining == nil ? "本期到账" : grant.balanceSource).font(.headline)
                Spacer()
                if let date = grant.balanceDate { Text(creditDate(date)).font(.caption).foregroundStyle(.secondary) }
            }
            Text(usd(grant.remaining ?? grant.amount))
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .foregroundStyle(creditTint).lineLimit(1).minimumScaleFactor(0.65)
            if let amount = grant.remaining {
                ProgressView(value: NSDecimalNumber(decimal: amount / grant.amount).doubleValue)
                    .accessibilityLabel("剩余占本期赠额的比例")
                Text((grant.checked == nil ? "估计已用 " : "核对时已用 ") + detailedUSD(grant.amount - amount)
                     + " / 到账 " + detailedUSD(grant.amount))
                if let estimate = grant.separateEstimate, let costs = grant.costs {
                    HStack {
                        Text(estimate).font(.callout.bold())
                        Spacer()
                        Text(creditDate(costs.date)).foregroundStyle(.secondary)
                    }
                }
                if let monthly = pro100MonthlyCNY {
                    Text("折合约 " + Cost.cny(NSDecimalNumber(decimal: amount).doubleValue * monthly / 100)
                         + "（每 US$100 按月费 " + Cost.cny(monthly) + " 折算）").foregroundStyle(.secondary)
                }
            } else { Text("余额待核对").foregroundStyle(.secondary) }
            Text(creditDate(grant.expiry) + " 到期 · 余款不结转").foregroundStyle(.secondary)
        }
        .font(.caption).monospacedDigit().padding(13)
        .background(creditTint.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
    }

    private func overview(at date: Date) -> some View {
        let grant = store.ledger.display(at: date)
        let active = grant?.active(at: date) == true
        return VStack(alignment: .leading, spacing: 11) {
            if let grant, active {
                balance(grant)
                HStack {
                    Button("核对余额") { page = .balance(grant) }
                    Button("修改本期") { page = .grant(grant) }
                    Button("登记新一期") { page = .grant(nil) }
                }
            } else if let grant, date < grant.start {
                Text("赠额尚未生效").font(.headline)
                Text(creditDate(grant.start) + " 生效")
                Button("查看账期") { page = .grant(grant) }
            } else {
                if let grant {
                    Text("上期赠额已到期").font(.headline)
                    Text(creditDate(grant.expiry) + " 到期 · 余款不结转").foregroundStyle(.secondary)
                } else {
                    Text("尚未登记 API 赠额").font(.headline)
                    Text("首期按剩余账期折算，请填写实际到账金额。").foregroundStyle(.secondary)
                }
                Button("登记本期赠额") { page = .grant(nil) }.buttonStyle(.borderedProminent)
            }
            HStack {
                Link("查看官方赠额 ↗", destination: grantsURL)
                Link("领取说明 ↗", destination: benefitURL)
                Spacer()
                Text(TimeZone.current.identifier).foregroundStyle(.secondary)
            }.font(.callout)
            Divider()
            HStack {
                Text("组织费用").font(.headline)
                Spacer()
                if store.boundGrant(at: date) != nil {
                    Button(store.syncing ? "同步中…" : (store.problem == nil ? "刷新费用" : "重试")) {
                        store.refresh(force: true)
                    }.disabled(store.syncing)
                }
                if store.connected || active {
                    Button(store.connected ? "管理连接" : "连接本期") { page = .connection(active ? grant : nil) }
                }
            }
            if let grant, active, let costs = grant.costs {
                Text(detailedUSD(costs.amount) + " · " + creditDate(costs.from ?? grant.anchor) + " 至 " + creditDate(costs.date))
                    .font(.caption).monospacedDigit()
            }
            if let problem = store.problem {
                Label(problem, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.primary)
            } else {
                let info = store.boundGrant(at: date) != nil ? "仅本期 · 每 30 分钟更新，到期停止"
                    : (active ? (store.connected ? "本机已保存密钥 · 本期未连接" : "连接本期后，按组织费用估算余额")
                              : "登记生效中的赠额后可连接")
                Text(info).font(.caption).foregroundStyle(.secondary)
            }
            let prior = store.ledger.priorEstimates(at: date)
            if !prior.isEmpty {
                Divider()
                DisclosureGroup("历史费用（\(prior.count)）") {
                    ForEach(Array(prior.enumerated()), id: \.offset) { _, snapshot in
                        if let cost = snapshot.costs {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(creditDate(snapshot.start) + " 起 · 到账 " + usd(snapshot.amount))
                                Text(creditDate(cost.date) + " · 费用 " + detailedUSD(cost.amount)
                                     + (snapshot.estimatedRemaining.map { " · 估算余额 " + usd($0) } ?? ""))
                                if let anchor = snapshot.checked {
                                    Text(creditDate(anchor.date) + " 核对 " + usd(anchor.amount)).foregroundStyle(.secondary)
                                }
                            }.font(.caption).padding(.vertical, 4)
                        }
                    }
                }
            }
            let ended = store.ledger.grants.filter { $0.expiry <= date }
            if !ended.isEmpty {
                Divider()
                DisclosureGroup("过往账期（\(ended.count)）") {
                    ForEach(ended) { grant in
                        HStack {
                            Text(creditDate(grant.expiry) + " 到期 · 到账 " + usd(grant.amount))
                            Spacer()
                            Button("查看") { page = .grant(grant) }
                        }.font(.caption).padding(.top, 3)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 3)
    }
}

func dollars(_ text: String) -> Decimal? {
    AmountField.creditUSD.parse(text)
}

private struct GrantEditor: View {
    @ObservedObject var store: APICreditStore
    let existing: CreditGrant?
    let done: () -> Void
    @State private var amount: String
    @State private var start: Date
    @State private var expiry: Date
    @State private var balance = ""
    @State private var checked = Date()
    @State private var error: String?

    init(store: APICreditStore, existing: CreditGrant?, done: @escaping () -> Void) {
        self.store = store
        self.existing = existing
        self.done = done
        let now = Calendar.current.dateInterval(of: .minute, for: Date())!.start
        // If the previous cycle just ended, suggest its renewal boundary.
        let prior = store.ledger.latest(at: now)
        let nextStart = prior.flatMap { $0.expiry <= now && now.timeIntervalSince($0.expiry) < 28 * 86400 ? $0.expiry : nil }
        let first = existing?.start ?? nextStart ?? now
        _checked = State(initialValue: now)
        _start = State(initialValue: first)
        _expiry = State(initialValue: existing?.expiry ?? Calendar.current.date(byAdding: .month, value: 1, to: first)!)
        _amount = State(initialValue: existing.map { NSDecimalNumber(decimal: $0.amount).stringValue } ?? "")
    }
    var body: some View {
        Text(existing == nil ? "登记 API 赠额" : "账期记录").font(.title3.bold())
        Text("按 Credit grants 登记实际到账金额 · \(TimeZone.current.identifier)")
            .font(.callout).foregroundStyle(.secondary)
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow { Text("到账金额（USD）"); TextField("例如 100.00", text: $amount) }
            GridRow { Text("生效时间"); DatePicker("生效时间", selection: $start).labelsHidden() }
            GridRow { Text("到期时间"); DatePicker("到期时间", selection: $expiry).labelsHidden() }
            if existing == nil {
                GridRow { Text("官方余额（USD）"); TextField("选填", text: $balance) }
                if !balance.isEmpty {
                    GridRow { Text("核对时间"); DatePicker("核对时间", selection: $checked).labelsHidden() }
                }
            }
        }.textFieldStyle(.roundedBorder)
        if let grant = existing {
            if store.ledger.link?.grantID == grant.id,
               start != grant.start || expiry != grant.expiry || dollars(amount) != grant.amount {
                Text("修改金额或账期后，需要重新连接。").font(.caption)
            }
            if let reading = grant.checked { Text("上次核对 " + usd(reading.amount) + " · " + creditDate(reading.date)).font(.caption) }
            if let costs = grant.costs { Text("截至 " + creditDate(costs.date) + " 的组织费用 " + usd(costs.amount)).font(.caption) }
        }
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
        HStack {
            Link("查看官方赠额 ↗", destination: grantsURL)
            Spacer()
            Button("返回", action: done).keyboardShortcut(.cancelAction)
            Button("保存") {
                do {
                    guard let issued = dollars(amount), issued > 0 else { throw CreditError("请填写实际到账的美元金额。") }
                    var grant = existing ?? CreditGrant(start: start, expiry: expiry, amount: issued)
                    grant.start = start
                    grant.expiry = expiry
                    grant.amount = issued
                    if existing == nil, !balance.isEmpty {
                        guard let value = dollars(balance) else { throw CreditError("请输入有效的美元余额。") }
                        grant.checked = CreditReading(amount: value, date: checked)
                    }
                    try store.saveGrant(grant)
                    done()
                } catch { self.error = error.localizedDescription }
            }.keyboardShortcut(.defaultAction)
        }
    }
}

struct BalanceEditor: View {
    @ObservedObject var store: APICreditStore
    let grant: CreditGrant
    let done: () -> Void
    @State private var amount = ""
    @State private var date = Date()
    @State private var keepLink: CreditLink?
    @State private var error: String?
    var body: some View {
        Text("核对官方余额").font(.title3.bold())
        Text("填写本期 Credit grants 余额。")
            .font(.callout).foregroundStyle(.secondary)
        HStack { Text("剩余（USD）"); TextField("例如 63.25", text: $amount).textFieldStyle(.roundedBorder) }
        DatePicker("核对时间", selection: $date)
        if let link = store.ledger.link, link.grantID == grant.id {
            Toggle("用本期连接从核对时间重新估算", isOn: Binding(
                get: { keepLink == link }, set: { keepLink = $0 ? link : nil }))
            if keepLink != link {
                Text("更新余额后暂停费用同步。").font(.caption).foregroundStyle(.secondary)
            }
        }
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
        HStack {
            Link("查看官方赠额 ↗", destination: grantsURL)
            Spacer()
            Button("返回", action: done).keyboardShortcut(.cancelAction)
            Button("保存") {
                do {
                    guard let value = dollars(amount) else { throw CreditError("请输入官方显示的美元余额。") }
                    var updated = grant
                    updated.checked = CreditReading(amount: value, date: date)
                    try store.saveGrant(updated, retaining: keepLink)
                    done()
                } catch { self.error = error.localizedDescription }
            }.keyboardShortcut(.defaultAction)
        }
    }
}

struct CreditConnection: View {
    @ObservedObject var store: APICreditStore
    let selected: CreditGrant?
    let done: () -> Void
    @State private var key = ""
    @State private var confirmed = false
    @State private var replace = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?
    private var reuse: Bool { store.connected && !replace }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("连接组织费用").font(.title3.bold())
            if let selected {
                VStack(alignment: .leading, spacing: 5) {
                    Text("本期到账 " + usd(selected.amount)).font(.headline)
                    Text(creditDate(selected.start) + " 至 " + creditDate(selected.expiry))
                    if let checked = selected.checked {
                        Text(creditDate(checked.date) + " 核对 " + usd(checked.amount))
                    }
                }.font(.callout).monospacedDigit()
                if store.connected {
                    Picker("密钥", selection: $replace) {
                        Text("使用本机密钥").tag(false)
                        Text("更换密钥").tag(true)
                    }.pickerStyle(.segmented).onChange(of: replace) { _, _ in
                        confirmed = false
                        key = ""
                    }
                }
                if !reuse {
                    SecureField("Admin API Key", text: $key).textFieldStyle(.roundedBorder)
                        .onChange(of: key) { _, _ in confirmed = false }
                    HStack {
                        Link("打开 OpenAI Admin keys ↗", destination: adminKeysURL)
                        Spacer()
                        Text("保存在本机钥匙串").foregroundStyle(.secondary)
                    }.font(.caption)
                }
                Toggle("我确认该密钥属于领取这笔赠额的组织", isOn: $confirmed)
                Text("仅同步这一期的费用，到期停止。").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("当前没有生效中的赠额。")
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if store.connected {
                    Button("断开并移除密钥") {
                        do { try store.disconnect(); key = ""; done() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                Spacer()
                Button("返回", action: done).keyboardShortcut(.cancelAction)
                if let selected {
                    Button(operation == nil ? "连接本期" : "连接中…") {
                        error = nil
                        operation = Task {
                            defer { operation = nil }
                            do {
                                try await store.connect(reuse ? nil : key, to: selected)
                                key = ""
                                done()
                            } catch {
                                confirmed = false
                                self.error = error.localizedDescription
                            }
                        }
                    }.keyboardShortcut(.defaultAction)
                        .disabled(!confirmed || (!reuse && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
        }
        .disabled(operation != nil)
        .onDisappear { operation?.cancel(); key = "" }
    }
}
