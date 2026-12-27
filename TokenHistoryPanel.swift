import SwiftUI

let tokenTeal = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 0.47, green: 0.92, blue: 0.78, alpha: 1)
        : NSColor(srgbRed: 0.03, green: 0.39, blue: 0.36, alpha: 1)
})
private var localZone: String { TimeZone.current.identifier == "Asia/Shanghai" ? "北京时间" : TimeZone.current.identifier }

enum LocalLabel {
    static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = pattern
        return f
    }
    static let date = formatter("yyyy-MM-dd")
    static let day = formatter("M月d日")
    static let clock = formatter("HH:mm")
    static let seconds = formatter("HH:mm:ss")
}

func shortTokens(_ n: Int64) -> String {
    let unit: (Double, String)
    if n >= 100_000_000 { unit = (100_000_000, " 亿") }
    else if n >= 10_000 { unit = (10_000, " 万") }
    else { return n.formatted() }
    return (Double(n) / unit.0).formatted(.number.precision(.fractionLength(0...2))) + unit.1
}

func dateOf(_ t: Int) -> Date { Date(timeIntervalSince1970: Double(t)) }
private func dayText(_ d: Date) -> String { LocalLabel.date.string(from: d) }
func clockText(_ d: Date) -> String { LocalLabel.clock.string(from: d) }
private func hourText(_ hour: Int, calendar: Calendar = .current) -> String {
    let start = dateOf(hour)
    let day = calendar.dateInterval(of: .day, for: start)!
    let stop = min(hour + 3600, Int(day.end.timeIntervalSince1970))
    return dayText(start) + "  " + TokenTime.span(hour, stop, zone: calendar.timeZone, shift: day.duration != 86400)
}

