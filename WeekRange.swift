import SwiftUI

// A comparable series belongs to one tagged, monotone run. The chart still
// shows individual untagged samples, but it cannot compare across identities.
struct WeekRange {
    struct Scope: Hashable {
        let owner: String
        let reset: Date
    }
    let scope: Scope
    let readings: [Observation]
    private let gaps: [Int]
    let span: TimeInterval

    init?(owner: String?, reset: Date, points: [Observation]) {
        guard let owner, !owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              points.count >= 2, let first = points.first, let last = points.last,
              (0...253_402_300_799).contains(reset.timeIntervalSince1970), last.date < reset,
              reset.timeIntervalSince(first.date) <= 604800,
              (0...1).contains(first.fraction) else { return nil }
        var totals = [0], count = 0, prior = first
        totals.reserveCapacity(points.count)
        for next in points.dropFirst() {
            let dt = next.date.timeIntervalSince(prior.date)
            guard dt > 0, dt.isFinite, (prior.fraction...1).contains(next.fraction) else { return nil }
            if dt > WeeklyUsageTrace.gapInterval { count += 1 }
            totals.append(count)
            prior = next
        }
        scope = Scope(owner: owner, reset: reset)
        readings = points
        gaps = totals
        span = last.date.timeIntervalSince(first.date)
    }

    var last: Int { readings.count - 1 }
    func fraction(_ index: Int) -> Double { readings[index].date.timeIntervalSince(readings[0].date) / span }

    func lowerBound(_ date: Date) -> Int {
        var low = 0, high = readings.count
        while low < high {
            let mid = low + (high - low) / 2
            if readings[mid].date < date { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func index(of reading: Observation) -> Int? {
        let i = lowerBound(reading.date)
        return i <= last && readings[i] == reading ? i : nil
    }

    func nearest(_ fraction: Double) -> Int {
        guard fraction.isFinite else { return 0 }
        let target = readings[0].date.addingTimeInterval(min(1, max(0, fraction)) * span)
        let right = lowerBound(target)
        if right == 0 { return 0 }
        if right > last { return last }
        return target.timeIntervalSince(readings[right - 1].date) <= readings[right].date.timeIntervalSince(target)
            ? right - 1 : right
    }

    enum Preset: String, CaseIterable {
        case hour = "近 1 小时", five = "近 5 小时", day = "当日", all = "全部采样"
    }

    func start(_ preset: Preset, calendar: Calendar = .current) -> Int? {
        let end = readings[last].date
        let date: Date
        switch preset {
        case .hour: date = end.addingTimeInterval(-3600)
        case .five: date = end.addingTimeInterval(-18000)
        case .day: date = calendar.startOfDay(for: end)
        case .all: return 0
        }
        let index = lowerBound(date)
        return index < last ? index : nil
    }

    func selection(pinned: Observation? = nil) -> ReadingRange {
        let chosen = pinned.flatMap(index)
        let first = chosen.flatMap { $0 < last ? $0 : nil } ?? start(.five) ?? 0
        return ReadingRange(series: self, from: first, until: last)
    }

    func gapCount(_ a: Int, _ b: Int) -> Int { gaps[b] - gaps[a] }
}

struct ReadingRange {
    enum Handle { case start, end }
    let series: WeekRange
    private(set) var from: Int
    private(set) var until: Int
    var first: Observation { series.readings[from] }
    var last: Observation { series.readings[until] }
    var gapCount: Int { series.gapCount(from, until) }

    init(series: WeekRange, from: Int, until: Int) {
        precondition(from >= 0 && from < until && until <= series.last)
        self.series = series
        self.from = from
        self.until = until
    }

    mutating func move(_ handle: Handle, to index: Int) {
        switch handle {
        case .start: from = min(max(index, 0), until - 1)
        case .end: until = min(max(index, from + 1), series.last)
        }
    }

    func handle(at x: Double) -> Handle {
        x < (series.fraction(from) + series.fraction(until)) / 2 ? .start : .end
    }

    // Indices can be reused after a minute is updated. Revalidate both
    // concrete readings before transferring a selection to a fresh trace.
    func rebased(on updated: WeekRange) -> Self? {
        guard series.scope == updated.scope, let a = updated.index(of: first),
              let b = updated.index(of: last), a < b else { return nil }
        return Self(series: updated, from: a, until: b)
    }

    var deltaText: String {
        let delta = (last.fraction - first.fraction) * 100
        if delta == 0 { return "读数未变" }
        if delta < 0.1 - 1e-10 { return "增加不足 0.1 个百分点" }
        return "增加 " + delta.formatted(.number.precision(.fractionLength(0...2))) + " 个百分点"
    }

    func stamp(_ date: Date, zone: TimeZone = .autoupdatingCurrent, seconds: Bool = true) -> String {
        let t = Int(floor(date.timeIntervalSince1970))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.month, .day, .second], from: date)
        guard let month = parts.month, let day = parts.day, let second = parts.second else { return "—" }
        var text = "\(month)/\(day) " + TokenTime.clock(t, zone: zone)
        if seconds { text += String(format: ":%02d", second) }
        if zone.secondsFromGMT(for: first.date) != zone.secondsFromGMT(for: last.date)
            || calendar.dateInterval(of: .day, for: date).map({ $0.duration > 86400 }) == true {
            text += " " + TokenTime.offset(t, zone: zone)
        }
        return text
    }
}

// Prefix sums over at most one week. A half-open range contributes only
// minutes entirely within its endpoints. Indexing is separate from dragging.
struct LocalMinutes {
    enum Subtotal: Equatable {
        case tooShort
        case unverified
        case sum(Int, Int, Int64)
    }
    let partial: Bool
    let updated: Date
    private let start: Int
    private let totals: [Int64]

    init?(series: WeekRange, minutes: [Int: Int64], partial: Bool, updated: Date) {
        guard let lo = Int(exactly: ceil(series.readings[0].date.timeIntervalSince1970 / 60) * 60),
              let hi = Int(exactly: floor(series.readings[series.last].date.timeIntervalSince1970 / 60) * 60)
        else { return nil }
        var running: Int64 = 0, prefix: [Int64] = [0]
        for stamp in stride(from: lo, to: hi, by: 60) {
            let amount = minutes[stamp, default: 0]
            guard amount >= 0, amount <= Int64.max - running else { return nil }
            running += amount
            prefix.append(running)
        }
        start = lo
        totals = prefix
        self.updated = updated
        self.partial = partial
    }

    func subtotal(_ interval: ReadingRange) -> Subtotal {
        guard updated >= interval.last.date,
              let a = Int(exactly: ceil(interval.first.date.timeIntervalSince1970 / 60) * 60),
              let b = Int(exactly: floor(interval.last.date.timeIntervalSince1970 / 60) * 60)
        else { return .unverified }
        guard a < b else { return .tooShort }
        guard a >= start, b <= start + (totals.count - 1) * 60 else { return .unverified }
        return .sum(a, b, totals[(b - start) / 60] - totals[(a - start) / 60])
    }
}
