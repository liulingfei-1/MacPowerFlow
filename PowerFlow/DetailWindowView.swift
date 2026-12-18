import AppKit
import Charts
import Combine
import SwiftUI

nonisolated enum DetailSection: String, CaseIterable, Identifiable {
    case activity, history, battery, cooling, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .activity: "应用与活动"
        case .history: "历史与任务"
        case .battery: "电池与供电"
        case .cooling: "风扇与散热"
        case .settings: "设置与节能"
        }
    }
    var shortTitle: String {
        switch self {
        case .activity: "应用排行"
        case .history: "功耗历史"
        case .battery: "电池供电"
        case .cooling: "风扇散热"
        case .settings: "设置"
        }
    }
    var symbol: String {
        switch self {
        case .activity: "square.grid.2x2.fill"
        case .history: "chart.xyaxis.line"
        case .battery: "battery.75percent"
        case .cooling: "fanblades"
        case .settings: "gearshape"
        }
    }
}

@MainActor
final class DetailNavigation: ObservableObject {
    @Published var selection: DetailSection = .activity
}

struct AppAppearance<Content: View>: View {
    @AppStorage("appearance") private var appearance = "system"
    @ViewBuilder var content: () -> Content
    var body: some View {
        content().preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
    }
}

struct DetailWindowView: View {
    @ObservedObject var model: PowerMonitor
    @ObservedObject var navigation: DetailNavigation
    var toggleLogin: () -> Void
    var loginStatus: () -> String
    var isWindowVisible: () -> Bool = { false }
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var currentLoginStatus = ""
    @AppStorage("appearance") private var appearance = "system"

    private var sidebarText: Color { colorScheme == .dark ? .white : Color(red: 0.10, green: 0.16, blue: 0.21) }
    private var sidebarSelection: Color { PowerStyle.mint(colorScheme) }

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable().frame(width: 31, height: 31)
                    Text("MacPowerFlow").font(.system(size: 13, weight: .semibold)).foregroundStyle(sidebarText)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }.padding(.vertical, 12)
                ForEach(DetailSection.allCases) { section in
                    Button { navigation.selection = section } label: {
                        Label {
                            Text(section.title).foregroundStyle(navigation.selection == section ? sidebarSelection : sidebarText)
                        } icon: {
                            Image(systemName: section.symbol).foregroundStyle(navigation.selection == section ? sidebarSelection : sidebarText.opacity(0.76))
                        }
                            .font(.system(size: 13, weight: navigation.selection == section ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(navigation.selection == section ? sidebarSelection.opacity(0.12) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(navigation.selection == section ? .isSelected : [])
                }
                Spacer()
            }
            .padding(10)
            .navigationSplitViewColumnWidth(min: 150, ideal: 175, max: 220)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    Label(model.systemLoadAvailable ? String(format: "%.1f W", model.systemLoadWatts) : "—",
                          systemImage: "bolt.fill").font(.headline).foregroundStyle(sidebarSelection).monospacedDigit()
                    Text(model.chipName).font(.caption).foregroundStyle(sidebarText.opacity(0.65))
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(navigation.selection.title).font(.system(size: 21, weight: .bold))
                        Spacer()
                        if model.batteryPresent && navigation.selection != .battery {
                            Label(model.batteryLevelText, systemImage: model.isCharging ? "battery.100.bolt" : "battery.100")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    switch navigation.selection {
                    case .activity:
                        sectionBox { InsightsView(model: model).applications }
                        sectionBox { InsightsView(model: model).processes }
                        sectionBox { InsightsView(model: model).memory }
                        sectionBox { InsightsView(model: model).quality }
                        EnergyFlowView(model: model, content: .components)
                    case .history:
                        sectionBox { HistoryPanel(history: model.history) }
                        if model.batteryPresent { SleepHistoryPanel(store: model.energyInsights) }
                    case .battery:
                        sectionBox { InsightsView(model: model).charging }
                        if model.batteryPresent { HealthHistoryPanel(store: model.energyInsights) }
                        DisclosureGroup("完整硬件读数") { EnergyFlowView(model: model, content: .hardware) }
                    case .cooling:
                        CoolingView(model: model, control: model.fanControl)
                    case .settings:
                        settings
                    }
                }
                .padding(18).frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(navigation.selection)
            .background(PowerStyle.background(colorScheme))
        }
        .font(.system(size: 13))
        .frame(minWidth: 760, minHeight: 560)
        .task(id: navigation.selection) {
            let section = navigation.selection
            model.setActivityRequested(section == .activity)
            model.powerControls.refreshWhenVisible(section == .settings)
            if section == .settings { model.alerts.restorePreferences() }
            currentLoginStatus = loginStatus()
        }
        .onDisappear { model.setActivityRequested(false) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshVisibleSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            refreshVisibleSettings()
        }
    }

    private func refreshVisibleSettings() {
        guard navigation.selection == .settings, isWindowVisible() else { return }
        model.powerControls.refreshWhenVisible(true, force: true)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionBox {
                Label("菜单栏与外观", systemImage: "menubar.rectangle").font(.headline)
                Picker("显示功率", selection: Binding(get: { model.displayedMetric }, set: { model.menuPower = $0 })) {
                    ForEach(model.availableMenuMetrics, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }.pickerStyle(.segmented)
                Text(model.batteryPresent ? "输入功率用 ↓ 标识，电池净功率用 + 表示充入、− 表示输出。" : "输入功率用 ↓ 标识，传感器未提供读数时显示 —。")
                    .font(.callout).foregroundStyle(.secondary)
                Picker("外观", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }.pickerStyle(.segmented)
                HStack {
                    Text(currentLoginStatus.isEmpty ? loginStatus() : currentLoginStatus)
                    Spacer()
                    Button("更改登录启动") { toggleLogin(); currentLoginStatus = loginStatus() }
                }
            }
            sectionBox { AlertPanel(alerts: model.alerts, hasBattery: model.batteryPresent) }
            PowerSettingsPanel(model: model, controls: model.powerControls)
            sectionBox {
                Text("采样服务").font(.headline)
                Text("面板每 2 秒刷新，后台每 5 秒刷新，低功耗后台为 10 秒。记录任务时，两种采样均为 2 秒。")
                    .foregroundStyle(.secondary)
                HStack {
                    Text("本地 \(Int(model.samplingIntervalSeconds)) 秒")
                    if model.administratorSampleIsFresh {
                        Label("增强 \(model.enhancedIntervalSeconds) 秒", systemImage: "checkmark.shield")
                            .foregroundStyle(sidebarSelection)
                    } else { Text("标准采样").foregroundStyle(.secondary) }
                    Spacer()
                    Button(model.administratorSampleIsFresh ? "增强服务已启用" : "启用或更新增强服务…") {
                        model.startAdministratorSampling(allowInstallation: true)
                    }
                    .disabled(![.inactive, .failed].contains(model.administratorSamplingState))
                }
                if !model.administratorErrorMessage.isEmpty {
                    Text(model.administratorErrorMessage).foregroundStyle(.secondary)
                }
                Text("开启增强服务可补充芯片读数，并在兼容机型上调节风扇。首次启用或更新需要管理员授权。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            sectionBox { DiagnosticsPanel(diagnostics: model.diagnostics) }
        }
    }
}

private func sectionBox<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12, content: content)
        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        .powerSurface()
}

