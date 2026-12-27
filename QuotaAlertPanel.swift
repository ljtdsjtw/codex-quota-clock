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

    private func level(_ label: String, _ key: WritableKeyPath<QuotaAlertRules,Int?>) -> some View {
        Picker(label,selection:setting(key)) {
            Text("关闭").tag(Int?.none)
            ForEach(QuotaAlertRules.levels,id:\.self) { percent in
                Text(percent == 0 ? "用尽时" : "剩余 \(percent)%").tag(Optional(percent))
            }
        }
        .labelsHidden()
        .accessibilityLabel(label)
        .frame(width:109)
    }

    private func option(_ label: String, _ key: WritableKeyPath<QuotaAlertRules,Bool>) -> some View {
        Toggle(label,isOn:setting(key))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .controlSize(.regular)
            .accessibilityLabel(label)
            .help(label)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("额度提醒",systemImage:"bell").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Grid(horizontalSpacing:12,verticalSpacing:13) {
                GridRow {
                    Color.clear.frame(width:0,height:0).accessibilityHidden(true)
                    Text("周额度")
                    Text("5 小时额度")
                }
                .font(.subheadline.weight(.medium))
                GridRow {
                    Text("余额提醒").gridColumnAlignment(.leading)
                    level("周额度提醒阈值",\.week)
                    level("5 小时额度提醒阈值",\.short)
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text("用尽后恢复")
                    option("周额度用尽后恢复时提醒",\.recovery.week)
                    option("5 小时额度用尽后恢复时提醒",\.recovery.short)
                }
                GridRow {
                    Text("周期重置")
                    option("周额度重置时提醒",\.renewal.week)
                    option("5 小时额度重置时提醒",\.renewal.short)
                }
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
        .padding(18).frame(width:344)
        .onAppear { alerts.refreshAccess() }
    }
}