private struct TokenStat: View {
    let title: String
    let amount: Int64?
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(amount.map(shortTokens) ?? "—").font(.system(size: 23, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(tokenTeal)
                .help(amount.map { $0.formatted() + " tokens" } ?? "")
            Text(detail).font(.caption).lineLimit(2).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TokenHistoryButton: View {
    let model: Model
    let store: TokenHistoryStore
    @State private var shows = false
    var body: some View {
        Button { shows = true } label: { Label("用量历史", systemImage: "chart.bar.xaxis") }
            .sheet(isPresented: $shows, onDismiss: { store.close() }) {
                TokenHistoryPanel(store: store, model: model).onAppear { store.open() }.onDisappear { store.close() }
            }
    }
}

enum HistoryTab: String, CaseIterable {
    case hourly = "本机时段", chat = "按对话", account = "账户日报", weeks = "周额度"
}

struct TokenHistoryPanel: View {
    let model: Model
    @ObservedObject var store: TokenHistoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var tab = HistoryTab.hourly
    @State private var curveChatID: String?
    @State private var preferredChatID: String?

    init(store: TokenHistoryStore, model: Model, initialTab: HistoryTab = .hourly) {
        self.store = store
        self.model = model
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        let issues = HistoryIssues(tab: tab, store: store)
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("用量历史").font(.title2.weight(.bold))
                Spacer()
                if tab == .weeks {
                    WeekRefreshButton(model: model, store: store)
                } else if tab == .account {
                    Button(store.accountProblem == nil ? "刷新" : "重试") { store.refresh() }
                        .disabled(store.loadingAccount)
                } else if !issues.showFailure {
                    Button(issues.action) { store.refresh() }.disabled(store.busy)
                }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("查看内容", selection: $tab) {
                ForEach(HistoryTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if tab == .account {
                AccountUsageTab(model: model, store: store)
            } else {
                if tab == .weeks {
                    DailyQuotaSummary(model: model)
                    Divider()
                }
                if issues.showFailure {
                    HistoryIssuesFailure(issues: issues, busy: store.busy) { store.refresh() }
                        .id(tab)
                } else if tab == .weeks {
                    QuotaCycleHistory(history: store.history, busy: store.busy)
                } else if let history = store.history {
                    if history.chats.isEmpty && history.minutes.isEmpty && curveChatID == nil && store.chatQuery.isEmpty {
                        ContentUnavailableView(tab == .chat ? "暂无本机对话" : "暂无本机用量记录",
                                               systemImage: tab == .chat ? "bubble.left.and.bubble.right" : "chart.bar")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        localHistory(history)
                    }
                } else {
                    ProgressView("正在读取本机记录…").controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if store.history != nil && !issues.showFailure {
                    Spacer(minLength: 0)
                    HStack(spacing: 9) {
                        Text(tab == .weeks ? "历周记录 · " + localZone : "本机记录 · \(localZone) · 含缓存输入")
                            .font(.caption).foregroundStyle(.secondary)
                        if issues.count > 0 {
                            HistoryIssuesButton(issues: issues).id(tab)
                            if tab == .weeks {
                                Button(issues.localAction) { store.refresh() }
                                    .controlSize(.small).disabled(store.busy)
                            }
                        }
                        Spacer(minLength: 0)
                        if store.busy { ProgressView().controlSize(.mini) }
                        if let updated = store.updated {
                            Text((issues.problem == nil ? "更新于 " : "上次更新 ") + LocalLabel.seconds.string(from: updated))
                                .monospacedDigit().font(.caption).foregroundStyle(.secondary).fixedSize()
                        }
                    }
                }
            }
        }
        .padding(20).frame(width: 650, height: 490, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private func localHistory(_ history: LocalTokenHistory) -> some View {
        switch tab {
        case .hourly:
            HourlyTokens(history: history, asOf: store.updated ?? Date(), chatID: $curveChatID)
        case .chat:
            ConversationTokens(history: history, asOf: store.updated ?? .distantPast,
                               search: $store.chatQuery, selected: $store.selectedChat,
                               preferred: $preferredChatID) { id in
                store.selectedChat = id
                curveChatID = id
                tab = .hourly
            }
        case .weeks, .account: EmptyView()
        }
    }
}

// Keep the last scan's warnings separate from any failure to refresh it.
struct HistoryIssues {
    let problem: String?
    let warnings: [String]
    let weeks: Bool
    let showFailure: Bool
    let action: String
    var count: Int { warnings.count + (problem == nil ? 0 : 1) }
    var localAction: String { weeks ? "重新读取本机记录" : action }
    var summary: String {
        if count == 1, let label = problem ?? warnings.first, label.count <= 19 {
            return label.hasSuffix("。") ? String(label.dropLast()) : label
        }
        if problem != nil { return count == 1 ? "刷新失败" : "刷新失败 · \(count) 项问题" }
        return "\(count) 项读取问题"
    }

    init(tab: HistoryTab, store: TokenHistoryStore) {
        let local = tab != .account
        let history = local ? store.history : nil
        problem = local ? store.problem : nil
        warnings = history?.issues ?? []
        weeks = tab == .weeks
        let empty: Bool
        if let history {
            empty = weeks ? history.weeks.isEmpty :
                (tab == .chat ? history.chats.isEmpty : history.minutes.isEmpty && history.chats.isEmpty)
        } else { empty = true }
        showFailure = empty && (problem != nil || !warnings.isEmpty)
        action = problem != nil || history?.retrySuggested == true ? "重试" : "刷新"
    }
}

private struct HistoryIssuesFailure: View {
    let issues: HistoryIssues
    let busy: Bool
    let refresh: () -> Void

    var body: some View {
        let title = issues.weeks ? "未读到本机历周记录" : "未读到本机记录"
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            if let message = issues.problem ?? issues.warnings.first {
                Text(verbatim: message).textSelection(.enabled)
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if issues.count > 1 { HistoryIssuesButton(issues: issues) }
                Button(busy ? "读取中…" : issues.localAction) { refresh() }
                    .buttonStyle(.bordered).disabled(busy)
            }.padding(.top, 3)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HistoryIssuesButton: View {
    let issues: HistoryIssues
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(issues.summary)
                Image(systemName: "chevron.up").font(.caption2)
            }
        }
        .controlSize(.small).fixedSize()
        .accessibilityLabel("查看本机记录问题，" + issues.summary)
        .popover(isPresented: $presented, arrowEdge: .bottom) { HistoryIssuesDetail(issues: issues) }
    }
}

struct HistoryIssuesDetail: View {
    let issues: HistoryIssues

    private var rows: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let problem = issues.problem {
                Text(verbatim: problem)
                if !issues.warnings.isEmpty {
                    Divider()
                    Text("上次读取").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            ForEach(issues.warnings, id: \.self) { warning in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(verbatim: warning)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("本机记录 · \(issues.count) 项问题").font(.headline)
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows.padding(.trailing, 12) }.frame(height: 210)
            }.frame(maxHeight: 210)
        }.padding(16).frame(width: 344).fixedSize(horizontal: false, vertical: true)
    }
}

// Keep one immutable rollup per loaded snapshot. A selection or a change of
// chart grain should not need to enumerate a whole year of local activity.
struct TokenDayIndex {
    let totals: [Date: Int64]
    let dates: [Date]
    let peakDay: (key: Date, value: Int64)?
    let peakHour: (key: Int, value: Int64)?

    init(minutes: [Int: Int64], asOf: Date, daysBack: Int, calendar: Calendar) {
        let today = calendar.startOfDay(for: asOf)
        let first = daysBack > 0 ? calendar.date(byAdding: .day, value: 1 - daysBack, to: today)! : .distantPast
        let zone = calendar.timeZone
        let lower = Int(first.timeIntervalSince1970), upper = Int(asOf.timeIntervalSince1970)
        var starts: [Int: Date] = [:]
        var days: [Date: Int64] = [:], hours: [Int: Int64] = [:]
        for (stamp, amount) in minutes where stamp >= lower && stamp <= upper && amount > 0 {
            // The day key only groups local dates. Real hour bins use elapsed
            // time from the actual midnight, including the second autumn hour.
            let time = dateOf(stamp)
            let civil = Int(floor((Double(stamp) + Double(zone.secondsFromGMT(for: time))) / 86400))
            let day = starts[civil] ?? calendar.startOfDay(for: time)
            starts[civil] = day
            let start = Int(day.timeIntervalSince1970)
            let hour = start + (stamp - start) / 3600 * 3600
            days[day, default: 0] += amount
            hours[hour, default: 0] += amount
        }
        totals = days
        dates = days.keys.sorted(by: >)
        peakDay = days.max { ($0.value, $0.key) < ($1.value, $1.key) }
        peakHour = hours.max { ($0.value, $0.key) < ($1.value, $1.key) }
    }
}

private struct CurveStat: View {
    let title: String
    let amount: Int64?
    let detail: String

    var body: some View {
        let exact = amount.map { $0.formatted() + " tokens" } ?? "暂无记录"
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(amount.map(curveTokens) ?? "—").font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(tokenTeal)
            Text(detail).font(.caption).lineLimit(2).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading).help(exact)
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(exact + "，" + detail)
    }
}

private struct HourlyTokens: View {
    let history: LocalTokenHistory
    let asOf: Date
    @Binding var chatID: String?
    @State private var daysBack = 0
    @State private var chosenDay: Date?
    @State private var grain = TokenGrain.hour
    @Environment(\.timeZone) private var zone
    @State private var index: TokenDayIndex?
    @State private var source = [Int: Int64]()
    @State private var title: String?
    private struct Request: Equatable {
        let stamp: Date
        let chat: String?
        let days: Int
        let zone: TimeZone
    }

    var body: some View {
        let current = Request(stamp: asOf, chat: chatID, days: daysBack, zone: zone)
        var cal = Calendar.current
        cal.timeZone = zone
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                if chatID != nil {
                    Text(title ?? "所选对话").font(.headline).lineLimit(1).truncationMode(.middle).help(title ?? "")
                    Button("全部对话") { chatID = nil }.controlSize(.small).fixedSize()
                } else {
                    Text("Token 分时消耗").font(.headline)
                }
                Spacer(minLength: 6)
                Picker("时间范围", selection: $daysBack) {
                    Text("近 7 天").tag(7); Text("近 30 天").tag(30); Text("全部").tag(0)
                }.labelsHidden().fixedSize().controlSize(.small).accessibilityLabel("时间范围")
            }
            if let index {
                if let peak = index.peakDay, let hour = index.peakHour, let recent = index.dates.first {
                    let day = chosenDay.flatMap { index.totals[$0] != nil ? $0 : nil } ?? recent
                    HStack(spacing: 18) {
                        CurveStat(title: "用量最高的一天", amount: peak.value, detail: dayText(peak.key))
                        CurveStat(title: "用量最高的一小时", amount: hour.value, detail: hourText(hour.key, calendar: cal))
                    }
                    Divider()
                    HStack(alignment: .top, spacing: 12) {
                        dayList(index, selected: day, calendar: cal)
                        Divider()
                        TokenConsumptionCurve(day: TokenCurveDay(day: day, minutes: source, asOf: asOf, calendar: cal),
                                              grain: $grain)
                            .id(chatID)
                    }
                } else {
                    Text(chatID != nil && title == nil ? "所选对话已不在本机记录中" : "所选时段暂无请求记录")
                        .foregroundStyle(.secondary)
                }
            } else { ProgressView().controlSize(.small) }
        }
        .task(id: current) {
            let chat = chatID.flatMap { id in history.chats.first { $0.id == id } }
            let minutes = chatID == nil ? history.minutes : (chat?.minutes ?? [:])
            let calendar = cal
            let ready = await Task.detached(priority: .userInitiated) {
                TokenDayIndex(minutes: minutes, asOf: current.stamp, daysBack: current.days, calendar: calendar)
            }.value
            guard !Task.isCancelled else { return }
            source = minutes
            title = chat.map { ConversationDisplay.title($0, history: history) }
            index = ready
        }
        .onChange(of: chatID) { _, _ in chosenDay = nil; index = nil }
        .onChange(of: daysBack) { _, _ in chosenDay = nil; index = nil }
    }

    private func dayList(_ index: TokenDayIndex, selected: Date, calendar: Calendar) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(index.dates, id: \.self) { day in
                        let value = index.totals[day] ?? 0
                        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: asOf)
                        Button { chosenDay = day } label: {
                            HStack(spacing: 3) {
                                Text(sameYear ? LocalLabel.day.string(from: day) : dayText(day))
                                Spacer(minLength: 2)
                                Text(curveTokens(value)).monospacedDigit()
                            }
                            .font(.caption).lineLimit(1).minimumScaleFactor(0.78)
                            .padding(.horizontal, 6).padding(.vertical, 5)
                            .background(day == selected ? tokenTeal.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .overlay(alignment: .leading) {
                                if day == selected { Capsule().fill(tokenTeal).frame(width: 2).padding(.vertical, 4) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).id(day)
                        .accessibilityLabel(dayText(day)).accessibilityValue(value.formatted() + " tokens")
                        .accessibilityAddTraits(day == selected ? .isSelected : [])
                    }
                }
            }
            .onAppear { reader.scrollTo(selected) }
        }.frame(width: 147)
    }
}

