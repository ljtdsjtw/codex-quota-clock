import Foundation
import Combine
import Darwin

struct AccountTokenHistory: Decodable {
    struct Day: Decodable, Identifiable {
        let startDate: String
        let tokens: Int64
        var parts: [Int64] = []
        var overflow = false
        var id: String { startDate }
        enum CodingKeys: String, CodingKey { case startDate, tokens }

        // The service supplies calendar labels, not local midnight timestamps.
        // A time-zone change must not move a daily bucket to another day.
        static func valid(_ label: String) -> Bool {
            guard label.utf8.count == 10 else { return false }
            let bytes = Array(label.utf8)
            guard bytes[4] == 45, bytes[7] == 45 else { return false }
            func number(_ range: Range<Int>) -> Int? {
                var result = 0
                for i in range {
                    guard (48...57).contains(bytes[i]) else { return nil }
                    result = result * 10 + Int(bytes[i] - 48)
                }
                return result
            }
            guard let year = number(0..<4), year > 0, let month = number(5..<7), (1...12).contains(month),
                  let day = number(8..<10) else { return false }
            let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
            let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            return (1...lengths[month - 1]).contains(day)
        }

        var value: String { (overflow ? ">" : "") + tokens.formatted() }
        static func higher(_ left: Self, _ right: Self) -> Bool {
            if left.overflow != right.overflow { return left.overflow }
            return left.tokens == right.tokens ? left.startDate > right.startDate : left.tokens > right.tokens
        }
    }
    struct Summary: Decodable { let lifetimeTokens: Int64?; let peakDailyTokens: Int64? }
    let dailyUsageBuckets: [Day]?
    let summary: Summary
    var unknownDates: [Day] = []
    enum CodingKeys: String, CodingKey { case dailyUsageBuckets, summary }

    func validated() throws -> Self {
        guard (summary.lifetimeTokens ?? 0) >= 0, (summary.peakDailyTokens ?? 0) >= 0
        else { throw QuotaError("账户日报读数无效") }
        guard let rows = dailyUsageBuckets else { return self }
        var readings = [String: [Int64]]()
        var other = unknownDates
        for row in rows {
            guard row.tokens >= 0 else { throw QuotaError("账户日报读数无效") }
            guard Day.valid(row.startDate) else {
                other.append(row)
                continue
            }
            if row.parts.isEmpty { readings[row.startDate, default: []].append(row.tokens) }
            else { readings[row.startDate, default: []].append(contentsOf: row.parts) }
        }
        // The upstream activity chart sums same-day buckets. Keep all the
        // component values and make a saturated total identifiable in the UI.
        let days = readings.map { date, parts in
            var amount: Int64 = 0
            for part in parts {
                let (next, overflow) = amount.addingReportingOverflow(part)
                if overflow { return Day(startDate: date, tokens: .max, parts: parts, overflow: true) }
                amount = next
            }
            return Day(startDate: date, tokens: amount, parts: parts.count > 1 ? parts : [])
        }.sorted { $0.startDate > $1.startDate }
        return Self(dailyUsageBuckets: days, summary: summary, unknownDates: other)
    }

    var dateLabel: String {
        guard let rows = dailyUsageBuckets else { return "未提供日报" }
        guard let last = rows.first else { return unknownDates.isEmpty ? "暂无日报" : "日期待核" }
        return (unknownDates.isEmpty ? "最新日报 " : "最近可读日期 ") + last.startDate
    }

    var peakReading: (title: String, tokens: Int64?, detail: String) {
        let days = dailyUsageBuckets ?? []
        let listed = days.map(\.tokens).max()
        let reported = summary.peakDailyTokens
        let title = reported == nil ? "列表最高值" : "账户日峰值"
        let amount = reported ?? listed
        guard unknownDates.isEmpty, !days.contains(where: \.overflow) else {
            return (title, reported, "")
        }
        guard let amount, amount > 0, listed == amount else { return (title, amount, "") }
        let top = days.filter { $0.tokens == amount }
        return (title, amount, top.count > 1 ? "\(top.count) 天并列" : top[0].startDate)
    }
}

struct CachedInput: Decodable, Equatable {
    let input: Int64
    let cached: Int64
    var uncached: Int64 { input - cached }
    var fraction: Double? { input > 0 ? Double(cached) / Double(input) : nil }