struct PowerSettingsPanel: View {
    @ObservedObject var model: PowerMonitor
    @ObservedObject var controls: PowerControls
    var body: some View {
        sectionBox {
            Text(model.batteryPresent ? "电源模式与充电" : "电源模式").font(.headline)
            Text(model.lowPowerModeEnabled ? "当前已开启低功耗模式" : "当前未开启低功耗模式")
            Text(model.batteryPresent ? "低功耗会影响性能。可分别设置使用电池和接通电源时的行为，设置后立即回读确认。" : "低功耗会影响性能。更改后会读取系统设置确认结果。")
                .foregroundStyle(.secondary)
            if controls.snapshot?.lowPowerModeSupported == true {
                ForEach(model.batteryPresent ? [LowPowerModeSource.battery, .adapter] : [.adapter], id: \.rawValue) { source in
                    HStack {
                        Text(source == .battery ? "使用电池时" : "接通电源时")
                        Text(configuredMode(source)).foregroundStyle(.secondary)
                        Spacer()
                        Button("开启低功耗") { model.setLowPowerMode(source: source, enabled: true) }
                        Button("关闭低功耗") { model.setLowPowerMode(source: source, enabled: false) }
                    }.disabled(model.lowPowerControlBusy)
                }
                Text("应用内切换需要当前版本的增强服务。")
                    .foregroundStyle(.secondary)
            }
            if !model.lowPowerControlMessage.isEmpty { Text(model.lowPowerControlMessage).textSelection(.enabled) }
            if model.batteryPresent {
                Divider()
                if #available(macOS 26.4, *), model.chipName.hasPrefix("Apple M") {
                    Text("系统充电上限 80%–100%").font(.headline)
                    Text("在系统设置 → 电池 → 充电中调整。系统可能偶尔充满以保持电量估计准确。临时需要充满时，可使用系统电池菜单中的“立即充满”。")
                        .foregroundStyle(.secondary)
                } else {
                    Text("优化充电由系统管理。设置 80%–100% 的充电上限需要 Apple 芯片 Mac 与 macOS 26.4 或更新版本。")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("打开系统电池设置") { openSystemSettings("com.apple.Battery-Settings.extension") }
                    Link("Apple 充电说明", destination: URL(string: "https://support.apple.com/102338")!)
                }
            }
            Divider()
            Text("空闲节能设置").font(.headline)
            if let snapshot = controls.snapshot {
                ForEach(snapshot.profiles.filter { model.batteryPresent || $0.source != "Battery Power" }, id: \.source) { profile in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.source == "AC Power" ? "接通电源" : profile.source == "Battery Power" ? "使用电池" : profile.source).fontWeight(.medium)
                        Text("显示器 \(sleepText(profile.displaySleepMinutes)) · 电脑 \(sleepText(profile.systemSleepMinutes))")
                            .foregroundStyle(.secondary)
                        if profile.displaySleepMinutes == 0 || profile.systemSleepMinutes == 0 {
                            Text("有空闲计时器设为永不；若非刻意设置，可在系统中调整。应用防休眠声明仍可能影响实际睡眠。")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else { Text(controls.status).foregroundStyle(.secondary) }
            Button("打开锁定屏幕设置") { openSystemSettings("com.apple.Lock-Screen-Settings.extension") }
        }
    }
    private func sleepText(_ value: Int?) -> String {
        guard let value else { return "不可用" }
        return value == 0 ? "不自动休眠" : "\(value)分钟后休眠"
    }
    private func configuredMode(_ source: LowPowerModeSource) -> String {
        let name = source == .battery ? "Battery Power" : "AC Power"
        guard let value = controls.snapshot?.profiles.first(where: { $0.source == name })?.lowPowerMode,
              value == 0 || value == 1 else { return "未确认" }
        return value == 1 ? "已开启" : "已关闭"
    }
}

private func openSystemSettings(_ pane: String) {
    guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
    if !NSWorkspace.shared.open(url) {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}

private struct HealthHistoryPanel: View {
    @ObservedObject var store: EnergyInsightsStore
    var body: some View {
        sectionBox {
            Text("电池健康趋势 · 最近90天").font(.headline)
            if store.healthDays.count >= 2 {
                Chart(store.healthDays) { day in
                    if let value = day.estimatedHealthPercent {
                        LineMark(x: .value("日期", day.day), y: .value("容量比", value))
                        PointMark(x: .value("日期", day.day), y: .value("容量比", value))
                    }
                }.frame(height: 140).chartYAxisLabel("%")
            } else { Text("已开始按天记录，积累两天后显示趋势。").foregroundStyle(.secondary) }
            if let last = store.healthDays.last {
                HStack {
                    Text(last.estimatedHealthPercent.map { String(format: "容量比估算 %.1f%%", $0) } ?? "容量暂不可用")
                    Spacer()
                    Text(last.cycleCount.map { "\($0) 次循环" } ?? "循环数不可用")
                }
            }
            Text("趋势按原始满充容量与设计容量之比估算；完整硬件读数优先使用标称容量，百分比可能不同。短期波动不等于电池突然老化；没有历史的数据不会补造。")
                .foregroundStyle(.secondary)
            if let error = store.persistenceError { Text(error).foregroundStyle(.orange) }
        }
    }
}

private struct SleepHistoryPanel: View {
    @ObservedObject var store: EnergyInsightsStore
    var body: some View {
        sectionBox {
            Text("睡眠耗电 · 端点估算").font(.headline)
            if store.sleepRecords.isEmpty {
                Text("保持应用运行，下一次睡眠和唤醒后会记录。睡眠中未采样的功率不会补算进实时历史。")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.sleepRecords.suffix(15).reversed()) { record in
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(record.sleptAt.formatted(date: .abbreviated, time: .shortened)) · \(String(format: "%.1f小时", record.durationSeconds / 3600))")
                    if record.quality == .endpointEstimate {
                        Text("电量 \(record.beforeLevel.map(String.init) ?? "—")% → \(record.afterLevel.map(String.init) ?? "—")% · \(record.estimatedEnergyWh.map { String(format: "约 %.3f Wh", $0) } ?? "能耗不可估算")")
                        Text(record.estimatedPercentPerHour.map { String(format: "约 %.2f%% / 小时", $0) } ?? "电量速率不可估算").foregroundStyle(.secondary)
                    } else { Text(reason(record.quality)).foregroundStyle(.secondary) }
                }
                Divider()
            }
            Text("根据睡前/醒后的电量、容量与电压估算。期间未收到的插拔电源事件和电池计量误差会影响结果。")
                .foregroundStyle(.secondary)
        }
    }
    private func reason(_ quality: SleepEnergyQuality) -> String {
        switch quality {
        case .endpointEstimate: "端点估算"
        case .powerSourceChanged: "电源发生变化，不估算耗电"
        case .externalPower: "接通电源，不估算电池耗电"
        case .missingData: "端点数据不完整，不估算"
        case .capacityIncreased: "电量或容量上升，不估算耗电"
        case .tooShort: "间隔不足1分钟，不估算"
        case .tooLong: "间隔超过72小时，不估算"
        case .batteryUnavailable: "电池数据不可用"
        }
    }
}