enum ConversationDisplay {
    // Titles can come from automatic summaries. Keep paths and identifiers out
    // of visible labels, tooltips and accessibility values, including on the curve.
    private static let privateText = try! NSRegularExpression(
        pattern: #"(?i)(?:file://|~/|(?<![\w/])/(?!/)|[a-z]:\\)\S+|[\w.+-]+@[\w.-]+\.\w+|\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b"#)
    static func title(_ chat: ChatTokenUsage, history: LocalTokenHistory) -> String {
        var title = history.names[chat.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        for token in [chat.id, chat.account] where !token.isEmpty {
            title = title.replacingOccurrences(of: token, with: " ", options: .caseInsensitive)
        }
        title = privateText.stringByReplacingMatches(in: title, range: NSRange(title.startIndex..., in: title),
                                                     withTemplate: " ")
        title = title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return title.isEmpty ? "未命名对话" : title
    }

    static func time(_ stamp: Int, asOf: Date, zone: TimeZone, seconds: Bool = false) -> String {
        guard stamp > 0 else { return "时间未知" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date = dateOf(stamp)
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        let prefix = (calendar.component(.year, from: asOf) == day.year ? "" : "\(day.year!)/")
            + "\(day.month!)/\(day.day!) "
        var text = prefix + TokenTime.clock(stamp, zone: zone)
        if seconds { text += String(format: ":%02d", calendar.component(.second, from: date)) }
        if let span = calendar.dateInterval(of: .day, for: date), span.duration > 86400 {
            text += " " + TokenTime.offset(stamp, zone: zone)
        }
        return text
    }

    static func peak(_ stamp: Int, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date = dateOf(stamp)
        guard let day = calendar.dateInterval(of: .day, for: date) else { return "时间未知" }
        let stop = min(stamp + 3600, Int(day.end.timeIntervalSince1970))
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d  ", parts.year!, parts.month!, parts.day!)
            + TokenTime.span(stamp, stop, zone: zone, shift: day.duration != 86400)
    }
}

struct ConversationMatches {
    let rows: [ChatTokenUsage]
    let positions: [String: Int]

    init(history: LocalTokenHistory, query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // ASCII session IDs cannot contain a CJK ideograph. Keep localized
        // matching for titles and for identifiers outside the usual alphabet.
        let ideograph = term.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let matchesUnnamed = "未命名对话".localizedCaseInsensitiveContains(term)
        rows = term.isEmpty ? history.chats : history.chats.filter {
            if Task.isCancelled { return false }
            if matchesUnnamed && history.names[$0.id] == nil { return true }
            let name = history.name($0)
            if name.contains(term) || name.localizedCaseInsensitiveContains(term) { return true }
            if ideograph && $0.id.utf8.allSatisfy({ $0 < 128 }) { return false }
            return $0.id.localizedCaseInsensitiveContains(term)
        }
        var index = [String: Int](minimumCapacity: rows.count)
        for (i, row) in rows.enumerated() { index[row.id] = i }
        positions = index
    }

    func chat(_ selected: String?) -> ChatTokenUsage? {
        if let selected, let position = positions[selected] { return rows[position] }
        return rows.first
    }

    func adjacent(_ selected: String?, forward: Bool) -> String? {
        guard !rows.isEmpty else { return nil }
        let index = selected.flatMap { positions[$0] } ?? 0
        return rows[min(rows.count - 1, max(0, index + (forward ? 1 : -1)))].id
    }
}

private struct ConversationTokens: View {
    let history: LocalTokenHistory
    let asOf: Date
    @Binding var search: String
    @Binding var selected: String?
    @Binding var preferred: String?
    let showCurve: (String) -> Void
    @Environment(\.timeZone) private var zone
    @FocusState private var searching: Bool
    @State private var matches: ConversationMatches?
    @State private var loaded: Query?
    @State private var pendingSubmit: Query?
    private struct Query: Equatable {
        let text: String
        let stamp: Date
    }
    private var key: Query {
        Query(text: search.trimmingCharacters(in: .whitespacesAndNewlines), stamp: asOf)
    }

    private func choose(_ id: String) {
        selected = id
        preferred = id
    }

    private func open(_ chat: ChatTokenUsage?) {
        guard let chat, !chat.minutes.isEmpty else { return }
        choose(chat.id)
        showCurve(chat.id)
    }

    private func submit() {
        if loaded == key { open(matches?.chat(selected)) }
        else { pendingSubmit = key }
    }

    private func navigate(_ forward: Bool) -> KeyPress.Result {
        guard loaded == key, let id = matches?.adjacent(selected, forward: forward) else { return .ignored }
        choose(id)
        return .handled
    }

    var body: some View {
        let request = key
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                TextField("按名称或 ID 搜索对话", text: $search)
                    .textFieldStyle(.roundedBorder).focused($searching)
                    .onSubmit { submit() }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                        guard press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty,
                              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
                        else { return .ignored }
                        return navigate(press.key == .downArrow)
                    }
                    .help("上下键选择，回车查看消耗曲线")
                if !search.isEmpty {
                    Button { search = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
                if loaded == request, let matches {
                    Text("\(matches.rows.count) 个对话").font(.caption).foregroundStyle(.secondary)
                }
                Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("f", modifiers: .command).accessibilityLabel("搜索对话").help("搜索对话 (⌘F)")
            }
            if let matches, loaded == request {
                if let chat = matches.chat(selected) {
                    HStack(alignment: .top, spacing: 15) {
                        conversations(matches, current: chat)
                        Divider()
                        details(chat)
                    }
                } else {
                    Text(history.chats.isEmpty ? "暂无本机对话记录" : "没有匹配的对话").foregroundStyle(.secondary)
                }
            } else { ProgressView().controlSize(.small) }
        }
        .onChange(of: request) { _, next in
            if pendingSubmit != next { pendingSubmit = nil }
        }
        .task(id: request) {
            let snapshot = history
            if snapshot.chats.count > 1000 && !request.text.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
            }
            let task = Task.detached(priority: .userInitiated) {
                ConversationMatches(history: snapshot, query: request.text)
            }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled, request == key else { return }
            matches = result
            loaded = request
            // The visible row drives live refresh. A provisional first match
            // must not replace the user's last choice when the query clears.
            if preferred == nil { preferred = selected }
            selected = result.chat(preferred)?.id
            if request.text.isEmpty { preferred = selected }
            if pendingSubmit == request {
                pendingSubmit = nil
                open(result.chat(selected))
            }
        }
    }

    private func conversations(_ matches: ConversationMatches, current: ChatTokenUsage) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(matches.rows) { item in
                        let title = ConversationDisplay.title(item, history: history)
                        let stamp = ConversationDisplay.time(max(item.latestAt, item.turnAt), asOf: asOf, zone: zone)
                        Button { choose(item.id) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(title).lineLimit(2).truncationMode(.middle)
                                HStack(spacing: 4) {
                                    Text(stamp)
                                    Spacer(minLength: 0)
                                    Text(item.minutes.isEmpty ? "暂无用量" : curveTokens(item.total))
                                }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                    .lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(7)
                            .background(item.id == current.id ? tokenTeal.opacity(0.12) : .clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                            .overlay(alignment: .leading) {
                                if item.id == current.id { Capsule().fill(tokenTeal).frame(width: 2).padding(.vertical, 4) }
                            }
                            .contentShape(Rectangle())
                        }
                        .id(item.id).buttonStyle(.plain).help(title)
                        .accessibilityLabel(title)
                        .accessibilityValue(stamp + "，" + (item.minutes.isEmpty ? "暂无用量" : item.total.formatted() + " tokens"))
                        .accessibilityAddTraits(item.id == current.id ? .isSelected : [])
                    }
                }
            }
            .onAppear { reader.scrollTo(current.id) }
            .onChange(of: current.id) { _, id in reader.scrollTo(id) }
        }.frame(width: 201)
    }

    private func details(_ chat: ChatTokenUsage) -> some View {
        let name = ConversationDisplay.title(chat, history: history)
        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top) {
                Text(name).font(.headline).lineLimit(2).truncationMode(.middle).help(name).textSelection(.enabled)
                Spacer(minLength: 5)
                Button("查看消耗曲线") { open(chat) }.controlSize(.small).fixedSize()
                    .disabled(chat.minutes.isEmpty)
            }
            if chat.minutes.isEmpty {
                Text("暂无已完成的请求").foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    CurveStat(title: "对话累计", amount: chat.total, detail: chat.total.formatted() + " tokens")
                    CurveStat(title: "最近一轮", amount: chat.turnAt > 0 ? chat.turnTokens : nil,
                              detail: chat.turnAt > 0 ? time(chat.turnAt) + " 开始" : "暂无轮次")
                    CurveStat(title: "最近请求", amount: chat.latestAt > 0 ? chat.latest : nil,
                              detail: chat.latestAt > 0 ? time(chat.latestAt) : "等待读数")
                }
                Divider()
                if chat.chatInput != nil || chat.turnInput != nil || chat.requestInput != nil {
                    CacheBreakdown(chat: chat)
                } else {
                    HStack {
                        Text("输入缓存").font(.headline)
                        Spacer()
                        Text("暂无明细").foregroundStyle(.secondary)
                    }
                }
                ConversationPeak(chat: chat, asOf: asOf).id(chat.id)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func time(_ stamp: Int) -> String {
        ConversationDisplay.time(stamp, asOf: asOf, zone: zone, seconds: true)
    }
}

