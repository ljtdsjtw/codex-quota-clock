import Foundation
import WidgetKit

struct GuardSettings: Codable, Equatable {
    var enabled = false
    var threshold = 8
    var interval = 30

    static let intervals = [30, 60, 120, 300]
}

enum SettingsFailure: LocalizedError, Equatable {
    case conflict
    case unavailable(String)

    init(_ error: Error) {
        self = (error as? Self) ?? .unavailable(error.localizedDescription)
    }

    var errorDescription: String? {
        switch self {
        case .conflict: return "设置已变化，保存失败"
        case .unavailable(let detail): return "保存失败 · " + detail
        }
    }
}

struct GuardReport: Decodable {
    let phase: String?
    let checked_at: TimeInterval?
    let error: String?
    let display_error: String?
    let last_error_at: TimeInterval?
}

// The guard writes the widget cache before its report. A notification can therefore
// arrive together with a previous failure. Only finish a retry on a new result.
struct BackgroundSync {
    var requested: Date?
    var failure: String?
    var priorError: TimeInterval?
    private(set) var latestSync: Date?

    mutating func receive(report: GuardReport?, synced: Date?, at now: Date) {
        if let synced, synced != latestSync {
            latestSync = synced
            failure = nil
        }
        let errorTime = report?.last_error_at ?? 0
        let failed = report?.error != nil && errorTime >= (synced?.timeIntervalSince1970 ?? 0)
        if let requested {
            if let synced, synced >= requested {
                failure = nil
            } else if failed && errorTime != priorError &&
                        (errorTime >= requested.timeIntervalSince1970 ||
                         errorTime == floor(requested.timeIntervalSince1970)) {
                failure = report?.error
            } else if now.timeIntervalSince(requested) >= 40 {
                failure = "后台刷新超时，请重试。"
            } else { return }
            self.requested = nil
        } else if failed {
            failure = report?.error
        }
    }
}

enum Protection {
    #if LOCAL_BUILD
    static let title = "刷新频率"
    static let symbol = "timer"
    // This edition has its own preferences. Never inspect or signal a
    // LaunchAgent belonging to a separately installed full edition.
    static func settings() -> GuardSettings? {
        let seconds = UserDefaults.standard.integer(forKey: "pollInterval")
        return GuardSettings(interval: GuardSettings.intervals.contains(seconds) ? seconds : 30)
    }

    static func readSettings() -> GuardSettings? { settings() }

    static func apply(_ settings: GuardSettings, expected: GuardSettings) throws {
        guard Self.settings() == expected else { throw SettingsFailure.conflict }
        guard !settings.enabled, GuardSettings.intervals.contains(settings.interval) else {
            throw QuotaError("请选择刷新频率")
        }
        UserDefaults.standard.set(settings.interval, forKey: "pollInterval")
    }
    static func report() -> GuardReport? { nil }
    static func isLoaded() -> Bool { false }
    static func requestSample() throws { throw QuotaError("后台未运行") }
    #else
    static let title = "保护与刷新"
    static let symbol = "shield"
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/CodexQuotaGuard")
    static let target = "gui/\(getuid())/local.codex-weekly-quota-guard"

    static func settings() -> GuardSettings? { try? readSettings() }

    static func readSettings() throws -> GuardSettings? {
        #if OFFLINE_PREVIEW
        return nil
        #else
        do {
            let data = try Data(contentsOf: root.appendingPathComponent("settings.json"))
            let settings = try JSONDecoder().decode(GuardSettings.self, from: data)
            guard (1...100).contains(settings.threshold), GuardSettings.intervals.contains(settings.interval)
            else { throw QuotaError("保护设置无法读取") }
            return settings
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch { throw QuotaError("保护设置无法读取") }
        #endif
    }

    static func report() -> GuardReport? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("state.json")) else { return nil }
        return try? JSONDecoder().decode(GuardReport.self, from: data)
    }

    static func isLoaded() throws -> Bool {
        try ServiceCommand.loaded(ServiceCommand.status("/bin/launchctl", ["print", target], timeout: 2))
    }

    static func apply(_ settings: GuardSettings, expected: GuardSettings) throws {
        guard let script = Bundle.main.url(forResource: "quota_guard", withExtension: "py"),
              let executable = Bundle.main.executableURL else { throw QuotaError("安装包缺少额度保护组件") }
        let expectedPolicy = [expected.enabled ? "on" : "off", String(expected.threshold),
                              String(expected.interval)].joined(separator: ",")
        let status = try ServiceCommand.status("/usr/bin/python3", ["-I", "-B", script.path, "configure",
            "--enabled", settings.enabled ? "on" : "off", "--threshold", String(settings.threshold),
            "--interval", String(settings.interval), "--if-config", expectedPolicy,
            "--sampler", executable.path], timeout: 35)
        try ServiceCommand.checkSave(status)
        guard try isLoaded() == settings.enabled else { throw QuotaError("后台服务状态尚未就绪") }
    }

    static func requestSample() throws {
        guard try ServiceCommand.status("/bin/launchctl", ["kill", "SIGUSR1", target], timeout: 2) == 0
        else { throw QuotaError("无法通知后台刷新") }
    }
    #endif
}

