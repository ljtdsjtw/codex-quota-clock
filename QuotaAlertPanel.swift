import SwiftUI

struct QuotaAlertButton: View {
    @ObservedObject var alerts: QuotaAlerts
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            Label("额度提醒", systemImage:alerts.rules.enabled ? "bell.badge" : "bell")
        }
        .controlSize(.small)
        .accessibilityValue(alerts.rules.enabled ? "已开启" : "已关闭")
        .popover(isPresented:$open,arrowEdge:.bottom) { QuotaAlertPanel(alerts:alerts) }
    }
}

struct QuotaAlertPanel: View {
    @ObservedObject var alerts: QuotaAlerts
    @Environment(\.dismiss) private var dismiss

    private func setting<T>(_ key: WritableKeyPath<QuotaAlertRules,T>) -> Binding<T> {
        Binding(get:{ alerts.rules[keyPath:key] },set:{ value in
            var next = alerts.rules
            next[keyPath:key] = value
            alerts.set(next)
        })
    }

    private func row(_ label: String, _ key: WritableKeyPath<QuotaAlertRules,Int?>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Picker(label,selection:setting(key)) {
                Text("关闭").tag(Int?.none)
                ForEach(QuotaAlertRules.levels,id:\.self) { percent in
                    Text(percent == 0 ? "用尽时" : "剩余 \(percent)% 时").tag(Optional(percent))
                }
            }.labelsHidden().frame(width:145)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("额度提醒",systemImage:"bell").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Group {
                row("周额度",\.week)
                row("5 小时额度",\.short)
                Divider()
                Toggle(isOn:setting(\.recovery)) {
                    Text("额度用尽后恢复时提醒").frame(maxWidth:.infinity,alignment:.leading)
                }.toggleStyle(.switch).controlSize(.small)
            }
            .disabled(alerts.pending)
            if alerts.pending {
                Text("等待通知授权…").foregroundStyle(.secondary)
            } else if alerts.access == .denied {
                Label("在「系统设置 → 通知」中允许额度时钟发送通知",systemImage:"bell.slash")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else if alerts.failed || alerts.access == .unavailable || (alerts.rules.enabled && alerts.access == .unknown) {
                HStack {
                    Text(alerts.failed ? "上次通知发送失败" : "通知权限待确认").font(.callout)
                    Spacer()
                    Button("重新检查") { alerts.retryAccess() }.controlSize(.small)
                }
            }
        }
        .padding(18).frame(width:336)
        .onAppear { alerts.refreshAccess() }
    }
}