    var percentage: String {
        guard let fraction else { return "—" }
        if cached == 0 { return "0%" }
        if cached == input { return "100%" }
        let tenths = Int((fraction * 1000).rounded())
        if tenths == 0 { return "<0.1%" }
        if tenths == 1000 { return ">99.9%" }
        return tenths.isMultiple(of: 10) ? "\(tenths / 10)%" : "\(tenths / 10).\(tenths % 10)%"
    }

    func checked(against tokens: Int64) -> Self? {
        tokens > 0 && cached >= 0 && cached <= input && input <= tokens ? self : nil
    }
}

struct ChatInputCache: Decodable {
    let total, turn, latest: CachedInput?
}

struct ChatTokenUsage: Decodable, Identifiable {
    private let inputCache: ChatInputCache?
    var chatInput: CachedInput? { inputCache?.total?.checked(against: total) }
    var turnInput: CachedInput? { turnAt > 0 ? inputCache?.turn?.checked(against: turnTokens) : nil }
    var requestInput: CachedInput? { latestAt > 0 ? inputCache?.latest?.checked(against: latest) : nil }

    let id: String
    let account: String
    let total, latest, turnTokens: Int64
    let latestAt, turnAt: Int
    let size, mtime: Int64
    fileprivate var ctime: Int64?
    let hours, minutes: [Int: Int64]
    let weeks: [String: [Double]]
}

private struct TokenSourceStamp {
    let path: String
    let size: Int64?
    let modified: Int64
    var statusTime: Int64?

    var changed: Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return errno != ENOENT || modified != -1 }
        func nanoseconds(_ value: timespec) -> Int64? {
            let (seconds, overflow) = Int64(value.tv_sec).multipliedReportingOverflow(by: 1_000_000_000)
            if overflow { return nil }
            let (time, sumOverflow) = seconds.addingReportingOverflow(Int64(value.tv_nsec))
            return sumOverflow ? nil : time
        }
        let nanos = nanoseconds(info.st_mtimespec)
        let changedAt = nanoseconds(info.st_ctimespec)
        return (size == nil && modified == -1) || nanos != modified || size.map { $0 != info.st_size } == true
            || statusTime.map { $0 != changedAt } == true
    }
}

struct ObservedQuotaWeek: Identifiable {
    let account: String
    var reset: Int
    var lastAt: Int
    var used: Double
    var id: String { "\(account)-\(reset)" }
}

struct LocalTokenHistory {
    let chats: [ChatTokenUsage]
    let names: [String: String]
    let hours: [Int: Int64]
    let minutes: [Int: Int64]
    let weeks: [ObservedQuotaWeek]
    let issues: [String]
    let retrySuggested: Bool
    private let sources: [TokenSourceStamp]
    private let recentSources: [TokenSourceStamp]
    private let chatSources: [String: TokenSourceStamp]
    private let catalogue: [String: TokenSourceStamp]?
    private let home: String
    private let zone = TimeZone.autoupdatingCurrent.identifier
    var reusable: Bool { catalogue != nil && issues.isEmpty }

