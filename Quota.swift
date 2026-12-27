import Foundation
import Darwin
import CryptoKit
import os

struct Limit: Codable {
    var limitId: String? = nil
    var planType: String? = nil
    let primary: QuotaWindow?
    let secondary: QuotaWindow?
    var windows: [QuotaWindow] { [primary, secondary].compactMap { $0 } }
}
struct Snapshot: Codable {
    let accountId: String?
    let rateLimits: Limit
    let rateLimitsByLimitId: [String: Limit]?
    // Bound locally after the RPC. Never accept this field from the server or
    // include it in a guard reply.
    var loginMark: String? = nil
    var rateLimitResetCredits: SavedResets? = nil
    var restoredOwner: String? = nil
    private enum CodingKeys: String, CodingKey {
        case accountId, rateLimits, rateLimitsByLimitId, rateLimitResetCredits
    }
    var codexLimit: Limit {
        let missing = Limit(primary: nil, secondary: nil)
        if let codex = rateLimitsByLimitId?["codex"] {
            return codex.limitId == nil || codex.limitId == "codex" ? codex : missing
        }
        if rateLimits.limitId == "codex" { return rateLimits }
        // An unlabelled legacy limit is ambiguous if named products are present.
        return rateLimits.limitId == nil && (rateLimitsByLimitId?.isEmpty ?? true) ? rateLimits : missing
    }
    var windows: [QuotaWindow] {
        let values = codexLimit.windows
        guard values.count == 2, values[0].windowDurationMins == values[1].windowDurationMins else { return values }
        return values[0] == values[1] ? [values[0]] : []
    }
    var week: QuotaWindow? { windows.first { $0.windowDurationMins == 7 * 24 * 60 } }
}

struct QuotaError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// One reader lives on a serial queue. The file identity changes even when
// auth.json is atomically replaced with an identical modification date.
struct AuthStamp: Equatable {
    let inode: UInt64
    let changedSeconds: Int
    let changedNanos: Int

