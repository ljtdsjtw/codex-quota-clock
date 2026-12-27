import SwiftUI

struct ResetScope: Hashable {
    let owner: String
    let login: String?
    let count: Int64

    var label: String { "已存 \(count) 次重置" }

    func dates(_ inventory: ResetInventory, at now: Date) -> [ResetInventory.Dates]? {
        guard WeekHistory.key(inventory.accountId) == owner, inventory.count == count else { return nil }
        return inventory.available(at: now)
    }
}

extension Model {
    var resetScope: ResetScope? {
        guard let snapshot, let updated, updated <= now, !stale,
              let count = snapshot.rateLimitResetCredits?.availableCount,
              let owner = WeekHistory.key(snapshot.accountId) ?? snapshot.restoredOwner,
              owner.utf8.count == 64, owner.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        return ResetScope(owner:owner, login:snapshot.loginMark, count:count)
    }
}

struct SavedResetButton: View {
    let scope: ResetScope
    let refresh: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var presented = false

    var body: some View {
        if scope.count == 0 {
            Text(scope.label).font(.callout).foregroundStyle(.secondary)
        } else {
            Button { presented = true } label: {
                HStack(spacing: 3) {
                    Text(scope.label).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption2.bold()).accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
            .font(.callout.weight(.medium)).buttonStyle(.plain)
            .foregroundStyle(QuotaPalette(scheme:scheme).accent)
            .help("查看获得和到期时间")
            .accessibilityLabel(scope.label).accessibilityHint("查看获得和到期时间")
            .popover(isPresented:$presented) {
                ResetInspector(scope:scope) {
                    presented = false
                    refresh()
                }
            }
        }
    }
}

// A detail task exists only while its popover is open. Replacing the owning
// scope removes the old popover even if the new account has the same count.
@MainActor final class ResetLookup: ObservableObject {
    enum Phase: Equatable {
        case loading, changed, failed
        case loaded([ResetInventory.Dates], Date)
    }
    typealias Read = @Sendable (String?, ReadCancellation) throws -> ResetInventory
    @Published private(set) var phase = Phase.loading

    // SwiftUI may coalesce or suspend timeline redraws. Keep the deadline
    // in the popover task so expiry also clears the accessible rows.
    func discardAtExpiry() async {
        guard case let .loaded(dates, readAt) = phase else { return }
        let deadline = min(dates.first?.expires ?? .distantFuture, readAt.addingTimeInterval(300))
        while !Task.isCancelled {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                if phase == .loaded(dates, readAt) { phase = .changed }
                return
            }
            do { try await Task.sleep(for:.seconds(remaining)) }
            catch { return }
        }
    }

    func load(_ scope: ResetScope,
              read: @escaping Read = { try Reader.resetDetails(login:$0, cancellation:$1) }) async {
        guard scope.count > 0, !Task.isCancelled else { return }
        phase = .loading
        let cancel = ReadCancellation()
        do {
            let answer: ResetInventory = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos:.userInitiated).async {
                        continuation.resume(with:Result { try read(scope.login, cancel) })
                    }
                }
            } onCancel: { cancel.cancel() }
            guard !Task.isCancelled else { return }
            let now = Date()
            guard let dates = scope.dates(answer, at:now) else { phase = .changed; return }
            phase = .loaded(dates, now)
        } catch {
            if !Task.isCancelled { phase = .failed }
        }
    }
}

private struct ResetInspector: View {
    let scope: ResetScope
    let refresh: () -> Void
    @StateObject private var lookup = ResetLookup()
    @State private var attempt = 0

    var body: some View {
        ResetList(scope:scope, phase:lookup.phase, refresh:refresh, retry:{ attempt += 1 })
            .task(id:attempt) {
                await lookup.load(scope)
                await lookup.discardAtExpiry()
            }
    }
}

struct ResetList: View {
    let scope: ResetScope
    let phase: ResetLookup.Phase
    let refresh: () -> Void
    let retry: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var changed: some View {
        HStack {
            Text("请同步最新次数")
            Spacer()
            Button("刷新额度", action:refresh)
        }
    }
    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            HStack {
                Image(systemName:"clock.arrow.circlepath").foregroundStyle(QuotaPalette(scheme:scheme).accent)
                    .accessibilityHidden(true)
                Text("重置明细").font(.headline)
                Spacer()
                if case .loaded = phase { Text("共 " + String(scope.count) + " 次").font(.callout) }
            }
            switch phase {
            case .loading:
                HStack { ProgressView().controlSize(.small); Text("正在读取时间…") }
            case .changed: changed
            case .failed:
                HStack {
                    Text("明细读取失败")
                    Spacer()
                    Button("重试", action:retry)
                }
            case let .loaded(dates, _):
                if dates.isEmpty {
                    Text("暂无时间明细").foregroundStyle(.secondary)
                } else {
                    ResetDateTable(dates:dates, count:scope.count)
                }
            }
        }.padding(16).frame(width:344, alignment:.leading)
    }
}

struct ResetDateTable: View {
    let dates: [ResetInventory.Dates]
    let count: Int64
    @Environment(\.colorScheme) private var scheme
    private var colors: QuotaPalette { QuotaPalette(scheme:scheme) }

    private func stamp(_ date: Date) -> String {
        date.formatted(.verbatim("\(year:.defaultDigits)/\(month:.twoDigits)/\(day:.twoDigits) \(hour:.twoDigits(clock:.twentyFourHour, hourCycle:.zeroBased)):\(minute:.twoDigits)",
                                 locale:Locale(identifier:"zh_CN"), timeZone:.autoupdatingCurrent,
                                 calendar:Calendar(identifier:.gregorian)))
    }

    @ViewBuilder private var rows: some View {
        VStack(spacing:0) {
            ForEach(dates.indices, id:\.self) { i in
                let row = dates[i]
                let acquired = stamp(row.granted)
                let expiry = row.expires.map(stamp) ?? "长期有效"
                if i > 0 { Divider() }
                HStack(spacing:0) {
                    Text(acquired).frame(maxWidth:.infinity, alignment:.leading)
                    Text(expiry).fontWeight(.medium)
                        .foregroundStyle(i == 0 && dates.count == count && row.expires != nil ? colors.accent : .primary)
                        .frame(maxWidth:.infinity, alignment:.trailing)
                }
                .padding(.vertical,8)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("获得时间 " + acquired + (row.expires == nil ? "，长期有效" : "，到期时间 " + expiry))
            }
        }.font(.callout).monospacedDigit()
    }
    var body: some View {
        VStack(alignment:.leading, spacing:0) {
            HStack {
                Text("获得时间")
                Spacer()
                Text("到期时间")
            }.font(.callout).foregroundStyle(.secondary).padding(.bottom,6).accessibilityHidden(true)
            Divider()
            if dates.count > 6 {
                ScrollView { rows.padding(.trailing,12) }.frame(height:198)
            } else { rows }
            if dates.count < count {
                Text("已返回 \(dates.count) 条时间明细").font(.callout).foregroundStyle(.secondary).padding(.top,4)
            }
        }
    }
}