    private var catalogueChanged: Bool {
        guard let catalogue else { return false }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: home) else { return true }
        let tracked = names.filter { name in
            name == "session_index.jsonl" || (name.hasPrefix("state_") &&
                (name.hasSuffix(".sqlite") || name.hasSuffix(".sqlite-wal") || name.hasSuffix(".sqlite-journal")))
        }
        return Set(tracked) != Set(catalogue.keys) || catalogue.values.contains { $0.changed }
    }

    func sourcesChanged(selected: String?, checkAll: Bool) -> Bool {
        if zone != TimeZone.autoupdatingCurrent.identifier || (checkAll && catalogueChanged) { return true }
        if let selected, chatSources[selected]?.changed == true { return true }
        return (checkAll ? sources : recentSources).contains { $0.changed }
    }

    init(data: Data) throws {
        struct Index: Decodable {
            let files: [String: ChatTokenUsage]
            let chosen, names: [String: String]
            let home: String
            let directories: [String: Int64]
            let catalogue: [String: [Int64]]?
            let issues: [String]
            let retry: Bool?
        }
        let index = try JSONDecoder().decode(Index.self, from: data)
        retrySuggested = index.retry == true && !index.issues.isEmpty
        home = index.home
        let root = URL(fileURLWithPath: index.home)
        if let records = index.catalogue,
           records.allSatisfy({ !$0.key.contains("/") && $0.value.count == 3 }),
           index.directories["sessions"] != nil, index.directories["archived_sessions"] != nil {
            catalogue = Dictionary(uniqueKeysWithValues: records.map { path, info in
                (path, TokenSourceStamp(path: root.appendingPathComponent(path).path, size: info[0],
                                        modified: info[1], statusTime: info[2]))
            })
        } else { catalogue = nil }
        let fileStamps = Dictionary(uniqueKeysWithValues: index.files.map { path, file in
            (path, TokenSourceStamp(path: root.appendingPathComponent(path).path, size: file.size,
                                    modified: file.mtime, statusTime: file.ctime))
        })
        let dirs = index.directories.map { path, modified in
            TokenSourceStamp(path: root.appendingPathComponent(path).path, size: nil, modified: modified)
        }
        sources = Array(fileStamps.values) + dirs
        chatSources = index.chosen.compactMapValues { fileStamps[$0] }
        let writableLogs = fileStamps.values.filter { $0.path.hasSuffix(".jsonl") }.sorted { $0.modified > $1.modified }
        recentSources = Array(writableLogs.prefix(12)) + Array(dirs.sorted { $0.modified > $1.modified }.prefix(4))
        names = index.names
        // Verify the producer's conservation invariant before arithmetic on
        // untrusted bucket counts. Keep valid conversations if one is damaged.
        let seconds = 0...253_402_300_799
        func reconciles(_ values: [Int: Int64], _ total: Int64) -> Bool {
            var left = total
            for (stamp, amount) in values {
                guard seconds.contains(stamp), stamp % 60 == 0, amount >= 0, amount <= left else { return false }
                left -= amount
            }
            return left == 0
        }
        var problems = Set(index.issues)
        var records: [ChatTokenUsage] = []
        records.reserveCapacity(index.chosen.count)
        var sum: Int64 = 0
        for (id, key) in index.chosen {
            guard !id.isEmpty, let row = index.files[key], id == row.id,
                  row.total >= 0, (0...row.total).contains(row.latest), (0...row.total).contains(row.turnTokens),
                  seconds.contains(row.latestAt), seconds.contains(row.turnAt),
                  reconciles(row.hours, row.total), reconciles(row.minutes, row.total) else {
                problems.insert("部分对话的用量记录不完整")
                continue
            }
            guard row.total <= Int64.max - sum else { throw QuotaError("本机用量超出可显示范围") }
            sum += row.total
            records.append(row)
        }
        chats = records.filter { $0.total > 0 || $0.turnAt > 0 }.sorted {
            let a = max($0.latestAt, $0.turnAt), b = max($1.latestAt, $1.turnAt)
            return a == b ? $0.id < $1.id : a > b
        }
        var hourly: [Int: Int64] = [:]
        var byMinute: [Int: Int64] = [:]
        var cycles: [String: [Int: ObservedQuotaWeek]] = [:]
        for chat in records {
            for (hour, amount) in chat.hours { hourly[hour, default: 0] += amount }
            for (minute, amount) in chat.minutes { byMinute[minute, default: 0] += amount }
            for (key, reading) in chat.weeks {
                guard let reset = Int(key), seconds.contains(reset), reading.count == 2,
                      let stamp = Int(exactly: reading[0]), seconds.contains(stamp), stamp < reset,
                      reset - stamp <= 604800 + 300, (0...100).contains(reading[1]) else {
                    problems.insert("部分周额度读数无效")
                    continue
                }
                if let prior = cycles[chat.account]?[reset] {
                    if stamp < prior.lastAt { continue }
                    // Whole seconds may tie for concurrent requests. Within
                    // the same cumulative window the greater observation wins.
                    if stamp == prior.lastAt && reading[1] <= prior.used { continue }
                }
                cycles[chat.account, default: [:]][reset] = ObservedQuotaWeek(
                    account: chat.account, reset: reset, lastAt: stamp, used: reading[1])
            }
        }
        hours = hourly
        minutes = byMinute
        var all: [ObservedQuotaWeek] = []
        for group in cycles.values {
            var merged: [ObservedQuotaWeek] = []
            var anchor: Int?
            for row in group.values.sorted(by: { $0.reset < $1.reset }) {
                // Never chain small corrections into a distant reset.
                if let first = anchor, let last = merged.last, row.reset - first < 300 {
                    if (row.lastAt, row.used) > (last.lastAt, last.used) {
                        merged[merged.count - 1] = row
                    }
                } else {
                    anchor = row.reset
                    merged.append(row)
                }
            }
            all.append(contentsOf: merged)
        }
        weeks = all.sorted { $0.reset != $1.reset ? $0.reset > $1.reset : $0.account < $1.account }
        issues = problems.sorted()
    }

    func name(_ chat: ChatTokenUsage) -> String { names[chat.id] ?? "对话 \(chat.id.prefix(8))" }
}