private struct CacheBreakdown: View {
    let chat: ChatTokenUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 0) {
                Text("输入缓存").font(.headline)
                Spacer()
                Text("tokens").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text("命中率").frame(width: 148, alignment: .trailing)
                ForEach(["输入合计", "已缓存", "未缓存"], id: \.self) { title in
                    Text(title).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }.font(.caption).foregroundStyle(.secondary)
            row("对话累计", chat.chatInput)
            row("最近一轮", chat.turnInput)
            row("最近请求", chat.requestInput)
        }
    }

    private func count(_ value: Int64?) -> some View {
        let exact = value?.formatted() ?? "—"
        return ViewThatFits(in: .horizontal) {
            Text(exact).fixedSize()
            Text(value.map(curveTokens) ?? "—").lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .help(exact)
    }

    private func row(_ title: String, _ item: CachedInput?) -> some View {
        let rate = item?.percentage ?? "—"
        return HStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(title).font(.caption).frame(width: 46, alignment: .leading)
                GeometryReader { geometry in
                    if let fraction = item?.fraction {
                        Capsule().fill(Color.secondary.opacity(0.16))
                        Capsule().fill(tokenTeal).frame(width: geometry.size.width * fraction)
                    }
                }.frame(height: 5)
                Text(rate).fontWeight(.medium).frame(width: 50, alignment: .trailing)
            }.frame(width: 148)
            count(item?.input)
            count(item?.cached)
            count(item?.uncached)
        }
        .font(.system(size: 11)).monospacedDigit()
        .textSelection(.enabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + "输入缓存")
        .accessibilityValue(description(item))
        .contextMenu {
            if let item {
                Button("复制\(title)输入明细") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    board.setString(title + "　" + description(item), forType: .string)
                }
            }
        }
    }

    private func description(_ item: CachedInput?) -> String {
        guard let item else { return "暂无记录" }
        let rate = item.input == 0 ? "无输入" : "命中率 \(item.percentage)"
        return "\(rate)，输入 \(item.input)，已缓存 \(item.cached)，未缓存 \(item.uncached)"
    }
}

