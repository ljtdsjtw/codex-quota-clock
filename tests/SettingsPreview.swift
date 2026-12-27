import SwiftUI
import AppKit

final class Model: ObservableObject {
    @Published var applying = false
    @Published var settingsProblem: SettingsFailure?
    var next = GuardReview(saved: GuardSettings(), loaded: false)
    var unreadable = false
    var writes: [(GuardSettings, GuardSettings)] = []
    var reads = 0
    func reviewSettings(_ callback: @escaping (Result<GuardReview, Error>) -> Void) {
        reads += 1
        if unreadable {
            callback(.failure(NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "设置无法读取"])))
        } else {
            callback(.success(next))
        }
    }
    func apply(_ policy: GuardSettings, expected: GuardSettings, completion: @escaping (Bool) -> Void) {
        writes.append((policy, expected))
        applying = true
        settingsProblem = nil
        completion(false)
    }
}

@main @MainActor enum SettingsPreview {
    static let out = URL(fileURLWithPath: CommandLine.arguments[1])
    static let edition = CommandLine.arguments[2]
    static var binding: Binding<GuardDraft>!
    static var saveAction: (() -> Void)!
    static var reloadAction: (() -> Void)!
    static func hook(_ value: Binding<GuardDraft>, save: @escaping () -> Void, reload: @escaping () -> Void) {
        binding = value
        saveAction = save
        reloadAction = reload
    }
    static func save<V: View>(_ view: V, _ name: String, dark: Bool = false,
                              prepare: () -> Void = {}, verify: () -> Void = {}) throws {
        defer { binding = nil; saveAction = nil; reloadAction = nil }
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "zh_CN")).background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        _ = host.fittingSize
        prepare()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let size = host.fittingSize
        let frame = CGRect(origin: .zero, size: size)
        let panel = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.appearance = host.appearance
        panel.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        host.layoutSubtreeIfNeeded()
        var buttons = 0, inputs = 0, segments = 0
        func inspect(_ view: NSView) {
            if let control = view as? NSControl, name == "saving" {
                if control is NSButton || control is NSStepper || control is NSSwitch ||
                   control is NSSegmentedControl || (control as? NSTextField)?.isEditable == true {
                    precondition(!control.isEnabled)
                }
            }
            if view is NSButton { buttons += 1 }
            if let input = view as? NSTextField, input.isEditable { inputs += 1 }
            if let picker = view as? NSSegmentedControl {
                segments += 1
                precondition(picker.segmentCount == GuardSettings.intervals.count)
            }
            view.subviews.forEach(inspect)
        }
        inspect(host)
        if name == "off" || name == "saving" {
            precondition(buttons >= 2 && segments == 1)
            #if LOCAL_BUILD
            precondition(inputs == 0)
            #else
            precondition(inputs == 1)
            #endif
        }
        let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: image)
        precondition(!panel.isVisible && size.width <= 480 && size.height <= 550)
        try image.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(edition + "-" + name + ".png"))
        verify()
        print(edition, name, size)
    }

    static func main() throws {
        _ = NSApplication.shared
        let off = GuardReview(saved: GuardSettings(), loaded: false)
        let model = Model()
        try save(ProtectionForm(model: model, review: off), "off", verify: {
            saveAction()
            precondition(!binding.wrappedValue.canSave && model.writes.isEmpty)
        })
        #if !LOCAL_BUILD
        let on = GuardReview(saved: GuardSettings(enabled: true, threshold: 8, interval: 60), loaded: true)
        let legacy = GuardReview(saved: GuardSettings(), loaded: true)
        let missing = GuardReview(saved: on.saved, loaded: false)
        try save(ProtectionForm(model: model, review: on), "on", dark: true)
        try save(ProtectionForm(model: model, review: legacy), "legacy")
        try save(ProtectionForm(model: model, review: missing), "missing", dark: true)
        let migration = Model()
        try save(ProtectionForm(model: migration, review: legacy), "legacy-disable", prepare: {
            binding.wrappedValue.enabled = false
        }, verify: {
            precondition(binding.wrappedValue.canSave)
            saveAction()
            precondition(migration.writes.count == 1 && migration.writes[0].0 == legacy.saved &&
                         migration.writes[0].1 == legacy.saved)
        })
        precondition(GuardDraft(legacy).canSave && GuardDraft(legacy).enabled && GuardDraft(missing).canSave)
        try save(ProtectionForm(model: model, review: on), "disable", prepare: {
            binding.wrappedValue.enabled = false
        })
        try save(ProtectionForm(model: model, review: off), "enable", dark: true, prepare: {
            binding.wrappedValue.enabled = true
            binding.wrappedValue.thresholdText = "１００"
            binding.wrappedValue.interval = 300
        }, verify: { precondition(binding.wrappedValue.policy?.threshold == 100) })
        try save(ProtectionForm(model: model, review: on), "invalid", prepare: {
            binding.wrappedValue.thresholdText = "101"
        }, verify: {
            saveAction()
            precondition(model.writes.isEmpty && !binding.wrappedValue.canSave)
        })
        for loaded in [false, true] {
            for enabled in [false, true] {
                for threshold in 1...100 {
                    let saved = GuardSettings(enabled: enabled, threshold: threshold, interval: 300)
                    var d = GuardDraft(GuardReview(saved: saved, loaded: loaded))
                    precondition(d.threshold == threshold && !d.edited && d.canSave == (loaded != enabled))
                    d.enabled.toggle()
                    precondition(d.edited && d.canSave && d.review.saved == saved)
                    for interval in GuardSettings.intervals {
                        d.interval = interval
                        precondition(d.policy == GuardSettings(enabled: d.enabled, threshold: threshold, interval: interval))
                    }
                }
            }
        }
        var validation = GuardDraft(on)
        for text in ["", "0", "-3", "0.5", "100.1", "8%", "101", "1a", "一", "999999999999999999999"] {
            validation.thresholdText = text
            precondition(validation.policy == nil && !validation.canSave && validation.moveThreshold(up: true) == .ignored, text)
        }
        for n in 1...100 {
            validation.thresholdText = String(n)
            precondition(validation.moveThreshold(up: true) == .handled && validation.threshold == min(100, n + 1))
            validation.thresholdText = String(n)
            precondition(validation.moveThreshold(up: false) == .handled && validation.threshold == max(1, n - 1))
        }
        print("200 keyboard steps passed")
        print("400 state combinations, 1600 interval changes, 10 invalid thresholds passed")
        #endif
        try save(ProtectionForm(model: model, review: off), "interval", dark: true, prepare: {
            binding.wrappedValue.interval = 300
        }, verify: {
            precondition(binding.wrappedValue.edited && binding.wrappedValue.canSave)
            binding.wrappedValue.interval = 30
            precondition(!binding.wrappedValue.edited && !binding.wrappedValue.canSave)
        })
        try save(ProtectionForm(model: model, review: off), "saving", prepare: {
            binding.wrappedValue.interval = 60
            saveAction()
            saveAction()
        }, verify: {
            precondition(model.writes.count == 1 && model.writes[0].1 == off.saved &&
                         model.writes[0].0 == GuardSettings(interval: 60))
        })
        model.applying = false
        model.next = GuardReview(saved: GuardSettings(interval: 120), loaded: false)
        model.settingsProblem = .conflict
        try save(ProtectionForm(model: model, review: off), "conflict", prepare: {
            binding.wrappedValue.interval = 300
        }, verify: {
            saveAction()
            precondition(model.writes.count == 1 && model.reads == 0)
            model.unreadable = true
            reloadAction()
            precondition(binding.wrappedValue.interval == 300 && model.settingsProblem != nil)
            model.unreadable = false
            reloadAction()
            precondition(binding.wrappedValue.interval == 120 && !binding.wrappedValue.edited && model.settingsProblem == nil)
            binding.wrappedValue.interval = 60
            saveAction()
            precondition(model.writes.count == 2 && model.writes[1].1 == model.next.saved)
        })
        model.applying = false
        #if LOCAL_BUILD
        model.settingsProblem = .unavailable("请选择刷新频率")
        #else
        model.settingsProblem = .unavailable("后台响应超时")
        #endif
        try save(ProtectionForm(model: model, review: off), "error", dark: true, prepare: {
            binding.wrappedValue.interval = 120
        })
        model.settingsProblem = .conflict
        model.unreadable = true
        try save(ProtectionForm(model: model, review: off), "reload-failed", prepare: {
            binding.wrappedValue.interval = 120
            reloadAction()
        }, verify: {
            precondition(binding.wrappedValue.interval == 120 && model.settingsProblem != nil)
        })
        try save(ProtectionPanel(model: model), "read-error")
        var invalid = GuardDraft(off)
        invalid.interval = 42
        precondition(!invalid.canSave && invalid.policy == nil)
        print(edition, "read, write, stale review, conflict and duplicate-save checks passed")
    }
}