    // The cache must distinguish a replaced file even if its modification time
    // was preserved. This does not identify a user or require the file contents.
    var mark: String {
        let value = "clock.login.v1/\(inode)/\(changedSeconds)/\(changedNanos)"
        return SHA256.hash(data:Data(value.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    static func current() -> AuthStamp? {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ??
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
        var info = stat()
        guard stat(home + "/auth.json", &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        // ctime also changes for an in-place update with a preserved mtime.
        return AuthStamp(inode: UInt64(info.st_ino), changedSeconds: info.st_ctimespec.tv_sec,
                         changedNanos: info.st_ctimespec.tv_nsec)
    }
}

final class ReadCancellation: Sendable {
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    var cancelled: Bool { stopped.withLock { $0 } }
    func cancel() { stopped.withLock { $0 = true } }
    func check() throws { if cancelled { throw CancellationError() } }
}

final class Reader {
    private var client: QuotaConnection?
    private var authStamp: AuthStamp?
    private var opened: TimeInterval = 0
    private let executable: String?
    private let timeout: TimeInterval

    // Tests inject a JSONL fixture explicitly. No environment variable can
    // replace the executable used by the app.
    init(executable: String? = nil, timeout: TimeInterval = 18) {
        self.executable = executable
        self.timeout = timeout
    }

    func close() { client = nil }

    // Explicit, one-off reads must use the current CLI login, independent of a
    // long-running reader, the background service and the published cache.
    static func freshSample() throws -> Snapshot {
        let reader = Reader()
        defer { reader.close() }
        return try reader.read()
    }

    // The optional detail lookup has its own cancellable connection. Automatic
    // polls below always keep excludeResetCreditDetails enabled.
    static func resetDetails(login: String?, cancellation: ReadCancellation,
                             executable: String? = nil, timeout: TimeInterval = 18) throws -> ResetInventory {
        try cancellation.check()
        guard login == AuthStamp.current()?.mark else { throw QuotaError("登录已更新") }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let connection = try QuotaConnection(executable: executable, deadline: deadline, cancellation: cancellation)
        let result: ResetInventory = try connection.request("account/rateLimits/read",
            params: ["excludeResetCreditDetails": false], deadline: deadline)
        try cancellation.check()
        guard login == AuthStamp.current()?.mark else { throw QuotaError("登录已更新") }
        return result
    }

    static func accountTokenHistory(_ cancellation: ReadCancellation, executable: String? = nil,
                                    timeout: TimeInterval = 18) throws -> AccountTokenHistory {
        try cancellation.check()
        let stamp = AuthStamp.current()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let connection = try QuotaConnection(executable: executable, deadline: deadline, experimental: true,
                                               cancellation: cancellation)
        let history: AccountTokenHistory = try connection.request("account/usage/read", deadline: deadline)
        try cancellation.check()
        guard stamp == AuthStamp.current() else { throw QuotaError("登录信息已更新，请刷新。") }
        return history
    }

    func read() throws -> Snapshot {
        let start = ProcessInfo.processInfo.systemUptime
        let deadline = start + timeout
        if start - opened >= 900 { close() }
        // A stale login or a broken reused pipe gets one fresh connection.
        // Both attempts share the deadline. Never replay a server rejection.
        for attempt in 0...1 {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw ReadFailure.timeout }
            let stamp = AuthStamp.current()
            if authStamp != stamp { close() }
            let canRetry = client != nil
            do {
                if client == nil {
                    client = try QuotaConnection(executable: executable, deadline: deadline)
                    authStamp = stamp
                    opened = start
                }
                guard let client else { throw ReadFailure.disconnected }
                var value: Snapshot = try client.request("account/rateLimits/read",
                    params: ["excludeResetCreditDetails": true], deadline: deadline)
                if stamp != AuthStamp.current() {
                    close()
                    if attempt == 0 { continue }
                    throw QuotaError("登录信息已更新，请刷新。")
                }
                value.loginMark = stamp?.mark
                // A keyring-only profile has no observable file version.
                // A long-lived CLI can retain the login used at initialization.
                // Close on the same reader queue so the next sample starts clean.
                if stamp == nil { close() }
                return value
            } catch ReadFailure.disconnected where canRetry && attempt == 0 {
                close()
            } catch {
                close()
                throw error
            }
        }
        throw ReadFailure.disconnected
    }
}

enum ReadFailure: LocalizedError {
    case disconnected, timeout, invalid, busy
    var temporary: Bool {
        switch self {
        case .disconnected, .timeout, .busy: return true
        case .invalid: return false
        }
    }
    var errorDescription: String? {
        switch self {
        case .disconnected: return "Codex 连接已断开"
        case .busy: return "Codex 正忙"
        case .timeout: return "读取超时"
        case .invalid: return "额度数据格式异常，请更新 Codex 后重试。"
        }
    }
}

private struct Header: Decodable {
    let id: Int
    let method: String?
    struct Failure: Decodable { let code: Int? }
    let error: Failure?
}
private struct Reply<Value: Decodable>: Decodable { let result: Value }
private struct Initialized: Decodable {}

private final class QuotaConnection {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var sequence = 0
    private var pending = Data()
    private var scratch = [UInt8](repeating: 0, count: 16384)
    private let decoder = JSONDecoder()
    private let cancellation: ReadCancellation?

    private static func discoverCLI() throws -> String {
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        var paths = [String]()
        for directory in ["/Applications", userApps] {
            for app in ["ChatGPT", "Codex"] {
                let resources = "\(directory)/\(app).app/Contents/Resources"
                paths += [resources + "/codex-cli/CodexCLI.app/Contents/MacOS/codex", resources + "/codex"]
            }
        }
        paths += ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        guard let executable = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw QuotaError("请先安装 Codex。")
        }
        return executable
    }

    init(executable: String?, deadline: TimeInterval, experimental: Bool = false,
         cancellation: ReadCancellation? = nil) throws {
        self.cancellation = cancellation
        try cancellation?.check()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        let info = ["name": "quota_clock", "title": "Codex 额度时钟", "version": version]
        process.executableURL = URL(fileURLWithPath: try executable ?? Self.discoverCLI())
        process.arguments = ["app-server"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var params: [String: Any] = ["clientInfo": info]
        if experimental { params["capabilities"] = ["experimentalApi": true] }
        let _: Initialized = try request("initialize", params: params, deadline: deadline)
        try send(["method": "initialized"])
    }

    deinit {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        guard process.isRunning else { return }
        process.terminate()
        // Bound teardown of our own child even if it ignores SIGTERM.
        let until = ProcessInfo.processInfo.systemUptime + 0.25
        while process.isRunning && ProcessInfo.processInfo.systemUptime < until {
            usleep(5_000)
        }
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
    }

    private func send(_ message: [String: Any]) throws {
        try cancellation?.check()
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        guard process.isRunning else { throw ReadFailure.disconnected }
        do { try input.fileHandleForWriting.write(contentsOf: data) }
        catch { throw ReadFailure.disconnected }
    }

    // Waiting for FileHandle.availableData can block past the timeout when a
    // subprocess holds stdout open. Poll against a single monotonic deadline.
    private func nextLine(until deadline: TimeInterval) throws -> Data {
        let fd = output.fileHandleForReading.fileDescriptor
        var scan = pending.startIndex
        while true {
            try cancellation?.check()
            let seconds = deadline - ProcessInfo.processInfo.systemUptime
            guard seconds > 0 else { throw ReadFailure.timeout }
            if let end = pending[scan...].firstIndex(of: 10) {
                guard end - pending.startIndex < 16 * 1024 * 1024 else { throw ReadFailure.invalid }
                let line = pending[..<end]
                pending.removeSubrange(...end)
                return line
            }
            guard pending.count < 16 * 1024 * 1024 else { throw ReadFailure.invalid }
            scan = pending.endIndex
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let wait = cancellation == nil ? seconds : min(0.12, seconds)
            let n = Darwin.poll(&poller, 1, Int32(ceil(wait * 1000)))
            if n == 0 { continue }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw ReadFailure.disconnected }
            let count = scratch.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0 else { throw ReadFailure.disconnected }
            pending.append(contentsOf: scratch.prefix(count))
        }
    }

    func request<Value: Decodable>(_ method: String, params: [String: Any] = [:],
                                   deadline: TimeInterval) throws -> Value {
        sequence += 1
        try send(["id": sequence, "method": method, "params": params])
        while true {
            let line = try nextLine(until: deadline)
            guard let h = try? decoder.decode(Header.self, from: line),
                  h.id == sequence, h.method == nil else { continue }
            if let error = h.error {
                switch error.code {
                case -32001: throw ReadFailure.busy
                case -32601: throw QuotaError("请更新 Codex 后重试。")
                default: throw QuotaError("读取失败，请检查 Codex 登录状态和网络。")
                }
            }
            do { return try decoder.decode(Reply<Value>.self, from: line).result }
            catch { throw ReadFailure.invalid }
        }
    }
}

// Decode details only for an explicit inspection. The result keeps dates,
// never the backend's grant IDs, display text or descriptions.
struct ResetInventory: Decodable {
    struct Dates: Equatable {
        let granted: Date
        let expires: Date?
    }
    let accountId: String?
    let count: Int64?
    private let dates: [Dates]

    private enum Key: CodingKey { case accountId, rateLimitResetCredits, credits }

    private struct Row: Decodable {
        let id: String
        let status: String
        let resetType: String
        let grantedAt: Int64
        let expiresAt: Int64?
        // A missing date isn't evidence of an unlimited lifetime.
        let knowsExpiry: Bool
        private enum Key: CodingKey { case id, status, resetType, grantedAt, expiresAt }

        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: Key.self)
            id = try keys.decode(String.self, forKey:.id)
            status = try keys.decode(String.self, forKey:.status)
            resetType = try keys.decode(String.self, forKey:.resetType)
            grantedAt = try keys.decode(Int64.self, forKey:.grantedAt)
            expiresAt = try keys.decodeIfPresent(Int64.self, forKey:.expiresAt)
            knowsExpiry = keys.contains(.expiresAt)
        }
    }