final class UsageReadJob {
    private let lock = NSLock()
    private var cancelled = false
    private let timeout: TimeInterval
    private let indexLimit: Int

    init(timeout: TimeInterval = 300, indexLimit: Int = 128 * 1024 * 1024) {
        self.timeout = timeout
        self.indexLimit = indexLimit
    }

    // Never wait for a process or acquire its internal lock on the UI thread.
    func cancel() { lock.withLock { cancelled = true } }

    private func check() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    private func nonblocking(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw QuotaError("无法打开本机用量管道")
        }
    }

    func read(previous: Data) throws -> Data {
        try check()
        guard let script = Bundle.main.url(forResource: "token_history", withExtension: "py") else {
            throw QuotaError("找不到用量读取工具")
        }
        let task = Process(), input = Pipe(), output = Pipe()
        let candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        guard let python = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw QuotaError("读取本机记录需要 Python 3")
        }
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        let writeFD = writer.fileDescriptor, readFD = reader.fileDescriptor
        try nonblocking(writeFD)
        try nonblocking(readFD)
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        let complete = DispatchSemaphore(value: 0)
        task.executableURL = URL(fileURLWithPath: python)
        task.arguments = ["-I", "-B", script.path]
        task.qualityOfService = .utility
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { _ in complete.signal() }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let stopped = QuotaError("本机用量读取中断")
        do { try task.run() }
        catch { throw QuotaError("用量读取工具启动失败") }

        var writing = true, reading = true
        defer {
            if writing { try? writer.close() }
            try? reader.close()
            if task.isRunning {
                task.terminate()
                if complete.wait(timeout: .now() + 0.2) == .timedOut, task.isRunning {
                    Darwin.kill(task.processIdentifier, SIGKILL)
                    _ = complete.wait(timeout: .now() + 0.25)
                }
            }
        }
        var received = Data(), sent = 0
        var buffer = [UInt8](repeating: 0, count: 65536)
        var fds = [pollfd(fd: readFD, events: Int16(POLLIN), revents: 0),
                   pollfd(fd: writeFD, events: Int16(POLLOUT), revents: 0)]
        // Drain both pipes concurrently. The helper can fill stdout before
        // reading stdin or close stdout well before its own process exits.
        while true {
            try check()
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw QuotaError("本机用量读取超时") }
            let slice = min(0.05, remaining)
            if writing && sent == previous.count {
                try writer.close()
                writing = false
                fds[1].fd = -1
            }
            if !writing && !reading {
                if complete.wait(timeout: .now() + slice) == .timedOut { continue }
                try check()
                guard task.terminationReason == .exit && task.terminationStatus == 0 else { throw stopped }
                return received
            }
            let status = fds.withUnsafeMutableBufferPointer { p in
                Darwin.poll(p.baseAddress, nfds_t(p.count), Int32(ceil(slice * 1000)))
            }
            if status == 0 || (status < 0 && errno == EINTR) { continue }
            guard status > 0 else { throw stopped }
            if reading && fds[0].revents != 0 {
                let n = buffer.withUnsafeMutableBytes { Darwin.read(readFD, $0.baseAddress, $0.count) }
                if n == 0 {
                    reading = false
                    fds[0].fd = -1
                } else if n > 0 {
                    guard n <= indexLimit - received.count else { throw QuotaError("本机用量索引过大") }
                    received.append(contentsOf: buffer.prefix(n))
                } else if errno != EAGAIN && errno != EINTR { throw stopped }
            }
            if writing && fds[1].revents != 0 {
                let n = previous.withUnsafeBytes { raw in
                    Darwin.write(writeFD, raw.baseAddress!.advanced(by: sent), min(65536, raw.count - sent))
                }
                if n > 0 { sent += n }
                else if n == 0 || (errno != EAGAIN && errno != EINTR) { throw stopped }
            }
        }
    }
}