private struct ConversationPeak: View {
    let chat: ChatTokenUsage
    let asOf: Date
    @Environment(\.timeZone) private var zone
    @State private var peak: (key: Int, value: Int64)?
    private struct Stamp: Equatable {
        let date: Date
        let zone: TimeZone
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            if let peak {
                HStack {
                    Text("最高小时　" + ConversationDisplay.peak(peak.key, zone: zone))
                    Spacer(minLength: 4)
                    Text(peak.value.formatted() + " tokens").fontWeight(.semibold)
                        .monospacedDigit().textSelection(.enabled)
                }.font(.caption)
            }
        }
        .frame(minHeight: 22, alignment: .top)
        .task(id: Stamp(date: asOf, zone: zone)) {
            let minutes = chat.minutes, date = asOf, timeZone = zone
            let result = await Task.detached(priority: .userInitiated) {
                var cal = Calendar.current
                cal.timeZone = timeZone
                return TokenDayIndex(minutes: minutes, asOf: date, daysBack: 0, calendar: cal).peakHour
            }.value
            if !Task.isCancelled { peak = result }
        }
    }
}

private struct AccountUsageTab: View {
    @ObservedObject var model: Model
    let store: TokenHistoryStore
    var body: some View {
        AccountTokenDays(store: store)
            .onAppear { store.showAccount(owner: model.history.owner) }
            .onChange(of: model.history.owner) { _, owner in store.showAccount(owner: owner) }
            .onDisappear { store.leaveAccount() }
    }
}

