import SwiftUI

// Run only with --native. This process owns one temporary menu extra. It
// inspects its own AppKit controls and never reads another app's UI.
@MainActor final class MenuProbe: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            let readings: [(String, Double, Double, Double)] = [
                ("ahead", 78, 0.50, 0), ("behind", 24, 0.65, 0),
                ("time", 24, 0.25, 0), ("tied", 50, 0.50, 0),
                ("decimal", 48.6, 0.60, 0), ("almost", 0.01, 0.05, 0),
                ("full", 100, 0.98, 0), ("stale", 24, 0.25, 1800),
                ("spent", 0, 0.50, 0), ("resumed", 78, 0.50, 0)
            ]
            let model = Model.shared
            var previous: Data?
            for (key, left, time, age) in readings {
                model.read(left, time, age)
                let title = MenuDisplay.standard.text(week: model.visibleWeek, short: model.shortPace, stale: model.stale)
                let spoken = model.menuAccessibility(.standard)
                var captured = false
                for attempt in 0..<30 {
                    try await Task.sleep(for: .milliseconds(attempt == 0 ? 150 : 50))
                    let buttons = NSApp.windows.compactMap { $0.contentView }.compactMap { Self.button(in: $0) }
                    guard buttons.count == 1, let button = buttons.first, button.title == title,
                          let extras = NSApp.accessibilityExtrasMenuBar() as? NSAccessibilityProtocol,
                          let items = extras.accessibilityChildren(), items.count == 1,
                          let item = items.first as? NSAccessibilityProtocol,
                          item.accessibilityRole() == .menuBarItem,
                          item.accessibilityTitle() == title else { continue }
                    let icon = button.image
                    let matches = item.accessibilityLabel() == spoken
                    #if !LEGACY
                    guard matches else { continue }
                    if let meter = model.menuMeter(.standard, resetWhenEmpty: true) {
                        guard let icon, icon.isTemplate, let pixels = icon.tiffRepresentation,
                              pixels == WeekSymbol(meter).image.tiffRepresentation else { continue }
                        if key == "time" { precondition(previous != pixels) }
                        previous = pixels
                    } else {
                        guard icon == nil else { continue }
                    }
                    #endif
                    print(key, Int(button.bounds.width.rounded()), matches ? "full" : "short",
                          Int(icon?.size.width ?? 0), title)
                    captured = true
                    break
                }
                precondition(captured, "Missing menu extra, mismatched image or incomplete accessibility label")
            }
            NSApp.terminate(nil)
        }
    }

    static func button(in view: NSView) -> NSStatusBarButton? {
        if let item = view as? NSStatusBarButton { return item }
        for child in view.subviews {
            if let result = button(in: child) { return result }
        }
        return nil
    }
}

@main @MainActor struct MeterStatus: App {
    @NSApplicationDelegateAdaptor(MenuProbe.self) var delegate
    var body: some Scene {
        MenuBarExtra {
            Text("额度预览")
        } label: {
            MenuReadout(model: Model.shared, display: .standard)
        }
    }
}
