import SwiftUI

struct GuardReview {
    let saved: GuardSettings
    let loaded: Bool
    var initial: GuardSettings {
        var result = saved
        if loaded { result.enabled = true }
        return result
    }
}

struct ProtectionPanel: View {
    @ObservedObject var model: Model
    @State private var review: GuardReview?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private func load() {
        problem = nil
        model.reviewSettings { result in
            switch result {
            case .success(let value): review = value
            case .failure(let issue): problem = issue.localizedDescription
            }
        }
    }

    var body: some View {
        Group {
            if let review {
                ProtectionForm(model: model, review: review)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    Text(Protection.title).font(.title2.bold())
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle").font(.callout)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    else { ProgressView("读取设置…").controlSize(.small) }
                    HStack {
                        Spacer()
                        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                        if problem != nil { Button("重试", action: load).keyboardShortcut(.defaultAction) }
                    }
                }.padding(22).frame(width: 400)
            }
        }.onAppear(perform: load)
    }
}

// The saved policy and the loaded service can differ after an upgrade or
// interrupted save. Submit the original policy for the controller's check.
struct GuardDraft {
    let review: GuardReview
    var interval: Int
    #if !LOCAL_BUILD
    var enabled: Bool
    var thresholdText: String
    var threshold: Int? {
        let raw = thresholdText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...3).contains(raw.count),
              raw.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) else { return nil }
        let value = raw.reduce(0) { $0 * 10 + ($1.wholeNumberValue ?? 0) }
        return (1...100).contains(value) ? value : nil
    }
    mutating func moveThreshold(up: Bool) -> KeyPress.Result {
        guard let threshold else { return .ignored }
        thresholdText = String(min(100, max(1, threshold + (up ? 1 : -1))))
        return .handled
    }

    var service: String {
        switch (review.saved.enabled, review.loaded) {
        case (true, true): return "后台已加载"
        case (false, false): return "保护已关闭"
        case (true, false): return "后台未启动"
        case (false, true): return "旧版后台已加载"
        }
    }

    var effect: String {
        if !enabled {
            return review.loaded ? "保存后停用后台，额度时钟打开时仍会刷新。" : "额度时钟打开时按此间隔刷新。"
        }
        if !review.loaded { return "保存后开始检查，登录时自动启动。退出额度时钟后仍会检查。" }
        if !review.saved.enabled { return "保存后更新旧版后台。登录时自动启动，退出额度时钟后仍会检查。" }
        return "后台随登录启动，退出额度时钟后仍会检查。"
    }
    #endif

    init(_ review: GuardReview) {
        self.review = review
        interval = review.saved.interval
        #if !LOCAL_BUILD
        enabled = review.initial.enabled
        thresholdText = String(review.saved.threshold)
        #endif
    }

    var policy: GuardSettings? {
        guard GuardSettings.intervals.contains(interval) else { return nil }
        var result = review.saved
        result.interval = interval
        #if !LOCAL_BUILD
        guard let threshold else { return nil }
        result.enabled = enabled
        result.threshold = threshold
        #endif
        return result
    }

    var edited: Bool {
        #if LOCAL_BUILD
        return interval != review.saved.interval
        #else
        return policy != review.initial
        #endif
    }

    var canSave: Bool {
        guard let policy else { return false }
        #if LOCAL_BUILD
        return policy.interval != review.saved.interval
        #else
        return policy != review.saved || policy.enabled != review.loaded
        #endif
    }

    var prior: String {
        let interval = refreshIntervalText(review.saved.interval)
        #if LOCAL_BUILD
        return "原间隔 " + interval
        #else
        return (review.saved.enabled ? "原设置  开启" : "原设置  关闭")
            + " · 低于 \(review.saved.threshold)% · " + interval
        #endif
    }

    var saveTitle: String {
        #if !LOCAL_BUILD
        if review.loaded && !enabled { return "保存并停用后台" }
        if !review.loaded && enabled { return "保存并启动后台" }
        if review.loaded && !review.saved.enabled { return "保存并更新后台" }
        #endif
        return "保存"
    }
}

