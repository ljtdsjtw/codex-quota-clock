import Foundation

// One owner for the next poll. A wake, manual refresh or reset replaces the
// pending timer, so several triggers cannot start independent polling loops.
enum RefreshPolicy {
    // Validate at the time of the request, so a boundary passed during
    // sleep or while a reply was in flight still prompts one fresh read.
    static func earliestReset(in snapshot: Snapshot?, at reference: Date?) -> TimeInterval? {
        guard let reference, let snapshot else { return nil }
        return snapshot.windows.compactMap { window -> TimeInterval? in
            guard window.windowDurationMins == 300 || window.windowDurationMins == 10080,
                  window.progress(at: reference) != nil else { return nil }
            return window.resetsAt
        }.min()
    }

    static func next(after start: Date, finished: Date, interval: Int, reset: TimeInterval?,
                     retry: ForegroundRetry = .init(), afterWake: Bool = false) -> Date {
        let minimum = finished.addingTimeInterval(retry.failedAt == nil ? 1 : 15)
        let nominal = max(minimum, start.addingTimeInterval(Double(interval)))
        let paced = max(nominal, retry.allowedAt ?? .distantPast)
        if afterWake && retry.delay == 15 { return minimum }
        // Check a newly crossed boundary once. The next request starts on
        // its far side, so a stale reset cannot bypass the cooldown twice.
        guard let reset, reset.isFinite, reset > start.timeIntervalSince1970 else { return paced }
        return min(paced, max(minimum, Date(timeIntervalSince1970: reset + 1)))
    }

    static func needsSample(at now: Date, updated: Date?, lastAttempt: Date?, interval: Int,
                            reset: TimeInterval?, retry: ForegroundRetry = .init()) -> Bool {
        if let failed = retry.failedAt {
            let age = now.timeIntervalSince(failed)
            if age < 0 || age >= retry.delay { return true }
            guard age >= 15, let lastAttempt, let reset, reset.isFinite else { return false }
            return lastAttempt.timeIntervalSince1970 < reset && now.timeIntervalSince1970 >= reset + 1
        }
        if let lastAttempt, (0..<2).contains(now.timeIntervalSince(lastAttempt)) { return false }
        guard let updated, updated <= now else { return true }
        if let reset, updated.timeIntervalSince1970 < reset && now.timeIntervalSince1970 >= reset { return true }
        return now.timeIntervalSince(updated) >= Double(interval)
    }
}

// A single cooldown shared by scheduled reads and app activations. Manual
// refresh and the separately configured background sampler are independent.
struct ForegroundRetry {
    private(set) var failedAt: Date?
    private(set) var delay: TimeInterval = 0
    var allowedAt: Date? { failedAt?.addingTimeInterval(delay) }

    mutating func record(at finished: Date) {
        delay = max(15, min(300, delay * 2))
        failedAt = finished
    }
}

// All calls run on the reader, storage or service queues. Fixtures can
// exercise the same handover code without launching a login service.
struct ClockServices {
    let read: () throws -> Snapshot
    let close: () -> Void
    let settings: () throws -> GuardSettings?
    let isLoaded: () throws -> Bool
    let report: () -> GuardReport?
    let request: () throws -> Void
    let apply: (GuardSettings, GuardSettings) throws -> Void

    var date: () -> Date = { Date() }
    var login: () -> AuthStamp? = { nil }
    var verifyAccount: (() throws -> Snapshot)? = nil

    static func live() -> Self {
        let reader = Reader()
        return Self(read: reader.read, close: reader.close, settings: Protection.readSettings,
                    isLoaded: Protection.isLoaded, report: Protection.report,
                    request: Protection.requestSample, apply: Protection.apply, login:AuthStamp.current,
                    verifyAccount:Reader.freshSample)
    }
}
