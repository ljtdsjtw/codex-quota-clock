import SwiftUI

// Dragging always selects a stored observation. The time axis is proportional
// to elapsed time, even on a 23- or 25-hour local day.
private struct IntervalTrack: View {
    @Binding var range: ReadingRange
    let color: Color
    @State private var active: ReadingRange.Handle?
    private let margin: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 2 * margin)
            let start = margin + width * range.series.fraction(range.from)
            let end = margin + width * range.series.fraction(range.until)
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.2)).frame(width: width, height: 4).offset(x: margin)
                Capsule().fill(color).frame(width: max(1, end - start), height: 4).offset(x: start)
                Circle().fill(color).frame(width: 14, height: 14).offset(x: start - 7)
                Circle().fill(Color(nsColor: .windowBackgroundColor)).stroke(color, lineWidth: 2.5)
                    .frame(width: 11, height: 11).offset(x: end - 5.5)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let handle = active ?? range.handle(at: (value.startLocation.x - margin) / width)
                active = handle
                range.move(handle, to: range.series.nearest((value.location.x - margin) / width))
            }.onEnded { _ in active = nil })
        }.frame(height: 22)
        .help("拖动两端选择采样时刻")
        .accessibilityHidden(true) // Each handle also has its own accessible stepper.
    }
}

struct WeekRangePanel: View {
    let series: WeekRange
    let exporter: ReadingExport?
    @ObservedObject var store: TokenHistoryStore
    @State private var range: ReadingRange
    @State private var index: LocalMinutes?
    @State private var reading = false
    @State private var changed = false
    @Environment(\.colorScheme) private var scheme
    private var palette: QuotaPalette { QuotaPalette(scheme: scheme) }

    init(series: WeekRange, pinned: Observation?, store: TokenHistoryStore, index: LocalMinutes? = nil,
         exporter: ReadingExport? = nil) {
        self.exporter = exporter
        self.series = series
        self.store = store
        _range = State(initialValue: series.selection(pinned: pinned))
        _index = State(initialValue: index)
    }

    private func reloadMinutes() {
        guard !store.busy, store.problem == nil, let snapshot = store.history, let date = store.updated else {
            index = nil
            return
        }
        index = LocalMinutes(series: series, minutes: snapshot.minutes,
                             partial: !snapshot.issues.isEmpty, updated: date)
    }

    private func localRead() {
        if reading { store.refresh() }
        else {
            reading = true
            store.open()
        }
    }

    private func point(_ role: ReadingRange.Handle) -> some View {
        let start = role == .start
        let reading = start ? range.first : range.last
        let selection = Binding<Int>(get: { start ? range.from : range.until },
                                     set: { range.move(role, to: $0) })
        let limits = start ? 0...(range.until - 1) : (range.from + 1)...range.series.last
        let title = start ? "起点" : "终点"
        let stamp = range.stamp(reading.date)
        return HStack(spacing: 9) {
            Image(systemName: start ? "circle.fill" : "circle").font(.caption2.weight(.bold))
                .foregroundStyle(palette.accent).accessibilityHidden(true)
            Text(title).foregroundStyle(.secondary)
            Text(stamp).lineLimit(1).minimumScaleFactor(0.84)
            Spacer(minLength: 4)
            Text(pct(reading.fraction)).fontWeight(.medium)
            Stepper(title, value: selection, in: limits).labelsHidden().controlSize(.small)
                .disabled(limits.lowerBound == limits.upperBound)
                .accessibilityLabel(title + "采样时刻")
                .accessibilityValue(stamp + "，已用 " + pct(reading.fraction))
        }
    }

    @ViewBuilder private var local: some View {
        if reading && store.busy {
            HStack { ProgressView().controlSize(.small); Text("读取本机用量…") }
        } else if reading, let issue = store.problem {
            HStack { Text(issue).lineLimit(2); Spacer(); Button("重试", action: localRead) }
        } else if let index {
            switch index.subtotal(range) {
            case .tooShort:
                Text("所选时段不足一个完整分钟").foregroundStyle(.secondary)
            case .unverified:
                HStack { Text("本机记录尚未覆盖终点"); Spacer(); Button("刷新", action: localRead) }
            case .sum(let lower, let upper, let count):
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("本机 · 全部账户")
                        if index.partial { Text("部分记录").foregroundStyle(palette.marker) }
                        Spacer()
                        Text(count > 0 ? count.formatted() + " token" : "暂无记录")
                            .fontWeight(.medium).textSelection(.enabled)
                    }
                    Text(range.stamp(dateOf(lower), seconds: false) + " – " + range.stamp(dateOf(upper), seconds: false))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            Button(reading ? "重试本机用量" : "查看同期本机用量", action: localRead)
                .help("合计所选时段内完整分钟的本机 token")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("周额度已用").font(.headline)
                Spacer()
                if !changed && range.gapCount > 0 {
                    Text("含 \(range.gapCount) 段采样空档").font(.callout).foregroundStyle(palette.marker)
                }
            }
            if changed {
                HStack {
                    Text("所选读数已更新")
                    Spacer()
                    Button("重新选择") { range = series.selection(); changed = false }
                }
            } else {
                Text(range.deltaText).font(.system(size: 23, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.accent).textSelection(.enabled)
                HStack(spacing: 7) {
                    ForEach(WeekRange.Preset.allCases, id: \.self) { preset in
                        let first = range.series.start(preset)
                        Button(preset.rawValue) {
                            if let first {
                                range = ReadingRange(series: range.series, from: first, until: range.series.last)
                            }
                        }.disabled(first == nil)
                    }
                }.controlSize(.small)
                IntervalTrack(range: $range, color: palette.accent)
                point(.start)
                point(.end)
                if let exporter {
                    ReadingExportButton(exporter: exporter, range: range)
                    ReadingExportReceipt(exporter: exporter, scope: series.scope)
                }
                Divider()
                local.controlSize(.small)
            }
        }
        .padding(17).frame(width: 374, alignment: .leading)
        .monospacedDigit()
        .onAppear { if index == nil { reloadMinutes() } }
        .onDisappear { if reading { store.close() } }
        .onChange(of: store.busy) { _, busy in if !busy { reloadMinutes() } }
        .onChange(of: series.readings) { _, _ in
            if let new = range.rebased(on: series) { range = new }
            else { changed = true }
            reloadMinutes()
        }
    }
}
