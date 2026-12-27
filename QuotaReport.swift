import Foundation
import Darwin

// Use the last atomic observation by default. Only --live starts a new CLI
// connection. Never fall back to cached data after a failed live query.
enum QuotaReport {
    enum Selection: String {
        case week, fiveHours = "5h", both
        var durations: [Int] {
            switch self {
            case .week: return [10080]
            case .fiveHours: return [300]
            case .both: return [10080, 300]
            }
        }
    }

    struct Options {
        var selection = Selection.week
        var stop: Int?
        var maxAge = 120
        var includeResets = false
        var stdin = false
        var live = false
        var source: String { live ? "live" : (stdin ? "stdin" : "snapshot") }

        init?(_ arguments: ArraySlice<String>) {
            guard arguments.first == "--quota-json" else { return nil }
            var args = arguments.dropFirst()
            var seen = Set<String>()
            while let flag = args.popFirst() {
                guard seen.insert(flag).inserted else { return nil }
                if flag == "--stdin" { stdin = true; continue }
                if flag == "--include-resets" { includeResets = true; continue }
                if flag == "--live" { live = true; continue }
                if flag == "--window" {
                    guard let raw = args.popFirst(), let value = Selection(rawValue:raw) else { return nil }
                    selection = value
                    continue
                }
                guard let raw = args.popFirst(), (1...3).contains(raw.utf8.count),
                      raw.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(raw) else { return nil }
                switch flag {
                case "--stop-at" where (0...100).contains(n): stop = n
                case "--max-age" where (1...300).contains(n): maxAge = n
                default: return nil
                }
            }
            if live && (stdin || seen.contains("--max-age")) { return nil }
        }
    }

    // Decode the few fields needed for a report. Changes to prices, graphs
    // and other optional fields must not leak into stdout or error messages.
    private struct Observation: Decodable {
        let synced: Date
        let owner: String?
        let loginMark: String?
        let week: QuotaWindow?
        let otherWindow: QuotaWindow?
        let savedResets: SavedResets?
    }

    struct Result: Encodable {
        let windowMinutes: Int
        let status: String
        let decision: String?
        var observedAt: Double?
        var resetsAt: Double?
        var remainingPercent: Double?
        var ageSeconds: Int?
        let stopAtPercent: Int?
        let source: String

