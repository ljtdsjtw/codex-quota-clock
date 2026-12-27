import Foundation

enum MotionTests {
    static func run() {
        var count = 0
        func check(_ ok: Bool, _ line: Int = #line) {
            precondition(ok, "MotionTests.swift line \(line)")
            count += 1
        }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(604800)
        let clock = FeeClock(start: start, end: end, total: Cost.weekly(690))
        for mask in 0..<16 {
            let enabled = FeeAnimation.enabled(clock: clock, at: start, onAC: mask & 1 != 0,
                                               visible: mask & 2 != 0, reduceMotion: mask & 4 != 0,
                                               lowPower: mask & 8 != 0)
            check(enabled == (mask == 3))
        }
        func active(_ date: Date, _ value: Double) -> Bool {
            FeeAnimation.enabled(clock: FeeClock(start: start, end: end, total: value), at: date,
                                 onAC: true, visible: true, reduceMotion: false, lowPower: false)
        }
        check(!active(start.addingTimeInterval(-1), 100))
        check(active(end.addingTimeInterval(-1), 100))
        check(!active(end, 100) && !active(start, 0))
        let single = CarrySchedule(before: Array("10.9901"), after: Array("10.9902"))
        check(single.duration < 0.372 && single.duration >= 0.371)
        check(single.starts.filter { $0 != nil }.count == 1)
        let flight = ExitFlight(horizontal: -80, vertical: 210, spin: -1.5)
        func incoming(_ t: Double) -> GlyphPose {
            GlyphPose.incoming(t, fall: single.fall, weight: 0.5, unit: 0.24)
        }
        func outgoing(_ t: Double) -> GlyphPose {
            GlyphPose.outgoing(t, fall: single.fall, unit: 0.24, flight: flight)
        }
        let hit = single.fall
        check(incoming(-1).opacity == 0 && incoming(0).opacity == 0)
        check(incoming(hit / 2).dy > 0 && incoming(hit / 2).sy > 1)
        check(incoming(hit).dy == 0 && incoming(hit).tint == 0 && incoming(hit).opacity == 1)
        check(outgoing(hit).dx == 0 && outgoing(hit).dy == 0 && outgoing(hit).opacity == 1)
        let pressed = incoming(hit + 0.115 * CarrySchedule.settle)
        check(pressed.sx > 1 && pressed.sy < 1 && pressed.dy == 0)
        let bounced = incoming(hit + 0.42 * CarrySchedule.settle)
        check(bounced.dy > 0 && bounced.sx == 1 && bounced.tint > 0)
        let leaving = outgoing(hit + 0.70 * CarrySchedule.settle)
        check(leaving.dy > 0 && leaving.dx < 0 && leaving.angle < 0 && leaving.sx < 1)
        check(leaving.opacity > 0 && leaving.opacity < 1)
        check(outgoing(single.duration).opacity == 0 && outgoing(1).opacity == 0)
        let rest = incoming(single.duration)
        check(rest.dy == 0 && rest.tint == 0 && rest.opacity == 1 && rest.sx == 1 && rest.sy == 1)
        for digits in 1...14 {
            let before = Array(String(repeating: "9", count: digits))
            let after = Array("1" + String(repeating: "0", count: digits))
            let schedule = CarrySchedule(before: before, after: after)
            let starts = schedule.starts.compactMap { $0 }.sorted()
            check(starts.count == digits + 1 && starts.first == 0)
            check(starts.last! + schedule.fall + CarrySchedule.settle <= schedule.duration + 1e-12)
            check(schedule.duration <= 0.95 && schedule.fall > 0)
            check(zip(starts, starts.dropFirst()).allSatisfy { a, b in a + schedule.fall <= b })
            check(schedule.weights.allSatisfy { (0...1).contains($0) })
        }
        for (before,after) in [("999.9999","1,000.0000"), ("999.9900","1,000.0000"),
                               ("999,999.9999","1,000,000.0000")] {
            let s = CarrySchedule(before:Array(before),after:Array(after))
            let t = s.starts[0]! + s.fall
            check(s.symbolOffset(at:0) == 1)
            check(abs(s.symbolOffset(at:t - s.fall/2) - 0.5) < 1e-10)
            check(abs(s.symbolOffset(at:t)) < 1e-10 && s.symbolOffset(at:s.duration) == 0)
            check(!s.showSeparator(at:1, elapsed:0))
            check(!s.showSeparator(at:1, elapsed:t.nextDown))
            check(s.showSeparator(at:1, elapsed:t))
            check(s.showSeparator(at:1, elapsed:s.duration))
            check(s.starts[1] == nil && s.duration < 1)
            let plain = CarrySchedule(before:Array(before.filter { $0 != "," }), after:Array(after.filter { $0 != "," }))
            check(s.starts.compactMap { $0 } == plain.starts.compactMap { $0 })
        }
        for total in [0.0, 999.9949, 999.999949, 999.99999, 1_000, 23_076.6923, 230_769.2308] {
            let sample = FeeClock(start:start,end:end,total:total)
            check(sample.digits(at:end).replacingOccurrences(of:",",with:"") == String(format:"¥%.4f",total))
        }
        check(Cost.grouped("¥999.9999") == "¥999.9999")
        check(Cost.grouped("¥1000.0000") == "¥1,000.0000")
        check(Cost.grouped("¥1000000.0000") == "¥1,000,000.0000")
        var activeTime = 0.0
        let ticks = 3600
        for i in 1...ticks {
            let before = clock.digits(at: start.addingTimeInterval(Double(i - 1)))
            let after = clock.digits(at: start.addingTimeInterval(Double(i)))
            if before == after { continue }
            let schedule = CarrySchedule(before: Array(before.dropFirst()), after: Array(after.dropFirst()))
            activeTime += schedule.duration
        }
        let ratio = activeTime / (0.95 * Double(ticks))
        check(ratio < 0.55)
        print("\(count) motion checks, \(ticks) simulated seconds, \(String(format: "%.1f", activeTime)) s animated vs 3420 s")
    }
}
