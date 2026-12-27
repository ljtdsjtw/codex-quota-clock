import SwiftUI
import Combine

enum DesktopCardPlacement {
    static let size = DesktopFeeContent.cardSize

    // All coordinates are global AppKit points, including displays left of or below the primary.
    static func resolve(_ frame: NSRect, visibleFrames: [NSRect]) -> NSRect? {
        let screens = visibleFrames.filter {
            !$0.isInfinite && $0.size.width > 0 && $0.size.height > 0 &&
                $0.minX.isFinite && $0.maxX.isFinite &&
                $0.minY.isFinite && $0.maxY.isFinite
        }
        guard let first = screens.first else { return nil }
        let origin = frame.origin.x.isFinite && frame.origin.y.isFinite ? frame.origin :
            NSPoint(x: first.minX + 20, y: first.minY + 22)
        let card = NSRect(origin: origin, size: size)
        if screens.contains(where: { $0.contains(card) }) { return card }

        let fitting = screens.filter { $0.width >= size.width && $0.height >= size.height }
        var best: NSRect?
        var mostVisible: CGFloat = -1
        var leastMove = CGFloat.infinity
        for screen in fitting.isEmpty ? screens : fitting {
            let overlap = card.intersection(screen)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            let x = max(screen.minX, min(card.minX, screen.maxX - size.width))
            let y = min(screen.maxY - size.height, max(card.minY, screen.minY))
            let distance = hypot(x - card.minX, y - card.minY)
            if area > mostVisible || (area == mostVisible && distance < leastMove) {
                best = NSRect(origin: NSPoint(x: x, y: y), size: size)
                mostVisible = area
                leastMove = distance
            }
        }
        return best
    }

    @MainActor static func repair(_ panel: NSPanel, screens: [NSRect]) {
        guard let frame = resolve(panel.frame, visibleFrames: screens), frame != panel.frame else { return }
        panel.setFrame(frame, display: false)
    }

    @MainActor static func hide(_ panel: NSPanel) {
        panel.orderOut(nil)
        // Keep AppKit's autosaved frame but release model, timeline and power observers.
        panel.contentView = nil
    }
}

@MainActor final class QuotaAppDelegate: NSObject, NSApplicationDelegate {
    private var desktopWindow: NSPanel?
    private var feeController: AnyCancellable?

    private var placementController: AnyCancellable?
    private var pendingRepair: DispatchWorkItem?

    func attach(model: Model) {
        guard feeController == nil else { return }
        let prefs = UserDefaults.standard
        prefs.register(defaults: ["showDesktopFee": true])
        feeController = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .map { _ in prefs.bool(forKey: "showDesktopFee") }
            .prepend(prefs.bool(forKey: "showDesktopFee"))
            .removeDuplicates()
            .sink { [weak self] show in self?.setCard(show, model: model) }
    }

    private func setCard(_ show: Bool, model: Model) {
        guard show else {
            placementController = nil
            pendingRepair?.cancel()
            pendingRepair = nil
            if let desktopWindow { DesktopCardPlacement.hide(desktopWindow) }
            return
        }
        let panel = desktopWindow ?? makePanel()
        desktopWindow = panel
        panel.contentView = NSHostingView(rootView: DesktopFeeCard(model: model))
        DesktopCardPlacement.repair(panel, screens: NSScreen.screens.map(\.visibleFrame))
        panel.orderFrontRegardless()
        let center = NotificationCenter.default
        placementController = center.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .merge(with: center.publisher(for: NSWindow.didMoveNotification, object: panel),
                   center.publisher(for: NSWindow.didChangeScreenNotification, object: panel))
            .sink { [weak self] _ in self?.scheduleRepair() }
    }

    private func scheduleRepair() {
        pendingRepair?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let panel = self.desktopWindow, panel.isVisible else { return }
            // A drag can pause at a seam. Never fight AppKit for the window mid-drag.
            if NSEvent.pressedMouseButtons & 1 != 0 {
                self.scheduleRepair()
                return
            }
            self.pendingRepair = nil
            DesktopCardPlacement.repair(panel, screens: NSScreen.screens.map(\.visibleFrame))
        }
        pendingRepair = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func makePanel() -> NSPanel {
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: DesktopCardPlacement.size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "桌面实时金额卡"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isFloatingPanel = false
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if let area = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: area.minX + 20, y: area.minY + 22))
        }
        // Setting the name may restore a location from a previous display configuration.
        window.setFrameAutosaveName("QuotaDesktopFee")
        return window
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MenuControls: View {
    @ObservedObject var model: Model
    @Environment(\.openWindow) private var openWindow
    @Binding var display: MenuDisplay
    @AppStorage("weeklyBudgetReserve") private var reserve = 5
    var body: some View {
        let budget = model.menuBudget(display, reserve:reserve)
        let summary = model.menuSummary(using:budget)
        Text(summary).accessibilityLabel(summary.replacingOccurrences(of:"<",with:"小于").replacingOccurrences(of:">",with:"大于"))
        if let budget {
            Text(budget.menuDetail)
                .accessibilityLabel(budget.menuDetail.replacingOccurrences(of:"<",with:"小于"))
        }
        if let p = model.shortPace {
            Text((model.stale ? "5 小时上次剩余 " : "5 小时剩余 ") + pct(p.quotaLeft) +
                 "  ·  " + durationText(p.remaining) + "后重置")
        }
        if let date = model.updated { Text("上次同步 " + syncStamp(date, at: model.now)) }
        Divider()
        Button("打开额度面板") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "quota")
        }
        Button("立即刷新") { model.refresh() }.disabled(model.fetching || model.applying)
        Menu("菜单栏显示") {
            Picker("菜单栏显示", selection: $display) {
                ForEach(MenuDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.inline).labelsHidden()
        }
        Divider()
        Button("退出额度时钟") { NSApp.terminate(nil) }
    }
}

#if !OFFLINE_PREVIEW
@main
enum QuotaEntryPoint {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.contains("--quota-json") {
            exit(QuotaReport.run(arguments))
        }
        switch arguments.first {
        case "--version":
            let bundle = Bundle.main
            let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "QuotaClock"
            let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
            print(name, version)
        case "--quota-feed":
            #if !LOCAL_BUILD
            QuotaFeed.run()
            #else
            exit(64)
            #endif
        default:
            QuotaClock.main()
        }
    }
}

struct QuotaClock: App {
    @NSApplicationDelegateAdaptor(QuotaAppDelegate.self) private var delegate
    @AppStorage("menuDisplay") private var display = MenuDisplay.standard
    @AppStorage("showMenuBarQuota") private var showMenuBarQuota = true
    @AppStorage("showDesktopFee") private var showDesktopFee = true
    @StateObject private var model: Model
    @StateObject private var apiCredits: APICreditStore
    init() {
        let source = Model()
        _model = StateObject(wrappedValue: source)
        source.start()
        let credits = APICreditStore()
        _apiCredits = StateObject(wrappedValue: credits)
        credits.start()
    }
    var body: some Scene {
        Window("Codex 额度时钟", id: "quota") {
            ClockViewport {
                Panel(model: model, apiCredits: apiCredits, showMenuBarQuota: $showMenuBarQuota, showDesktopFee: $showDesktopFee)
            }
            .onAppear { delegate.attach(model: model) }
        }
            .windowResizability(.contentSize)
            .windowStyle(.hiddenTitleBar)
        MenuBarExtra(isInserted: $showMenuBarQuota) {
            MenuControls(model: model, display: $display)
        } label: {
            MenuReadout(model: model, display: display)
        }
    }
}
#endif