extension WeekHistory {
    // A suffix includes the last point of the base. A second poll within
    // that minute can then replace it without rewriting the whole week.
    func stage(after previous: WidgetData?, previousCount: Int) throws -> HistoryPatch? {
        guard owner != nil, let last = points.last else { return nil }
        if points.count > 1, previousCount > 0, var patch = previous?.historyPatch {
            if patch.baseCount > 0, patch.baseCount <= previousCount, patch.baseCount <= points.count,
               points.count - patch.baseCount < HistoryPatch.limit {
                patch.suffix = Array(points[(patch.baseCount - 1)...])
                return patch
            }
        }

        // Alternate destinations so interruption between these two atomic
        // writes leaves the last published checkpoint fully readable.
        let next = previous?.week != nil && previous?.historyPatch?.alternate != true
        let patch = HistoryPatch(alternate: next, baseCount: points.count, head: last)
        try JSONEncoder().encode(self).write(to: WidgetData.sharedFile(patch.file), options: .atomic)
        return patch
    }

    mutating func apply(_ patch: HistoryPatch, to sample: WidgetData) -> Bool {
        guard patch.baseCount > 0, patch.baseCount == points.count, patch.head == points.last,
              patch.suffix.count <= HistoryPatch.limit, owner != nil, owner == sample.owner,
              let baseReset = reset, let newReset = sample.week?.resetsAt else { return false }
        guard let first = patch.suffix.first else { return matches(sample) }
        let anchor = anchorReset ?? baseReset
        guard abs(anchor - newReset) < 300, first.date >= patch.head.date,
              floor(first.date.timeIntervalSince1970 / 60) == floor(patch.head.date.timeIntervalSince1970 / 60),
              first.fraction >= patch.head.fraction, (0...1).contains(first.fraction) else { return false }
        var previous = first
        for point in patch.suffix.dropFirst() {
            guard point.date > previous.date, (previous.fraction...1).contains(point.fraction) else { return false }
            previous = point
        }
        points.removeLast()
        points.append(contentsOf: patch.suffix)
        reset = newReset
        anchorReset = anchor
        return matches(sample)
    }

    func matches(_ sample: WidgetData?) -> Bool {
        guard let sample, let last = points.last, let week = sample.week,
              week.windowDurationMins == 10080, let reset, week.resetsAt == reset,
              sample.synced == last.date, week.usedPercent / 100 == last.fraction,
              let owner, !owner.isEmpty else { return false }
        // Older caches lack an account tag. They still have to agree on all
        // three parts of the sample. Every new tagged sample requires its owner.
        return sample.owner == nil || owner == sample.owner
    }
}

// A reader and its writer live on the same serial queue. A second process
// (the login service) can publish between requests, so validate the head under
// the file lock before reusing the last decoded week.
final class QuotaArchive {
    static let notification = Notification.Name("CodexQuotaClockSampleReady")
    private var lastWeek = WeekHistory()

    struct Publication {
        var history = WeekHistory()
        var changes = [QuotaChange]()
        var problem: String?
        var superseded = false
    }

    static func restoredHistory(_ sample: WidgetData) -> WeekHistory {
        guard sample.week != nil else { return WeekHistory() }
        var history = WeekHistory.load(sample.historyPatch?.file ?? "history.json")
        if let patch = sample.historyPatch, !history.apply(patch, to: sample) { return WeekHistory() }
        return history.matches(sample) ? history : WeekHistory()
    }