struct ProtectionForm: View {
    @ObservedObject var model: Model
    @State private var draft: GuardDraft
    @State private var reading = false
    @State private var readProblem: String?
    @Environment(\.dismiss) private var dismiss
    #if !LOCAL_BUILD
    @FocusState private var editingThreshold: Bool
    #endif

    init(model: Model, review: GuardReview) {
        self.model = model
        _draft = State(initialValue: GuardDraft(review))
    }

    private var busy: Bool { reading || model.applying }
    private var conflict: Bool { model.settingsProblem == .conflict }

    private func reload() {
        guard !busy else { return }
        reading = true
        readProblem = nil
        model.reviewSettings { result in
            reading = false
            switch result {
            case .success(let review):
                draft = GuardDraft(review)
                model.settingsProblem = nil
            case .failure(let error): readProblem = error.localizedDescription
            }
        }
    }

    private func save() {
        guard !busy, !conflict, draft.canSave, let policy = draft.policy else { return }
        readProblem = nil
        model.apply(policy, expected: draft.review.saved) { saved in if saved { dismiss() } }
    }

    #if !LOCAL_BUILD
    private var protection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自动断开本机 Codex 对话").font(.headline)
                Spacer()
                Toggle("自动断开本机 Codex 对话", isOn: $draft.enabled)
                    .labelsHidden().toggleStyle(.switch)
            }
            HStack {
                Text("周额度剩余低于")
                Spacer()
                TextField("1–100", text: $draft.thresholdText)
                    .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 62)
                    .focused($editingThreshold).onSubmit { editingThreshold = false }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                        guard key.modifiers.intersection([.command, .option, .control, .shift]).isEmpty,
                              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
                        else { return .ignored }
                        return draft.moveThreshold(up: key.key == .upArrow)
                    }
                    .accessibilityLabel("周剩余额度阈值，百分比")
                Text("%")
                Stepper("调整阈值", value: Binding(get: { draft.threshold ?? draft.review.saved.threshold },
                                                set: { draft.thresholdText = String($0) }), in: 1...100)
                    .labelsHidden()
                    .accessibilityValue(draft.threshold.map { "\($0)%" } ?? "无效")
                    .disabled(draft.threshold == nil)
            }
            if let value = draft.threshold {
                Text("剩余 \(value)% 时继续。低于 \(value)% 时，每个账户每周只断开一次。断开后可重开 Codex。")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                Label("请输入 1 到 100 的整数", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.primary)
            }
        }
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(Protection.title).font(.title2.bold())
                Spacer()
                #if !LOCAL_BUILD
                if model.settingsProblem == nil && !model.applying {
                    Text((draft.edited ? "当前 · " : "") + draft.service).font(.callout).foregroundStyle(.secondary)
                }
                #endif
            }
            #if !LOCAL_BUILD
            protection
            Divider()
            #endif
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("刷新间隔")
                    Spacer()
                    Picker("刷新间隔", selection: $draft.interval) {
                        ForEach(GuardSettings.intervals, id: \.self) { seconds in
                            Text(refreshIntervalText(seconds)).tag(seconds)
                        }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                #if !LOCAL_BUILD
                Text(draft.effect).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                #endif
            }
            if let issue = model.settingsProblem {
                VStack(alignment: .leading, spacing: 7) {
                    Label(issue.localizedDescription, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if let readProblem { Text(readProblem).textSelection(.enabled) }
                    HStack {
                        Button(reading ? "读取中…" : "载入最新值", action: reload)
                        Text("替换当前修改").foregroundStyle(.secondary)
                    }
                }.font(.callout)
            }
            HStack(spacing: 10) {
                if draft.edited && !model.applying {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("未保存").font(.callout.weight(.medium))
                        Text(draft.prior).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.applying ? "保存中…" : draft.saveTitle, action: save)
                    #if LOCAL_BUILD
                    .keyboardShortcut(.defaultAction)
                    #else
                    .keyboardShortcut(editingThreshold ? nil : .defaultAction)
                    #endif
                    .disabled(conflict || !draft.canSave)
            }
        }
        .padding(22).frame(width: 438).disabled(busy)
        .interactiveDismissDisabled(busy)
    }
}