        private enum Key: String, CodingKey {
            case v, status, decision, source, windowMinutes, observedAt, resetsAt, remainingPercent, ageSeconds, stopAtPercent
        }
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(1, forKey: .v)
            try container.encode(status, forKey: .status)
            try container.encode(decision, forKey: .decision)
            try container.encode(source, forKey: .source)
            try container.encode(windowMinutes, forKey: .windowMinutes)
            try container.encode(observedAt, forKey: .observedAt)
            try container.encode(resetsAt, forKey: .resetsAt)
            try container.encode(remainingPercent, forKey: .remainingPercent)
            try container.encode(ageSeconds, forKey: .ageSeconds)
            try container.encode(stopAtPercent, forKey: .stopAtPercent)
        }
    }

    // Single-window calls keep the original JSON shape. Both entries of a
    // two-window report come from the same authenticated sample and clock.
    struct Report: Encodable {
        let windows: [Result]
        var savedResets: SavedResets? = nil
        var status: String {
            let first = windows[0].status
            return windows.allSatisfy { $0.status == first } ? first : "partial"
        }
        var decision: String? {
            guard status == "ok" else { return "unknown" }
            return windows.contains { $0.decision == "stop" } ? "stop" : windows[0].decision
        }
        var exitCode: Int32 {
            if status == "usage" { return 64 }
            if status != "ok" { return 69 }
            return decision == "stop" ? 1 : 0
        }
        private enum Key: String, CodingKey { case v, source, status, decision, stopAtPercent, windows, savedResets }
        func encode(to encoder: Encoder) throws {
            if let savedResets {
                var container = encoder.container(keyedBy:Key.self)
                try container.encode(savedResets,forKey:.savedResets)
            }
            if windows.count == 1 { return try windows[0].encode(to:encoder) }
            var container = encoder.container(keyedBy:Key.self)
            try container.encode(2,forKey:.v)
            try container.encode(windows[0].source,forKey:.source)
            try container.encode(status,forKey:.status)
            try container.encode(decision,forKey:.decision)
            try container.encode(windows[0].stopAtPercent,forKey:.stopAtPercent)
            try container.encode(windows,forKey:.windows)
        }
    }

    private static func failure(_ reason: String, _ options: Options) -> Report {
        Report(windows:options.selection.durations.map {
            Result(windowMinutes:$0, status:reason, decision:"unknown", stopAtPercent:options.stop, source:options.source)
        })
    }

    private static let byteLimit = 131072

    private static func input(_ options: Options) throws -> Data? {
        let reader: FileHandle
        if options.stdin {
            reader = FileHandle.standardInput
        } else {
            let url = try WidgetData.sharedFile("week.json",create:false)
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if fd == -1 && errno == ENOENT { return nil }
            guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
            reader = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size <= byteLimit else { throw CocoaError(.fileReadCorruptFile) }
        }
        defer { if !options.stdin { try? reader.close() } }
        var data = Data()
        while let block = try reader.read(upToCount:byteLimit + 1 - data.count), !block.isEmpty {
            data.append(block)
            guard data.count <= byteLimit else { throw CocoaError(.fileReadCorruptFile) }
        }
        return data
    }

    static func evaluate(_ data: Data?, at now: Date, options: Options, loginMark: String?) -> Report {
        func failure(_ reason: String) -> Report { QuotaReport.failure(reason, options) }
        guard let data else { return failure("missing") }
        guard data.count <= byteLimit,
              let reading = try? JSONDecoder().decode(Observation.self,from:data) else { return failure("invalid") }
        guard let owner = reading.owner, owner.utf8.count == 64,
              owner.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return failure("scope_unknown")
        }
        if !options.stdin {
            guard let loginMark, reading.loginMark == loginMark else { return failure("scope_unknown") }
        }
        guard reading.otherWindow?.windowDurationMins != 10080,
              reading.week == nil || reading.week?.windowDurationMins == 10080 else { return failure("invalid") }
        return evaluate([reading.week,reading.otherWindow].compactMap { $0 },
                        sampled:reading.synced, now:now, options:options, resets:reading.savedResets)
    }

    private static func evaluate(_ windows: [QuotaWindow], sampled: Date, now: Date, options: Options,
                                 resets: SavedResets?) -> Report {
        // The count belongs to the account, even for a partial dual-window
        // response. Require a fresh, scoped sample with a usable window.
        var report = Report(windows:options.selection.durations.map { minutes in
            let window = windows.first { $0.windowDurationMins == minutes }
            return evaluate(window, minutes:minutes, sampled:sampled, now:now, options:options)
        })
        if options.includeResets, resets?.availableCount != nil, report.windows.contains(where: { $0.status == "ok" }) {
            report.savedResets = resets
        }
        return report
    }

    private static func evaluate(_ window: QuotaWindow?, minutes: Int, sampled: Date, now: Date, options: Options) -> Result {
        func failure(_ reason: String) -> Result {
            Result(windowMinutes:minutes,status:reason, decision:"unknown", stopAtPercent:options.stop, source:options.source)
        }
        guard let window else { return failure("missing") }
        guard let reset = window.resetsAt, (0...100).contains(window.usedPercent),
              reset.isFinite else { return failure("invalid") }
        guard reset > sampled.timeIntervalSince1970 else { return failure("expired") }
        guard window.progress(at:sampled) != nil else { return failure("invalid") }
        let age = now.timeIntervalSince(sampled)
        guard age.isFinite, age >= 0 else { return failure("invalid") }
        guard now.timeIntervalSince1970 < reset else { return failure("expired") }
        guard age <= Double(options.maxAge) else { return failure("stale") }
        // Compare in source units, before formatting for display. Exactly 5% left
        // at a 5% threshold means stop. This is independent of background protection.
        let decision = options.stop.map { window.usedPercent >= Double(100 - $0) ? "stop" : "above" }
        return Result(windowMinutes:minutes, status:"ok", decision:decision, observedAt:sampled.timeIntervalSince1970,
                      resetsAt:reset, remainingPercent:100 - window.usedPercent, ageSeconds:Int(age),
                      stopAtPercent:options.stop, source:options.source)
    }

    private static func live(_ options: Options, read: () throws -> Snapshot) -> Report {
        func failure(_ reason: String) -> Report { QuotaReport.failure(reason, options) }
        do {
            let value = try read()
            let received = Date()
            guard let account = value.accountId,
                  !account.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                return failure("scope_unknown")
            }
            return evaluate(value.windows,sampled:received,now:received,options:options,
                            resets:value.rateLimitResetCredits)
        } catch ReadFailure.timeout { return failure("timeout") }
        catch ReadFailure.disconnected { return failure("disconnected") }
        catch ReadFailure.busy { return failure("busy") }
        catch ReadFailure.invalid { return failure("invalid") }
        catch { return failure("unavailable") }
    }

    static func run(_ arguments: ArraySlice<String>, read: () throws -> Snapshot = Reader.freshSample) -> Int32 {
        let result: Report
        if let options = Options(arguments) {
            if options.live {
                result = live(options,read:read)
            } else {
                do {
                    let first = options.stdin ? nil : AuthStamp.current()
                    let data = try input(options)
                    let last = options.stdin ? nil : AuthStamp.current()
                    result = evaluate(data,at:Date(),options:options,loginMark:first == last ? first?.mark : nil)
                } catch {
                    result = failure("invalid",options)
                }
            }
        } else {
            result = Report(windows:[Result(windowMinutes:10080,status:"usage", decision:"unknown", stopAtPercent:nil, source:"none")])
            let usage = "Usage: QuotaClock --quota-json [--window week|5h|both] [--stop-at 0..100] [--include-resets] [--live | [--stdin] [--max-age 1..300]]\n"
            try? FileHandle.standardError.write(contentsOf:Data(usage.utf8))
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var line = try encoder.encode(result)
            line.append(10)
            try FileHandle.standardOutput.write(contentsOf:line)
            return result.exitCode
        } catch {
            return 74
        }
    }
}
