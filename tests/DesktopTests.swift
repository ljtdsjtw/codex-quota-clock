import SwiftUI
import AppKit

@main @MainActor
enum DesktopTests {
    static var count = 0
    static func check(_ passed: Bool, line: Int = #line) {
        precondition(passed, "DesktopTests.swift line \(line)")
        count += 1
    }

    static func geometry() {
        let laptop = NSRect(x: 0, y: 40, width: 1440, height: 838)
        let external = NSRect(x: 1440, y: 0, width: 1920, height: 1040)
        let left = NSRect(x: -1920, y: -105, width: 1920, height: 1048)
        let lower = NSRect(x: 12, y: -974, width: 1280, height: 940)
        let compact = NSRect(x: 64, y: 20, width: 1024, height: 700)
        func card(_ x: CGFloat, _ y: CGFloat) -> NSRect {
            NSRect(origin: NSPoint(x: x, y: y), size: DesktopCardPlacement.size)
        }
        let saved = card(2430, 80)
        check(!saved.intersects(laptop))
        check(DesktopCardPlacement.resolve(saved, visibleFrames: [laptop, external]) == saved)
        let recovered = DesktopCardPlacement.resolve(saved, visibleFrames: [laptop])!
        check(recovered == card(1222, 80))
        check(DesktopCardPlacement.resolve(recovered, visibleFrames: [laptop, external]) == recovered)
        check(DesktopCardPlacement.resolve(card(-1470.5, -81), visibleFrames: [laptop, left]) == card(-1470.5, -81))
        check(DesktopCardPlacement.resolve(card(500, -293.5), visibleFrames: [laptop, lower]) == card(500, -293.5))
        check(DesktopCardPlacement.resolve(card(1400, 75), visibleFrames: [laptop, external]) == card(1440, 75))
        check(DesktopCardPlacement.resolve(card(1240, 75), visibleFrames: [external, laptop]) == card(1222, 75))
        check(DesktopCardPlacement.resolve(card(1200, 720), visibleFrames: [compact]) == card(870, 604))
        check(DesktopCardPlacement.resolve(card(-120, 0), visibleFrames: [compact]) == card(64, 20))
        check(DesktopCardPlacement.resolve(card(500, -1600), visibleFrames: [laptop, lower]) == card(500, -974))
        check(DesktopCardPlacement.resolve(saved, visibleFrames: []) == nil)
        check(DesktopCardPlacement.resolve(saved, visibleFrames: [.zero, .null, .infinite, NSRect(x: 0, y: 0, width: 1280, height: -720)]) == nil)
        check(DesktopCardPlacement.resolve(card(.nan, 1), visibleFrames: [laptop]) == card(20, 62))
        check(DesktopCardPlacement.resolve(NSRect(x: 21, y: 63, width: 400, height: 700), visibleFrames: [laptop]) == card(21, 63))
        let tiny = NSRect(x: 0, y: 0, width: 132, height: 90)
        check(DesktopCardPlacement.resolve(saved, visibleFrames: [tiny]) == card(0, -26))
        for screens in [[laptop], [left, laptop, external], [compact, lower], [external, lower], [tiny, compact]] {
            for x in stride(from: -2500, through: 3700, by: 157) {
                for y in stride(from: -1600, through: 1600, by: 117) {
                    let original = card(CGFloat(x) + 0.25, CGFloat(y) + 0.5)
                    let placed = DesktopCardPlacement.resolve(original, visibleFrames: screens)!
                    check(screens.contains { $0.contains(placed) })
                    check(placed.size == DesktopCardPlacement.size)
                    check(DesktopCardPlacement.resolve(placed, visibleFrames: screens) == placed)
                    if screens.contains(where: { $0.contains(original) }) { check(placed == original) }
                }
            }
        }
        print(count, "geometry assertions")
    }