    private static func withLock(_ body: () throws -> Void) throws {
        let path = try WidgetData.sharedFile("sample.lock").path
        let fd = open(path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw QuotaError("无法打开用量缓存。") }
        defer { close(fd) }
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard (errno == EWOULDBLOCK || errno == EINTR),
                  ProcessInfo.processInfo.systemUptime < deadline else { throw QuotaError("用量缓存正忙。") }
            usleep(20_000)
        }
        try body()
    }

    func publish(_ snapshot: Snapshot, at date: Date, fromGuard: Bool,
                 stillCurrent: () -> Bool = { true }) -> Publication {
        var result = Publication()
        let interval = Protection.settings()?.interval ?? 30
        var redraw = false
        do {
            try Self.withLock {
                let previous = WidgetData.load()
                guard stillCurrent(), !(previous.map { $0.synced >= date && $0.synced <= Date() } ?? false) else {
                    result.superseded = true
                    return
                }
                var patch: HistoryPatch?
                if let week = snapshot.week {
                    if previous?.planType != snapshot.codexLimit.planType {
                        lastWeek = WeekHistory()
                    } else if !lastWeek.matches(previous) {
                        lastWeek = previous.map(Self.restoredHistory) ?? WeekHistory()
                    }
                    let priorCount = lastWeek.points.count
                    lastWeek.append(week: week, account: snapshot.accountId, at: date)
                    do { patch = try lastWeek.stage(after: previous, previousCount: priorCount) }
                    catch { result.problem = "用量历史未保存" }
                    result.history = lastWeek
                } else {
                    lastWeek = WeekHistory()
                }
                let monthly = (UserDefaults.standard.object(forKey: "monthlyCNY") as? Double) ?? Cost.defaultMonthly
                var data = WidgetData(week: snapshot.week, synced: date, monthly: monthly,
                                      planType: snapshot.codexLimit.planType,
                                      otherWindow: snapshot.windows.first { $0.windowDurationMins != 10080 },
                                      fromGuard: fromGuard, sampleInterval: interval,
                                      owner: lastWeek.owner ?? WeekHistory.key(snapshot.accountId))
                data.historyPatch = patch
                data.loginMark = snapshot.loginMark
                if data.owner != nil, snapshot.rateLimitResetCredits?.availableCount != nil {
                    data.savedResets = snapshot.rateLimitResetCredits
                }
                result.changes = QuotaChange.record(previous: previous, current: data)
                if !result.changes.isEmpty { data.changes = result.changes }
                try data.save()
                redraw = previous?.week != data.week || previous?.planType != data.planType ||
                    previous?.owner != data.owner || previous?.monthly != monthly ||
                    previous?.sampleInterval != data.sampleInterval ||
                    floor((previous?.synced.timeIntervalSince1970 ?? 0) / 300) != floor(date.timeIntervalSince1970 / 300)
            }
            #if !OFFLINE_PREVIEW && !LOCAL_BUILD
            if redraw { WidgetCenter.shared.reloadTimelines(ofKind: widgetKind) }
            if fromGuard && !result.superseded {
                DistributedNotificationCenter.default().postNotificationName(Self.notification, object: Bundle.main.bundleIdentifier,
                                                                            userInfo: nil, deliverImmediately: true)
            }
            #endif
        } catch { result.problem = "用量缓存未更新" }
        return result
    }

    static func updateMonthly(_ monthly: Double) throws {
        try withLock {
            guard var data = WidgetData.load(), data.monthly != monthly else { return }
            data.monthly = monthly
            try data.save()
        }
        #if !OFFLINE_PREVIEW && !LOCAL_BUILD
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        #endif
    }
}

enum QuotaFeed {
    private struct Success: Encodable {
        let result: Snapshot
        let checkedAt: TimeInterval
        let displayError: String?
    }

    // Headless entry point for the LaunchAgent, also usable when the UI is closed.
    // Each reply is a fresh server read. Only the local pipe contains the account ID.
    static func run() {
        let reader = Reader()
        let archive = QuotaArchive()
        while let line = readLine() {
            guard line == "sample" else { return }
            let data: Data
            do {
                let snapshot = try reader.read()
                let date = Date()
                let error = archive.publish(snapshot, at: date, fromGuard: true).problem
                data = try JSONEncoder().encode(Success(result: snapshot, checkedAt: date.timeIntervalSince1970,
                                                        displayError: error))
            } catch {
                guard let failure = try? JSONEncoder().encode(["error": error.localizedDescription]) else { return }
                data = failure
            }
            do { try FileHandle.standardOutput.write(contentsOf: data + [10]) }
            catch { return }
        }
    }
}
