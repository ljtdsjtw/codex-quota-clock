import AppKit
import UniformTypeIdentifiers
import SwiftUI

/// No item from the local index or the subscription ledger is serialized.
struct ReadingCSV {
    let data: Data
    let rows: Int
    let gaps: Int
    enum Failure: Error, Equatable { case expired, changed, timeCollision }

    static func validate(_ selection: ReadingRange, current: WeekRange?, now: Date) throws {
        guard now < selection.series.scope.reset else { throw Failure.expired }
        guard let current, let range = selection.rebased(on: current),
              current.readings[current.last].date <= now,
              current.readings[range.from...range.until].elementsEqual(
                selection.series.readings[selection.from...selection.until])
        else { throw Failure.changed }
    }

    // Whole service percentages round-trip exactly even when e.g. 7/100 * 100
    // would produce 7.000000000000001. Never turn a positive balance into 0.
    static func percent(_ fraction: Double) -> String {
        let raw = fraction * 100
        let integer = raw.rounded()
        if integer / 100 == fraction { return String(Int(integer)) }
        var scale = 10.0
        for _ in 1...12 {
            let compact = (raw * scale).rounded() / scale
            if compact / 100 == fraction { return String(compact) }
            scale *= 10
        }
        return String(raw)
    }

    init(_ selection: ReadingRange) throws {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var csv = "observed_at_utc,weekly_used_percent,gap_before\r\n"
        var previous = ""
        rows = selection.until - selection.from + 1
        gaps = selection.gapCount
        csv.reserveCapacity(rows * 36)
        for i in selection.from...selection.until {
            let point = selection.series.readings[i]
            let time = format.format(point.date)
            guard time > previous else { throw Failure.timeCollision }
            previous = time
            let gap = i == selection.from ? "" : String(selection.series.gapCount(i - 1, i))
            csv += "\(time),\(Self.percent(point.fraction)),\(gap)\r\n"
        }
        data = Data(csv.utf8)
    }
}

extension Model {
    // This reads the same account-tagged data that backs the visible chart.
    // Restored widget samples intentionally have no raw account id.
    func exportableWeek(at date: Date) -> WeekRange? {
        guard let snapshot, let week = snapshot.week, let reset = week.resetsAt,
              reset == history.reset, let last = history.points.last, last.date == updated,
              last.fraction == week.usedPercent / 100, let owner = history.owner,
              snapshot.accountId == nil || WeekHistory.key(snapshot.accountId) == owner else { return nil }
        let status = WeekStatus(week: week, synced: updated, at: date)
        guard status == .available || status == .outdated else { return nil }
        return WeekRange(owner: owner, reset: Date(timeIntervalSince1970: reset), points: history.points)
    }
}

struct ReadingDestination {
    var choose: @MainActor (ReadingCSV) async -> URL? = { file in
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.allowsOtherFileTypes = false
        panel.nameFieldStringValue = "weekly-readings.csv"
        panel.title = "导出周额度读数"
        panel.message = "\(file.rows) 条读数 · UTC 时间 · 周已用百分比" +
            (file.gaps == 0 ? "" : " · \(file.gaps) 段采样空档")
        let response: NSApplication.ModalResponse
        if let parent = NSApp.mainWindow, parent.attachedSheet == nil {
            response = await panel.beginSheetModal(for: parent)
        } else {
            response = await panel.begin()
        }
        return response == .OK ? panel.url : nil
    }
    var write: (Data, URL) throws -> Void = { data, url in
        guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        try data.write(to: url, options: .atomic)
    }
    var stamp: () -> AuthStamp? = AuthStamp.current
    var now: () -> Date = Date.init
    var verifyAccount: (() throws -> Snapshot)? = nil
}

// Keep the transaction alive if a sheet dismisses the chart popover.
final class ReadingExport: ObservableObject {
    enum Stage: Equatable {
        case ready, busy, saved(Int), changed, expired, collision, writeFailed, unverified
        var label: String? {
            switch self {
            case .ready: return nil
            case .busy: return "正在导出…"
            case let .saved(n): return "已保存 \(n) 条读数"
            case .changed: return "读数已更新，请重新选择"
            case .expired: return "本周已重置"
            case .collision: return "两次采样在同一毫秒"
            case .writeFailed: return "保存失败，请换个位置"
            case .unverified: return "登录待核对，刷新后导出"
            }
        }
    }