    init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy:Key.self)
        accountId = try keys.decodeIfPresent(String.self, forKey:.accountId)
        let total = try keys.decodeIfPresent(SavedResets.self, forKey:.rateLimitResetCredits)?.availableCount
        count = total
        guard let total, total > 0,
              let summary = try? keys.nestedContainer(keyedBy:Key.self, forKey:.rateLimitResetCredits),
              let rows = try? summary.decode([Row].self, forKey:.credits) else {
            dates = []
            return
        }
        let occurrences = Dictionary(grouping: rows, by: \.id)
        let valid = rows.compactMap { row -> Dates? in
            guard row.status == "available", row.resetType == "codexRateLimits",
                  row.knowsExpiry, row.grantedAt > 0, row.grantedAt < 253402300800,
                  !row.id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  occurrences[row.id]?.count == 1 else { return nil }
            if let end = row.expiresAt, end <= row.grantedAt || end >= 253402300800 { return nil }
            return Dates(granted:Date(timeIntervalSince1970:Double(row.grantedAt)),
                         expires:row.expiresAt.map { Date(timeIntervalSince1970:Double($0)) })
        }
        dates = valid.count > total ? [] : valid.sorted {
            if $0.expires == $1.expires { return $0.granted < $1.granted }
            guard let lhs = $0.expires else { return false }
            guard let rhs = $1.expires else { return true }
            return lhs < rhs
        }
    }

    func available(at now: Date) -> [Dates] {
        dates.filter { $0.granted <= now && ($0.expires.map { $0 > now } ?? true) }
    }
}