struct AccountReadings: View {
    let heading: String
    let entries: [(String, Int64)]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading).font(.headline)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(entries.indices, id: \.self) { index in
                        let item = entries[index]
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(item.0).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(item.0)
                            Spacer(minLength: 6)
                            Text(item.1.formatted()).monospacedDigit().fixedSize()
                        }.frame(height: 24)
                            .textSelection(.enabled).accessibilityElement(children: .combine)
                    }
                }
            }.frame(height: CGFloat(min(entries.count, 8) * 24))
        }.padding(16).frame(width: 336)
    }
}

private struct AccountDayRow: View {
    let day: AccountTokenHistory.Day
    let maximum: Int64
    let widest: String
    let detailsWidth: CGFloat
    @State private var details = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 12) {
            Text(day.startDate).monospacedDigit().fixedSize()
            GeometryReader { proxy in
                let available = max(0, proxy.size.width)
                let fraction = Double(day.tokens) / Double(max(1, maximum))
                let bar = min(available, max(2, available * fraction))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    if day.tokens > 0 {
                        Capsule().fill(tokenTeal.opacity(contrast == .increased ? 1 : 0.88))
                            .frame(width: bar)
                    }
                }
            }.frame(height: 6).accessibilityHidden(true)
            if detailsWidth > 0 {
                Color.clear.frame(width: detailsWidth, height: 16)
                    .overlay(alignment: .leading) { readingButton }
            }
            // The two trailing columns have a common width across the list.
            // Equal readings must retain equal bar lengths when details appear.
            Text(widest).monospacedDigit().fixedSize().hidden().accessibilityHidden(true)
                .frame(minWidth: 72, alignment: .trailing)
                .overlay(alignment: .trailing) {
                    Text(day.value).monospacedDigit().fixedSize().textSelection(.enabled)
                        .accessibilityLabel((day.overflow ? "大于" : "") + day.tokens.formatted() + " tokens")
                }
        }.padding(.vertical, 6).font(.callout).accessibilityElement(children: .contain)
    }

    @ViewBuilder private var readingButton: some View {
        if !day.parts.isEmpty {
            Button {
                details = true
            } label: {
                HStack(spacing: 3) {
                    Text("\(day.parts.count) 条")
                    Image(systemName: "chevron.down").font(.caption2)
                }
            }
            .buttonStyle(.borderless).controlSize(.small).foregroundStyle(tokenTeal)
            .accessibilityLabel(day.startDate + "，查看 \(day.parts.count) 条原始读数")
            .popover(isPresented: $details) {
                AccountReadings(heading: day.startDate + " · \(day.parts.count) 条读数",
                                entries: day.parts.enumerated().map { ("第 \($0.offset + 1) 条", $0.element) })
            }
        }
    }
}

