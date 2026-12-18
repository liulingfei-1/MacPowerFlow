import AppKit
import SwiftUI

struct ApplicationActivityView: View {
    let snapshot: SystemInsightsSnapshot?
    @ViewState private var query = ""
    @ViewState private var order: ApplicationInsight.Sort = .energy
    @ViewState private var expanded = false
    @ViewState private var selected: ApplicationInsight?
    @ViewState private var message: String?
    @ViewState private var frozen: SystemInsightsSnapshot?
    @ViewState private var hovering = false
    @ViewState private var pinned: [ApplicationIdentity] = []
    @Environment(\.colorScheme) private var scheme

    private var tint: Color { PowerStyle.mint(scheme) }

    var body: some View {
        let source = frozen ?? snapshot
        let applications = source?.applications ?? []
        let hasEnergy = applications.contains { $0.estimatedCPUWatts != nil }
        let sort: ApplicationInsight.Sort = !hasEnergy && order == .energy ? .cpu : order
        let ranked = ApplicationInsight.ranked(applications, by: sort, query: query)
        let rows = hovering && !pinned.isEmpty ? ranked.sorted {
            (pinned.firstIndex(of: $0.id) ?? Int.max) < (pinned.firstIndex(of: $1.id) ?? Int.max)
        } : ranked
        let shown = (expanded || !query.isEmpty) ? rows.count : min(6, rows.count)
        let interval = applications.compactMap(\.interval).first
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Label("应用排行", systemImage: "square.grid.2x2.fill").font(.headline)
                Spacer(minLength: 4)
                if frozen != nil {
                    Text("已暂停").font(.caption).foregroundStyle(.orange)
                } else if let interval {
                    Text(String(format: "最近 %.1f 秒", interval)).font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    frozen = frozen == nil ? snapshot : nil
                } label: {
                    Image(systemName: frozen == nil ? "pause.circle" : "play.circle").font(.system(size: 15))
                }.buttonStyle(.plain).disabled(interval == nil)
                    .help(frozen == nil ? "暂停排行显示" : "恢复实时排行")
                    .accessibilityLabel(frozen == nil ? "暂停排行显示" : "恢复实时排行")
                Picker("排序", selection: Binding(get: { sort }, set: { order = $0 })) {
                    ForEach(ApplicationInsight.Sort.allCases, id: \.self) { option in
                        if hasEnergy || option != .energy { Text(option.rawValue).tag(option) }
                    }
                }.labelsHidden().frame(width: 105).accessibilityLabel("排行依据")
            }
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索应用名称或 PID", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空搜索")
                }
            }.padding(.horizontal, 9).padding(.vertical, 6)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            if source?.applications == nil {
                Text("正在读取应用活动…").foregroundStyle(.secondary)
            } else if rows.isEmpty {
                Text(query.isEmpty ? "暂时没有可读取的应用" : "没有匹配的应用").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Text("应用").frame(maxWidth: .infinity, alignment: .leading)
                    Text("进程").frame(width: 34, alignment: .trailing)
                    Text("CPU 占用").frame(width: 69, alignment: .trailing)
                    Text("CPU 功率").frame(width: 85, alignment: .trailing)
                    Color.clear.frame(width: 42, height: 1)
                }.font(.caption).foregroundStyle(.secondary)
                let peak = rows.map { value($0, sort: sort) }.max() ?? 0
                VStack(spacing: 2) {
                    ForEach(rows.prefix(shown)) { app in
                        appRow(app, fraction: peak > 0 ? value(app, sort: sort) / peak : 0)
                    }
                }
                .onHover { inside in
                    if inside && !hovering { pinned = rows.map(\.id) }
                    hovering = inside
                }
                .onChange(of: order) { _ in pinned.removeAll() }
                .onChange(of: query) { _ in pinned.removeAll() }
                if query.isEmpty && rows.count > 6 {
                    Button {
                        expanded.toggle()
                    } label: {
                        Label(expanded ? "收起" : "查看全部 \(rows.count) 个应用",
                              systemImage: expanded ? "chevron.up" : "chevron.down")
                    }.buttonStyle(.plain).foregroundStyle(tint)
                }
                if let message {
                    HStack {
                        Text(message).foregroundStyle(.secondary)
                        Spacer()
                        Button("知道了") { self.message = nil }.buttonStyle(.plain).foregroundStyle(tint)
                    }
                }
                Text(interval == nil ? "正在建立采样基线，等待下一次读数。" :
                        hasEnergy ? "含可识别的子进程。单核满载为 100%。功率为 CPU 时段均值，* 表示仅覆盖部分进程。" :
                        "未获得 CPU 能量计数。单核满载为 100%，* 表示仅覆盖部分进程。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert("退出“\(selected?.name ?? "")”？",
               isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
               presenting: selected) { application in
            Button("取消", role: .cancel) {}
            Button("请求退出", role: .destructive) {
                message = application.id.requestQuit()
                    ? "已请求“\(application.name)”退出。请留意应用的保存提示。"
                    : "无法请求退出。应用可能已关闭、重启或拒绝请求。"
            }
        } message: { application in
            Text("请先保存工作。将向“\(application.name)”（PID \(application.id.pid)）发送正常退出请求。")
        }
    }

    private func value(_ app: ApplicationInsight, sort: ApplicationInsight.Sort) -> Double {
        switch sort {
        case .cpu: app.cpuPercent ?? 0
        case .energy: app.estimatedCPUWatts ?? 0
        case .name: 0
        }
    }

    private func watts(_ value: Double) -> String {
        if value == 0 { return "0 W" }
        if value < 0.001 { return "<1 mW" }
        if value < 0.1 { return String(format: "%.0f mW", value * 1_000) }
        return String(format: "%.2f W", value)
    }

    private func energy(_ value: Double) -> String {
        if value >= 1000 { return String(format: "%.2f J", value / 1000) }
        if value > 0 && value < 0.1 { return "<0.1 mJ" }
        return String(format: "%.1f mJ", value)
    }

    private func appRow(_ app: ApplicationInsight, fraction: Double) -> some View {
        let partialCPU = app.cpuCount < app.processCount ? "*" : ""
        let partialEnergy = app.energyCount < app.processCount ? "*" : ""
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                ApplicationIcon(identity: app.id)
                Text(app.name).lineLimit(1).truncationMode(.tail)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .help("\(app.name) · PID \(app.id.pid)\n\(app.id.bundleID)")
            Text("\(app.processCount)").foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
            Text(app.cpuPercent.map { String(format: "%.1f%%", $0) + partialCPU } ?? "—")
                .frame(width: 69, alignment: .trailing).help("CPU 占用覆盖 \(app.cpuCount) / \(app.processCount) 个进程")
            Text(app.estimatedCPUWatts.map { watts($0) + partialEnergy } ?? "—")
                .frame(width: 85, alignment: .trailing)
                .help("CPU 能耗 \(app.energyMillijoules.map(energy) ?? "—")，覆盖 \(app.energyCount) / \(app.processCount) 个进程")
            if app.id.canRequestQuit {
                Button("退出…") { selected = app }.controlSize(.small)
                    .accessibilityLabel("退出\(app.name)").frame(width: 42)
            } else {
                Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 42)
                    .help("受保护的应用")
            }
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            .padding(.vertical, 4)
            .background {
                if fraction > 0 {
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.11))
                            .frame(width: max(2, (proxy.size.width - 48) * fraction))
                    }
                }
            }
    }
}

private struct ApplicationIcon: View {
    let identity: ApplicationIdentity
    @ViewState private var icon: NSImage?
    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable() }
            else { Image(systemName: "app").resizable().foregroundStyle(.secondary) }
        }
        .frame(width: 23, height: 23)
        .accessibilityHidden(true)
        .task(id: identity) { icon = NSWorkspace.shared.icon(forFile: identity.bundlePath) }
    }
}