struct HistorySources {
    var local: (UsageReadJob, Data) throws -> Data = { try $0.read(previous: $1) }
    var account: (ReadCancellation) throws -> AccountTokenHistory = { try Reader.accountTokenHistory($0) }
    var login = AuthStamp.current
    var date = { Date() }
}

// Use the existing one-minute pulse only while the history sheet is open.
struct HistoryRetry {
    private var last: Date?
    private(set) var delay: TimeInterval = 0

    mutating func recordFailure(at date: Date) {
        delay = min(300, max(60, delay * 2))
        last = date
    }

    func due(at date: Date) -> Bool {
        guard let last else { return false }
        let elapsed = date.timeIntervalSince(last)
        return elapsed < 0 || elapsed >= delay
    }
}

final class TokenHistoryStore: ObservableObject {
    @Published private(set) var history: LocalTokenHistory?
    @Published private(set) var account: AccountTokenHistory?
    @Published private(set) var updated: Date?
    @Published private(set) var busy = false
    @Published private(set) var loadingAccount = false
    @Published private(set) var problem: String?
    @Published private(set) var accountProblem: String?
    @Published var selectedChat: String?
    @Published var chatQuery = ""
    @Published private(set) var accountDate: Date?
    private let sources: HistorySources
    private var accountRequest: ReadCancellation?
    private let accountQueue = DispatchQueue(label: "quota.tokens.account", qos: .utility)
    private var accountActive = false
    private var accountOwner: String?
    private var pendingAccountRefresh = false
    private var accountRetry = HistoryRetry()
    private var failedStamp: AuthStamp?
    private struct CachedAccount {
        let owner: String?
        let stamp: AuthStamp
        let date: Date
        let data: AccountTokenHistory
    }
    private var cache: CachedAccount?

    init(sources: HistorySources = HistorySources()) { self.sources = sources }
    deinit {
        job?.cancel()
        accountRequest?.cancel()
        timer?.invalidate()
    }

    private let scanQueue = DispatchQueue(label: "quota.tokens.scan", qos: .utility)
    private var previous = Data("{}".utf8)
    private var job: UsageReadJob?
    private var timer: Timer?
    private var active = false
    private var checking = false
    private var generation = 0
    private var lastFullCheck = Date.distantPast
    private var lastScan = Date.distantPast
    private var retry = HistoryRetry()