struct AccountTokenDays: View {
    @ObservedObject var store: TokenHistoryStore
    @State private var byUsage = false
    @State private var showingOther = false

    init(store: TokenHistoryStore, byUsage: Bool = false) {
        self.store = store
        _byUsage = State(initialValue: byUsage)
    }

    var body: some View {
        if let account = store.account {
            let days = account.dailyUsageBuckets ?? []
            let peak = account.peakReading
            let maximum = days.map(\.tokens).max() ?? 0
            let widest = (days.contains(where: \.overflow) ? ">" : "") + maximum.formatted()
            let parts = days.lazy.map { $0.parts.count }.max() ?? 0
            let detailsWidth: CGFloat = parts == 0 ? 0 : 40 + 8 * CGFloat(String(parts).count)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TokenStat(title: "账户累计", amount: account.summary.lifetimeTokens, detail: "Codex 账户")
                    TokenStat(title: peak.title, amount: peak.tokens, detail: peak.detail)
                }
                Divider()
                if days.isEmpty {
                    Text(account.dateLabel).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack {
                        Text("每日 token 用量").font(.headline)
                        Text("\(days.count) 天").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Picker("排序", selection: $byUsage) {
                            Text("日期最新").tag(false)
                            Text("用量最高").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 168).controlSize(.small)
                    }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(byUsage ? days.sorted(by: AccountTokenHistory.Day.higher) : days) { day in
                                AccountDayRow(day: day, maximum: maximum, widest: widest, detailsWidth: detailsWidth)
                            }
                        }.padding(.trailing, 5)
                    }.id(byUsage)
                }
                HStack(spacing: 10) {
                    if !days.isEmpty { Text(account.dateLabel) }
                    if !account.unknownDates.isEmpty {
                        Button("\(account.unknownDates.count) 条日期待核") {
                            showingOther = true
                        }
                        .buttonStyle(.borderless).foregroundStyle(tokenTeal)
                        .popover(isPresented: $showingOther) {
                            AccountReadings(heading: "日期待核", entries: account.unknownDates.map {
                                ($0.startDate.isEmpty ? "日期空缺" : $0.startDate, $0.tokens)
                            })
                        }
                    }
                    Spacer(minLength: 0)
                    if let date = store.accountDate {
                        Text("本机同步 " + ClockStamp.short(date)).monospacedDigit()
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
        } else if let error = store.accountProblem {
            ContentUnavailableView(error, systemImage: "arrow.clockwise.circle")
        } else {
            ProgressView("正在读取账户日报…").controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct QuotaCycleHistory: View {
    let history: LocalTokenHistory?
    let busy: Bool
    private func cycle(_ row: ObservedQuotaWeek, showAccount: Bool) -> some View {
        let start = dayText(dateOf(row.reset - 7 * 86400))
        let end = dayText(dateOf(row.reset))
        let last = dateOf(row.lastAt)
        let account = row.account.isEmpty ? "账户未标记" : "账户 " + String(row.account.prefix(6))
        let caption = "最后观测　" + dayText(last) + " " + clockText(last)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(start + " – " + end)
                Spacer()
                Text(pct(row.used / 100)).fontWeight(.semibold).monospacedDigit().foregroundStyle(tokenTeal)
            }
            Text(showAccount ? caption + "　" + account : caption).font(.caption).foregroundStyle(.secondary)
            Divider()
        }
    }

    var body: some View {
        let weeks = history?.weeks ?? []
        let multiple = Set(weeks.map(\.account)).count > 1
        VStack(alignment: .leading, spacing: 8) {
            Text("历周累计已用").font(.headline)
            Divider()
            if weeks.isEmpty { Text(busy ? "正在读取历周记录…" : "暂无历周记录").foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(weeks) { row in cycle(row, showAccount: multiple) }
                }
            }
        }
    }
}

extension DailyQuota {
    static func amount(_ lower: Double, _ upper: Double) -> String {
        func number(_ value: Double) -> String {
            value.formatted(.number.precision(.fractionLength(0...4)))
        }
        if upper > lower {
            // Round outwards so the displayed interval contains both bounds.
            let lo = (lower * 10000 + 1e-8).rounded(.down) / 10000
            let hi = (upper * 10000 - 1e-8).rounded(.up) / 10000
            return number(lo) + "–" + number(hi)
        }
        return lower > 0 && lower < 0.0001 ? "<0.0001" : number(lower)
    }