    @Published private(set) var stage: Stage = .ready
    private(set) var scope: WeekRange.Scope?
    private let current: @MainActor (Date) -> WeekRange?
    private let destination: ReadingDestination
    private let loginMark: @MainActor () -> String?
    private var cleanup: Task<Void, Never>?

    init(destination: ReadingDestination = ReadingDestination(),
         loginMark: @escaping @MainActor () -> String?,
         current: @escaping @MainActor (Date) -> WeekRange?) {
        self.loginMark = loginMark
        self.current = current
        self.destination = destination
    }

    @MainActor
    var offersLiveCheck: Bool { loginMark() == nil && destination.verifyAccount != nil }

    @MainActor
    func begin(_ selection: ReadingRange, checkLive: Bool = false) {
        guard stage != .busy else { return }
        cleanup?.cancel()
        scope = selection.series.scope
        stage = .busy
        Task { @MainActor in
            stage = await perform(selection, checkLive:checkLive)
            if stage == .ready { return }
            cleanup = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(7))
                if !Task.isCancelled { self?.stage = .ready }
            }
        }
    }

    @MainActor
    private func perform(_ selection: ReadingRange, checkLive: Bool) async -> Stage {
        let io = destination
        do {
            let start = io.now()
            try ReadingCSV.validate(selection, current: current(start), now: start)
            // Include the interval from sampling to opening the save sheet.
            // Checking only the two file stamps around the sheet misses switches
            // that happened before the user clicked Export.
            let expected = loginMark()
            guard expected != nil || (checkLive && io.verifyAccount != nil) else { return .unverified }
            let original = await Task.detached(priority:.userInitiated) { io.stamp() }.value
            guard original?.mark == expected else { return .unverified }
            let file = try await Task.detached(priority:.userInitiated) { try ReadingCSV(selection) }.value
            let prepared = io.now()
            try ReadingCSV.validate(selection, current:current(prepared), now:prepared)
            guard loginMark() == expected else { return .unverified }
            guard let url = await io.choose(file) else { return .ready }
            guard loginMark() == expected else { return .unverified }
            let end = io.now()
            try ReadingCSV.validate(selection, current: current(end), now: end)
            if expected == nil {
                // A keyring-only login has no comparable file stamp. Only the
                // explicit verification action can request an uncached reading.
                // A cancelled sheet should not start a CLI or touch the network.
                guard checkLive, let verify = io.verifyAccount else { return .unverified }
                let live = await Task.detached(priority:.userInitiated) { try? verify() }.value
                let verified = io.now()
                try ReadingCSV.validate(selection, current:current(verified), now:verified)
                guard loginMark() == nil, let live, live.loginMark == nil,
                      WeekHistory.key(live.accountId) == selection.series.scope.owner,
                      let window = live.week, window.resetsAt == selection.series.scope.reset.timeIntervalSince1970,
                      let pace = window.progress(at:verified),
                      pace.used >= selection.series.readings[selection.until].fraction else { return .unverified }
            }
            return try await Task.detached(priority: .userInitiated) {
                guard io.stamp() == original else { throw ReadingCSV.Failure.changed }
                guard io.now() < selection.series.scope.reset else { throw ReadingCSV.Failure.expired }
                try io.write(file.data, url)
                return Stage.saved(file.rows)
            }.value
        } catch ReadingCSV.Failure.expired { return .expired }
        catch ReadingCSV.Failure.timeCollision { return .collision }
        catch ReadingCSV.Failure.changed { return .changed }
        catch { return .writeFailed }
    }
}

struct ReadingExportButton: View {
    @ObservedObject var exporter: ReadingExport
    let range: ReadingRange
    var body: some View {
        HStack {
            Text("已选 \(range.until - range.from + 1) 条读数").foregroundStyle(.secondary)
            Spacer()
            let live = exporter.offersLiveCheck
            Button(live ? "核对并导出 CSV…" : "导出 CSV…") { exporter.begin(range,checkLive:live) }
                .disabled(exporter.stage == .busy)
                .help(live ? "选择保存位置后，通过 Codex 查询当前账户和周额度" : "保存 UTC 采样时间、周已用百分比和空档标记")
                .accessibilityLabel(live ? "查询当前账户和周额度后导出 CSV" : "导出所选周额度读数为 CSV")
        }.controlSize(.small)
    }
}

struct ReadingExportReceipt: View {
    @ObservedObject var exporter: ReadingExport
    let scope: WeekRange.Scope
    var body: some View {
        if exporter.scope == scope, let text = exporter.stage.label {
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }
}
