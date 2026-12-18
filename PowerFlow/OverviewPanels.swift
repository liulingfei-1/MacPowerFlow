import Charts
import SwiftUI

enum OverviewLayout {
    static let width: CGFloat = 396
    static let inset: CGFloat = 10
    static let gap: CGFloat = 9
    static let header: CGFloat = 54
    static let flow: CGFloat = 210
    static let chart: CGFloat = 110
    static let actions: CGFloat = 50
    static let footer: CGFloat = 15
    static let height = inset * 2 + gap * 4 + header + flow + chart + actions + footer
}

struct OverviewShortcut: View {
    let section: DetailSection
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @ViewState private var hovering = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: section.symbol).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(section.tint(scheme)).frame(height: 17)
                Text(section.shortTitle).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).frame(height: OverviewLayout.actions - 6)
            .background(section.tint(scheme).opacity(hovering ? 0.12 : 0),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(section.title).onHover { hovering = $0 }
    }
}

struct MiniHistoryPanel: View {
    @ObservedObject var history: PowerHistoryStore
    @Environment(\.colorScheme) private var scheme
    @AppStorage("overviewChartMinutes") private var selectedMinutes = 15
    @ViewState private var cursor: Date?
    private let periods = [5, 15, 60]
    private var minutes: Int { periods.contains(selectedMinutes) ? selectedMinutes : 15 }

    var body: some View {
        let end = history.points.last?.timestamp ?? Date()
        let start = end.addingTimeInterval(-Double(minutes * 60))
        let plotted = historyChartPoints(history.chartPoints(since: start, until: end, targetCount: 175))
        let mint = PowerStyle.mint(scheme)
        let highlighted = cursor.flatMap { date -> HistoryChartPoint? in
            guard let next = plotted.firstIndex(where: { $0.timestamp >= date }) else { return nil }
            let right = plotted[next]
            if right.timestamp == date { return right }
            guard next > 0 else { return nil }
            let left = plotted[next - 1]
            guard left.segment == right.segment else { return nil }
            return date.timeIntervalSince(left.timestamp) < right.timestamp.timeIntervalSince(date) ? left : right
        }
        let peak = plotted.map(\.watts).max()
        let ceiling = max(10, ceil((peak ?? 10) / 10) * 10)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("整机功耗").font(.system(size: 12.5, weight: .semibold))
                if let highlighted {
                    Text(highlighted.timestamp, style: .time)
                    Text(String(format: "%.1f W", highlighted.watts)).foregroundStyle(mint)
                } else if let active = history.activeSession {
                    Label(active.name, systemImage: "record.circle").lineLimit(1).foregroundStyle(.orange)
                } else if let peak {
                    Text(String(format: "峰值 %.1f W", peak)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    ForEach(periods, id: \.self) { period in
                        Button {
                            cursor = nil
                            selectedMinutes = period
                        } label: {
                            Text(period == 60 ? "1 小时" : "\(period) 分")
                                .foregroundStyle(period == minutes ? mint : Color.secondary)
                                .fontWeight(period == minutes ? .semibold : .medium)
                                .frame(width: 43, height: 20)
                                .background(mint.opacity(period == minutes ? 0.13 : 0), in: Capsule())
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("最近 \(period) 分钟")
                            .accessibilityAddTraits(period == minutes ? .isSelected : [])
                    }
                }.padding(1).background(Color.primary.opacity(0.045), in: Capsule())
            }.lineLimit(1).monospacedDigit().frame(height: 22)
            HStack(spacing: 4) {
                Chart {
                    ForEach(plotted) { point in
                        AreaMark(x: .value("时间", point.timestamp), y: .value("功率", point.watts),
                                 series: .value("连续段", point.segment))
                            .foregroundStyle(LinearGradient(colors: [mint.opacity(0.22), mint.opacity(0.01)],
                                                             startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("时间", point.timestamp), y: .value("功率", point.watts),
                                 series: .value("连续段", point.segment)).foregroundStyle(mint)
                            .lineStyle(StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    }
                    if let highlighted {
                        RuleMark(x: .value("选中时间", highlighted.timestamp)).foregroundStyle(mint.opacity(0.5))
                        PointMark(x: .value("时间", highlighted.timestamp), y: .value("功率", highlighted.watts))
                            .foregroundStyle(mint).symbolSize(20)
                    }
                }
                .chartXScale(domain: start...end).chartYScale(domain: 0...ceiling)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(values: [0.0, ceiling / 2, ceiling]) { _ in AxisGridLine() }
                }
                .chartOverlay { proxy in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                        if case .active(let location) = phase { cursor = proxy.value(atX: location.x, as: Date.self) }
                        else { cursor = nil }
                    }
                }
                .overlay { if plotted.count < 2 { Text("等待连续功率读数…").foregroundStyle(.secondary) } }
                VStack(alignment: .trailing, spacing: 0) {
                    Text(String(format: "%.0f", ceiling))
                    Spacer()
                    Text(String(format: "%.0f", ceiling / 2))
                    Spacer()
                    Text("0")
                }.font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary).frame(width: 24)
            }.frame(height: 62)
            .accessibilityLabel("最近 \(minutes) 分钟整机功率，单位瓦。缺失时段断开。")
        }.font(.system(size: 11)).padding(.horizontal, 12)
            .frame(height: OverviewLayout.chart).powerSurface()
    }
}