    static func interval(_ start: Date, _ end: Date, calendar: Calendar = .current) -> String {
        let zone = calendar.timeZone
        let shifted = zone.secondsFromGMT(for: start) != zone.secondsFromGMT(for: end)
        let precise = end.timeIntervalSince(start) < 60 ||
            (calendar.component(.minute, from: start) == 0 && calendar.component(.second, from: start) != 0)
        let f = LocalLabel.formatter((precise ? "HH:mm:ss" : "HH:mm") + (shifted ? " O" : ""))
        f.timeZone = zone
        return f.string(from: start) + "–" + f.string(from: end)
    }
}

struct QuotaChangePanel: View {
    let changes: [QuotaChange]
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { QuotaPalette(scheme: scheme).accent }
    private static let stamp = LocalLabel.formatter("M/d HH:mm:ss")

    private func row(_ value: QuotaChange.Reading, caption: String, recent: Bool) -> some View {
        let origin = value.fromGuard.map { $0 ? "后台" : "面板" } ?? "—"
        let usage = DailyQuota.amount(value.used, value.used) + "%"
        let time = Self.stamp.string(from: value.date)
        let reset = Self.stamp.string(from: value.reset)
        return GridRow {
            Text(caption).fontWeight(.medium)
            Text(time)
            Text(usage).fontWeight(.semibold).foregroundStyle(recent ? accent : .primary)
            Text(reset)
            Text(origin)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(caption)，\(origin)采样 \(time)，已用 \(usage)，重置 \(reset)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("读数对照").font(.headline)
                Spacer()
                Text(localZone).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(changes, id: \.minutes) { change in
                Divider()
                HStack {
                    Text(change.minutes == 10080 ? "周额度" : "5 小时额度").fontWeight(.semibold)
                    Text(change.kind.title).foregroundStyle(.secondary)
                }
                Grid(alignment: .leading, horizontalSpacing: 17, verticalSpacing: 9) {
                    GridRow {
                        Text("采样")
                        Text("采样时间")
                        Text("累计已用").gridColumnAlignment(.trailing)
                        Text("重置时间")
                        Text("来源")
                    }.foregroundStyle(.secondary)
                    row(change.before, caption: "前", recent: false)
                    row(change.after, caption: "后", recent: true)
                }.font(.callout).monospacedDigit()
            }
        }.padding(18).fixedSize().textSelection(.enabled)
    }
}

private struct WeekRefreshButton: View {
    @ObservedObject var model: Model
    let store: TokenHistoryStore
    @State private var showChanges = false

    var body: some View {
        if !model.changes.isEmpty {
            Button("读数对照") { showChanges = true }
                .popover(isPresented: $showChanges) { QuotaChangePanel(changes: model.changes) }
        }
        let retry = model.stale || model.status != .available || model.history.owner == nil
        Button(model.fetching ? "同步中…" : (retry ? "重试" : "刷新")) {
            model.refresh()
            if !retry { store.refresh() }
        }
        .disabled(model.fetching || model.applying)
    }
}

private struct DailyQuotaSummary: View {
    @ObservedObject var model: Model
    @Environment(\.colorScheme) private var scheme
    private var colors: QuotaPalette { QuotaPalette(scheme: scheme) }

    @ViewBuilder private func summary(_ result: DailyQuota) -> some View {
        switch result {
        case .usage(let lower, let upper, let start, let end, let basis):
            let title = basis == .day ? "今日已用" : (basis == .afterReset ? "重置后已观测" : "已观测")
            let amount = DailyQuota.amount(lower, upper)
            let span = DailyQuota.interval(start, end)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(.headline)
                Text(amount).font(.title.bold()).foregroundStyle(colors.accent)
                Text("个百分点")
                Spacer(minLength: 6)
                Text(upper > lower ? "截至 " + clockText(end) : span).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(title + " " + amount.replacingOccurrences(of: "–", with: " 至 ") + " 个百分点，" + span)
        case .awaitingWeek: Text("等待本周读数")
        case .empty: Text("今日暂无读数")
        case .first(let date): Text("首次读数 " + clockText(date) + " · 等待下一次采样")
        case .unknownOwner: Text("等待确认账户")
        case .unavailable: Text("等待有效的周额度读数")
        }
    }

    var body: some View {
        let result = model.history.dailyUsage(week: model.snapshot?.week, synced: model.updated,
                                              account: model.snapshot?.accountId, at: model.now)
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("今日周额度消耗").font(.headline)
                Spacer()
                if model.problem != nil && !model.fetching {
                    Text("同步失败").foregroundStyle(colors.marker)
                } else if model.status == .outdated, result == .empty, let date = model.updated {
                    Text("上次同步 " + syncStamp(date, at: model.now)).foregroundStyle(.secondary)
                }
                if let week = model.snapshot?.week, model.status == .available || model.status == .outdated,
                   result != .unknownOwner, result != .unavailable {
                    let used = DailyQuota.amount(week.usedPercent, week.usedPercent)
                    Text((model.stale ? "上次累计已用 " : "本周累计已用 ") + used + "%")
                        .foregroundStyle(.secondary)
                }
            }
            summary(result).frame(minHeight: 27, alignment: .leading)
        }
        .monospacedDigit().padding(13).frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 12))
    }
}