    static func mainWindow() {
        let screen = NSRect(x:0,y:0,width:1470,height:918)
        let second = NSRect(x:-1440,y:-100,width:1440,height:818)
        func fit(_ r: NSRect,_ screens: [NSRect]) -> NSRect? {
            WindowPlacement.resolve(r,size:r.size,visibleFrames:screens)
        }
        let old = NSRect(x:8,y:-38,width:485,height:636)
        check(fit(old,[screen]) == NSRect(x:8,y:0,width:485,height:636))
        let left = NSRect(x:-690,y:-38,width:485,height:636)
        check(fit(left,[screen,second]) == left)
        check(fit(left,[screen]) == NSRect(x:0,y:0,width:485,height:636))
        check(fit(.zero,[screen]) == nil)
        check(fit(old,[]) == nil)
        for h in stride(from:320,through:900,by:20) {
            for x in stride(from:-2200,through:2000,by:125) {
                for y in [-140,0,420,945] {
                    let rect = NSRect(x:x,y:y,width:485,height:h)
                    let moved = fit(rect,[screen,second])!
                    check(screen.contains(moved) || second.contains(moved))
                    check(moved.size == rect.size && fit(moved,[second,screen]) == moved)
                }
            }
        }
        // Use a hidden, unsaved window so the production probe receives
        // real AppKit attach and resize events without moving the user's UI.
        guard let area = NSScreen.main?.visibleFrame, area.width > 500, area.height > 440 else { return }
        let box = NSRect(x:area.minX+8,y:area.minY-38,width:485,height:min(636,area.height-40))
        let window = NSWindow(contentRect:box,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        window.contentView = NSHostingView(rootView:ClockViewport { Color.clear.frame(height:360) })
        window.contentView?.layoutSubtreeIfNeeded()
        window.setFrame(box,display:false)
        for height in [box.height,box.height-24] {
            window.setFrame(NSRect(x:box.minX,y:box.minY,width:box.width,height:height),display:false)
            let limit = Date(timeIntervalSinceNow:2)
            while !area.contains(window.frame) && Date() < limit {
                RunLoop.main.run(until:Date(timeIntervalSinceNow:0.04))
            }
            check(area.contains(window.frame))
            check(!window.isVisible && window.frameAutosaveName.isEmpty)
        }
        print("Main window placement and resize checks passed")
    }

    static func card(_ used: Double, _ monthly: Double, _ status: WeekStatus, ac: Bool) -> DesktopFeeContent {
        let now = Date(timeIntervalSince1970: 1800000000)
        let week = QuotaWindow(usedPercent: used, windowDurationMins: 10080, resetsAt: 1800000005)
        return DesktopFeeContent(clock: week.feeClock(monthly: monthly), pace: week.progress(at: now),
                                 status: status, stale: status == .outdated, onAC: ac, now: now)
    }

    static func lifecycle() {
        let screen = NSRect(x: 0, y: 40, width: 1440, height: 838)
        let frame = NSRect(x: 2430, y: 80, width: 218, height: 116)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // No autosave name, orderFront, preferences or real display enumeration.
        check(panel.frameAutosaveName.isEmpty && !panel.isVisible)
        panel.setFrame(frame, display: false)
        DesktopCardPlacement.repair(panel, screens: [screen])
        let corrected = panel.frame
        check(screen.contains(corrected))
        for _ in 0..<5 {
            weak var oldView: NSView?
            autoreleasepool {
                let sample = NSHostingView(rootView: card(25, 690, .available, ac: true))
                oldView = sample
                panel.contentView = sample
                sample.layoutSubtreeIfNeeded()
                check(panel.frame == corrected)
                DesktopCardPlacement.hide(panel)
            }
            check(!panel.isVisible && panel.contentView == nil && panel.frame == corrected)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            check(oldView == nil)
        }
    }

    static func preview(_ view: some View, name: String, dark: Bool = false) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(!window.isVisible)
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let out = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        try rep.representation(using: .png, properties: [:])!.write(to: out)
        print(name, host.frame.size)
        DesktopCardPlacement.hide(window)
    }

    static func main() throws {
        geometry()
        MotionTests.run()
        _ = NSApplication.shared
        mainWindow()
        lifecycle()
        let large = card(99.99, 1000000, .outdated, ac: false)
        check(large.weekMeter == nil && !large.spoken.contains("均匀进度"))
        let fresh = card(25,690,.available,ac:true)
        check(fresh.weekMeter?.balance == 0.75 && fresh.spoken.contains("本周时间剩余 小于0.1%"))
        check(fresh.spoken.contains("比均匀进度多 75 个百分点"))
        check(card(90,690,.available,ac:false).weekMeter != nil)
        check(card(90,690,.expired,ac:false).weekMeter == nil)
        check(large.spoken.contains("上次剩余 小于0.1%") && large.spoken.contains("电池供电"))
        check(card(0.01, 690, .available, ac: true).spoken.contains("大于99.9%"))
        check(card(20, 690, .expired, ac: false).spoken == WeekStatus.expired.title)
        for dark in [false, true] {
            let samples = Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow { card(25, 690, .available, ac: true); large }
                GridRow { card(0.01, 99999, .available, ac: false); card(100, 0, .available, ac: true) }
                GridRow { card(80, 690, .expired, ac: false); card(0, 690, .empty, ac: true) }
            }.padding(12).background(dark ? Color.black : Color.white)
            try preview(samples, name: dark ? "dark" : "light", dark: dark)
        }
        let totals = [159.2307, 999.9999, 999.99999, 1000, 9999.9999, 10000, Cost.weekly(99999), 100000, Cost.weekly(1000000)]
        let width = DesktopFeeContent.cardSize.width - 2 * DesktopFeeContent.inset
        func digits(_ total: Double) -> some View {
            let clock = FeeClock(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 604800), total: total)
            let value = clock.digits(at: clock.end)
            return ImpactAmount(previous: value, amount: value, tickSecond: 1800000000,
                                size: DesktopFeeContent.amountSize(for: clock), rounded: true).fixedSize()
        }
        for total in totals {
            let host = NSHostingView(rootView: digits(total))
            print("animated width", total, host.fittingSize)
            check(host.fittingSize.width > 0 && host.fittingSize.width <= width - 3)
        }
        let rows = VStack(alignment: .leading) {
            ForEach([totals[0], totals[4], totals[6], totals[8]], id: \.self) { total in
                digits(total).frame(width: width, alignment: .leading)
            }
        }.padding(DesktopFeeContent.inset).background(Color(red: 0.055, green: 0.18, blue: 0.18))
        try preview(rows, name: "digits")
        let carry = VStack(alignment:.leading,spacing:6) {
            ForEach([0.0,0.25,0.5,0.654,0.72,1.0],id:\.self) { phase in
                HStack {
                    Text(String(format:"%.2f",phase)).monospacedDigit().foregroundStyle(.white)
                    ImpactAmount(previous:"¥999.9999",amount:"¥1,000.0000",tickSecond:1,
                                 size:24,rounded:true,previewPhase:phase).fixedSize()
                        .frame(width:width,alignment:.leading)
                }
            }
        }.padding(14).background(Color(red:0.055,green:0.18,blue:0.18))
        try preview(carry,name:"carry")
        print(count, "total placement and lifecycle checks")
    }
}
