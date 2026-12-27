import SwiftUI
import AppKit
import os

// Only the validation build has counters. Timed runs compile the source as shipped.
#if OFFLINE_PREVIEW
@MainActor enum Counters {
    nonisolated static let rowCalls = OSAllocatedUnfairLock(initialState: 0)
    static var rows: Int { rowCalls.withLock { $0 } }
    static var builds = 0
    static var masks = 0
    static weak var stage: CALayer?

    static func reset() {
        rowCalls.withLock { $0 = 0 }
        builds = 0
        masks = 0
    }
}
#endif

@MainActor final class Ticks: ObservableObject {
    static let readings = [
        "¥123.1231", "¥123.1231", "¥123.1234", "¥123.1237", "¥123.1240",
        "¥123.1242", "¥999.9999", "¥1,000.0000", "¥1,000.0001", "¥1,000.0001"
    ]
    @Published var index = 0
}

struct AmountProbe: View {
    @ObservedObject var ticks: Ticks

    var body: some View {
        let i = ticks.index
        ImpactAmount(previous: Ticks.readings[max(0, i - 1)], amount: Ticks.readings[i],
                     tickSecond: 1_800_000_000 + i, size: 24, rounded: true)
            .fixedSize().frame(width: 248, height: 72)
            .background(Color(red: 0.08, green: 0.12, blue: 0.12))
    }
}

@main @MainActor enum AmountRuntime {
    static func cpu() -> Double {
        var t = timespec()
        precondition(clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t) == 0)
        return Double(t.tv_sec) + Double(t.tv_nsec) * 1e-9
    }

    static func pump(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(until: min(Date().addingTimeInterval(0.01), end)) }
    }

    #if OFFLINE_PREVIEW && LAYER_MOTION
    static func checkLayout() {
        let view = GlyphView(frame: NSRect(x: 0, y: 0, width: 120, height: 52))
        let window = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.contentView = view
        window.displayIfNeeded()
        defer { window.contentView = nil }
        func event(tick: Int = 11, x: CGFloat = 12, scale: CGFloat = 2) -> GlyphMotion {
            GlyphMotion(previous: "¥1", amount: "¥2", tick: tick, size: 24, rounded: true,
                        scale: scale, frames: [0: CGRect(x: x, y: 6, width: 16, height: 30)], phase: nil)
        }
        func track(_ piece: CALayer) -> CAKeyframeAnimation {
            guard let track = piece.animation(forKey: "transform") as? CAKeyframeAnimation else {
                fatalError("Missing transform after layout pass \(Counters.builds), keys \(String(describing: piece.animationKeys()))")
            }
            return track
        }
        Counters.reset()
        view.show(event())
        let first = view.layer!.sublayers!.first!
        let began = track(first).beginTime
        precondition(began > 0 && Counters.masks == 2)
        precondition(first.animation(forKey: "zPosition") != nil)
        view.show(event())
        precondition(Counters.builds == 1 && first === view.layer?.sublayers?.first)
        pump(0.02)
        view.show(event(x: 16))
        let shifted = view.layer!.sublayers!.first!
        precondition(shifted.position.x == first.position.x + 4)
        precondition(track(shifted).beginTime == began && Counters.masks == 2)
        view.show(event(scale: 1))
        let low = view.layer!.sublayers!.first!
        precondition(track(low).beginTime == began && low.contentsScale == 1 && Counters.masks == 4)
        view.show(event(tick: 12, scale: 1))
        precondition(track(view.layer!.sublayers!.first!).beginTime > began && Counters.masks == 4)
        precondition(view.hitTest(.zero) == nil && !view.isAccessibilityElement())
        view.show(nil)
        precondition((view.layer?.sublayers ?? []).isEmpty)
        print("PASS reflow, display scale, mask reuse, replacement, hit testing, teardown")
    }
    #endif

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        #if OFFLINE_PREVIEW
        if CommandLine.arguments.count == 2 {
            AmountFrames.render(to: URL(fileURLWithPath: CommandLine.arguments[1]))
            return
        }
        #endif
        let ticks = Ticks()
        let host = NSHostingView(rootView: AmountProbe(ticks: ticks))
        let rect = NSRect(origin: .zero, size: host.fittingSize)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = host
        host.frame = rect
        host.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        pump(0.4)
        #if OFFLINE_PREVIEW
        var moved = 0
        precondition(Counters.builds == 0, "Initial appearance must be still")
        #endif
        for i in 1..<Ticks.readings.count {
            #if OFFLINE_PREVIEW
            Counters.reset()
            ticks.index = i
            pump(0.115)
            let stage = Counters.stage
            let pieces = stage?.sublayers ?? []
            let tracks = pieces.flatMap { $0.animationKeys() ?? [] }.count
            let old = pieces.last
            let first = old?.presentation()?.transform.m42
            pump(0.055)
            if let first, let later = old?.presentation()?.transform.m42, abs(first - later) > 0.1 {
                moved += 1
            }
            pump(0.83)
            let remaining = stage?.sublayers?.count ?? 0
            let change = Ticks.readings[i - 1] != Ticks.readings[i]
            #if LAYER_MOTION
            precondition(remaining == 0)
            if change {
                precondition(Counters.builds > 0 && pieces.count >= 2 && tracks > 0)
            } else {
                precondition(Counters.builds == 0 && Counters.masks == 0 && pieces.isEmpty)
            }
            #else
            precondition(!change || Counters.rows > 1)
            #endif
            print(i, Counters.rows, Counters.builds, Counters.masks, pieces.count, tracks, remaining)
            #else
            let began = ProcessInfo.processInfo.systemUptime
            let before = cpu()
            ticks.index = i
            pump(1)
            let ms = (cpu() - before) * 1000
            let wall = ProcessInfo.processInfo.systemUptime - began
            print(i, String(format: "%.3f %.4f", ms, wall))
            #endif
        }
        #if OFFLINE_PREVIEW && LAYER_MOTION
        precondition(moved > 0, "No change in the presentation layer")
        print("moving", moved)
        checkLayout()
        #endif
        panel.contentView = nil
    }
}