    func open() {
        guard !active else { return }
        active = true
        generation += 1
        scan(checkPrevious: true)
        // Codex can keep a rollout open for the whole turn. A metadata check also sees
        // appends before the writer closes it, without reopening its contents.
        let pulse = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.checkFiles() }
        pulse.tolerance = 8
        RunLoop.main.add(pulse, forMode: .common)
        timer = pulse
    }

    func close() {
        leaveAccount()
        active = false
        generation += 1
        timer?.invalidate()
        timer = nil
        job?.cancel()
        job = nil
        busy = false
        checking = false
    }

    func refresh() {
        guard active else { return }
        if accountActive { showAccount(owner: accountOwner, force: true) }
        else if !busy { scan() }
    }

    private func checkFiles() {
        guard active, !busy, !checking else { return }
        if accountActive { showAccount(owner: accountOwner, background: true); return }
        let now = sources.date()
        if retry.delay > 0 {
            if retry.due(at: now) { scan() }
            return
        }
        guard problem == nil, let history else { return }
        let current = generation, selected = selectedChat
        let checkAll = !(0..<300).contains(now.timeIntervalSince(lastFullCheck))
        if checkAll { lastFullCheck = now }
        checking = true
        scanQueue.async { [weak self] in
            let changed = history.sourcesChanged(selected: selected, checkAll: checkAll)
            DispatchQueue.main.async {
                guard let self, self.active, self.generation == current else { return }
                self.checking = false
                if changed { self.scan() }
            }
        }
    }

    private func scan(checkPrevious: Bool = false) {
        guard active, !busy else { return }
        // A new presentation must observe files and metadata changed while
        // closed. Only a full, successful scan starts the reuse interval.
        let canCheck = checkPrevious && problem == nil && (0..<300).contains(sources.date().timeIntervalSince(lastScan))
        let candidate = canCheck && history?.reusable == true ? history : nil
        busy = true
        let task = UsageReadJob(), cache = previous
        job = task
        scanQueue.async { [weak self, sources] in
            let result = Result { () -> (Data, LocalTokenHistory)? in
                if let candidate, !candidate.sourcesChanged(selected: nil, checkAll: true) { return nil }
                let data = try sources.local(task, cache)
                return (data, try LocalTokenHistory(data: data))
            }
            DispatchQueue.main.async {
                guard let self, self.active, self.job === task else { return }
                self.job = nil
                switch result {
                case .success(let snapshot):
                    let date = sources.date()
                    if let (data, history) = snapshot {
                        self.previous = data
                        self.history = history
                        self.lastScan = date
                    }
                    self.updated = date
                    self.lastFullCheck = date
                    self.problem = nil
                    if self.history?.retrySuggested == true { self.retry.recordFailure(at: date) }
                    else { self.retry = HistoryRetry() }
                case .failure(let error):
                    self.problem = error.localizedDescription
                    self.previous = Data("{}".utf8)
                    self.retry.recordFailure(at: sources.date())
                }
                self.busy = false
            }
        }
    }

    func leaveAccount() {
        accountRequest?.cancel()
        accountRequest = nil
        accountActive = false
        pendingAccountRefresh = false
        accountRetry = HistoryRetry()
        failedStamp = nil
        loadingAccount = false
        account = nil
        accountDate = nil
        accountProblem = nil
    }

    func showAccount(owner: String?, force: Bool = false, background: Bool = false) {
        guard active else { return }
        if accountActive && owner != accountOwner { leaveAccount(); cache = nil }
        guard accountRequest == nil else {
            // A background cache probe must not swallow a manual refresh.
            if force && !loadingAccount {
                pendingAccountRefresh = true
                loadingAccount = true
            }
            return
        }
        accountActive = true
        accountOwner = owner
        let task = ReadCancellation(), previous = cache
        let cooldown = accountRetry, lastFailure = failedStamp
        accountRequest = task
        if !background { loadingAccount = true }
        accountQueue.async { [weak self, sources] in
            guard !task.cancelled else { return }
            let stamp = sources.login(), now = sources.date()
            let sameLogin = stamp != nil && stamp == previous?.stamp && owner == previous?.owner
            let fresh = sameLogin && (previous.map { (0..<300.0).contains(now.timeIntervalSince($0.date)) } ?? false)
            let cooling = cooldown.delay > 0 && stamp == lastFailure && !cooldown.due(at: now)
            if background && !force && (cooling || fresh) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.accountRequest === task else { return }
                    self.accountRequest = nil
                    if self.pendingAccountRefresh {
                        self.pendingAccountRefresh = false
                        self.showAccount(owner: owner, force: true)
                    }
                }
                return
            }
            let result = Result { () -> (AccountTokenHistory, Date) in
                if !force, fresh, let previous { return (previous.data, previous.date) }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.accountRequest === task else { return }
                    self.loadingAccount = true
                    self.accountProblem = nil
                    if !sameLogin {
                        self.account = nil
                        self.accountDate = nil
                        self.cache = nil
                    }
                }
                try task.check()
                let value = try sources.account(task).validated()
                try task.check()
                guard sources.login() == stamp else { throw QuotaError("登录信息已更新，请刷新") }
                return (value, sources.date())
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active, self.accountActive, self.accountRequest === task else { return }
                self.accountRequest = nil
                self.loadingAccount = false
                self.pendingAccountRefresh = false
                switch result {
                case .success(let (value, date)):
                    self.accountRetry = HistoryRetry()
                    self.failedStamp = nil
                    self.account = value
                    self.accountDate = date
                    self.accountProblem = nil
                    self.cache = stamp.map { CachedAccount(owner: owner, stamp: $0, date: date, data: value) }
                case .failure:
                    if self.failedStamp != stamp { self.accountRetry = HistoryRetry() }
                    self.failedStamp = stamp
                    self.accountRetry.recordFailure(at: sources.date())
                    self.cache = nil
                    self.account = nil
                    self.accountDate = nil
                    self.accountProblem = "账户日报读取失败"
                }
            }
        }
    }
}

#if OFFLINE_PREVIEW
extension TokenHistoryStore {
    func previewAccount(_ value: AccountTokenHistory, at date: Date) {
        account = value
        accountDate = date
    }
    func checkFixtureFiles() { checkFiles() }
    var checkingFixture: Bool { checking }
    var checkingAccountFixture: Bool { accountRequest != nil }
    func previewWeeks(_ sample: LocalTokenHistory, asOf now: Date) {
        history = sample
        updated = now
    }
}
#endif
