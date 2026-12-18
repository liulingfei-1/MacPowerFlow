import AppKit
import SwiftUI

nonisolated enum EnergyViewContent { case overview, components, hardware }

private struct FanSummaryLabel: View {
    @ObservedObject var control: FanControl
    let rpm: String
    let manual: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let name = control.stateTitle ?? (manual ? "手动" : nil)
        let short: String? = {
            if control.restoring { return "恢复中" }
            if control.applying { return "应用中" }
            if let percent = control.activePercent {
                let mode = control.continuous ? "连续" : (control.trial ? "试转" : "提速")
                return "\(mode)\(percent)%"
            }
            return control.stateTitle == nil ? name : "未生效"
        }()
        let speeds = rpm.replacingOccurrences(of: " RPM", with: "").replacingOccurrences(of: " / ", with: "/")
        let text = short.map { $0 + " " + speeds } ?? rpm
        Label(text, systemImage: "fanblades")
            .foregroundStyle(control.activePercent != nil ? PowerStyle.mint(scheme) : (manual || control.warning ? .orange : .secondary))
            .font(.system(size: name == nil ? 11.5 : 10.5, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.78)
            .frame(maxWidth: .infinity)
            .help((name.map { $0 + " · " } ?? "") + rpm)
    }
}

struct EnergyFlowView: View {
    @ObservedObject var model: PowerMonitor
    @ViewState private var detailExpanded = false
    @ViewState private var showingReadings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var openDetails: (DetailSection) -> Void = { _ in }
    var content: EnergyViewContent = .overview

    @Environment(\.colorScheme) private var scheme
    private var accent: Color { PowerStyle.mint(scheme) }
    private var background: Color { PowerStyle.background(scheme) }
    private var secondary: Color { .secondary }

    var body: some View {
        switch content {
        case .overview: overview
        case .components: componentDetailCard
        case .hardware: hardwareCard
        }
    }

    private var overview: some View {
        GeometryReader { geometry in
            if geometry.size.height < OverviewLayout.height - 0.5 {
                ScrollView { dashboard }.frame(maxHeight: .infinity)
            } else { dashboard }
        }
        .background(background)
        .frame(width: OverviewLayout.width)
    }

    // Keep each band anchored, even when a sample, note or branch is missing.
    private var dashboard: some View {
        VStack(spacing: OverviewLayout.gap) {
            header.frame(height: OverviewLayout.header)
            VStack(spacing: 6) {
                powerFlow
                Divider()
                compactVitals.frame(height: 20)
            }
            .padding(.horizontal, 11)
            .frame(height: OverviewLayout.flow)
            .powerSurface()
            MiniHistoryPanel(history: model.history).frame(height: OverviewLayout.chart)
            quickActions.frame(height: OverviewLayout.actions)
            footer.frame(height: OverviewLayout.footer)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, OverviewLayout.inset)
        .frame(width: OverviewLayout.width, height: OverviewLayout.height, alignment: .top)
        .transaction { $0.animation = nil }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { openDetails(.battery) } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.12), lineWidth: 6)
                        if model.batteryPresent && model.batteryLevel >= 0 {
                            Circle()
                                .trim(from: 0, to: CGFloat(model.batteryLevel) / 100)
                                .stroke(AngularGradient(colors: ringColors, center: .center),
                                        style: StrokeStyle(lineWidth: 6, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        if hasSample && !model.batteryPresent {
                            Image(systemName: "powerplug.fill").font(.system(size: 19, weight: .semibold)).foregroundStyle(accent)
                        } else {
                            Text(hasSample ? model.batteryLevelText : "—")
                                .font(.system(size: 14, weight: .bold, design: .rounded)).monospacedDigit()
                        }
                    }
                    .frame(width: 46, height: 46).padding(4)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(hasSample ? model.chargingStatus.title : "正在读取")
                                .font(.system(size: 17, weight: .bold)).lineLimit(1)
                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        }
                        Text(headerDetail).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("查看充电诊断与接电记录")
            roundButton("arrow.clockwise", "立即刷新") { model.refreshNow() }
            roundButton("info.circle", "查看读数说明") { showingReadings.toggle() }
                .popover(isPresented: $showingReadings, arrowEdge: .bottom) {
                    InsightsView(model: model).quality
                        .font(.system(size: 12)).padding(15).frame(width: 315)
                }
        }.padding(.horizontal, 3).padding(.vertical, 2)
    }

    private var ringColors: [Color] {
        if model.chargingStatus == .assisting || model.chargingStatus == .drainingOnAC ||
            (!model.isOnAC && (0...20).contains(model.batteryLevel)) {
            return [.orange, .red, .orange]
        }
        return [accent, .cyan, .blue, accent]
    }

    private var headerDetail: String {
        guard hasSample else { return "等待首次采样" }
        let power = compactWatts(model.batteryFlowWatts)
        let time = model.batteryTimeText
        switch model.chargingStatus {
        case .charging: return "充入 \(power) · " + (time == "正在计算" ? "时间估算中" : "约 \(time) 充满")
        case .assisting, .drainingOnAC: return "已接电源 · 电池输出 \(power)"
        case .battery: return time == "正在计算" ? "正在估算续航" : "预计可用 \(time)"
        case .unknown: return model.isOnAC ? "外接电源 · 电池功率待确认" : "电池功率待确认"
        case .noBattery, .full, .waiting:
            if let limit = model.adapterLimit {
                let label = model.latestBattery?.currentPDProfile == nil ? "额定" : "协商上限"
                return "外接电源 · \(label) \(String(format: "%.0f W", limit))"
            }
            return "外接电源"
        }
    }

    private func roundButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 31, height: 31)
                .background(Color.primary.opacity(0.055), in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var compactVitals: some View {
        Button { openDetails(.cooling) } label: {
            HStack(spacing: 3) {
                Label(model.cpuTempC > 0 ? String(format: "CPU %.0f°", model.cpuTempC) : "CPU —",
                      systemImage: "thermometer.medium").frame(width: 81, alignment: .leading)
                Text(model.gpuTempC > 0 ? String(format: "GPU %.0f°", model.gpuTempC) : "GPU —")
                    .frame(width: 64, alignment: .leading)
                Spacer(minLength: 0)
                FanSummaryLabel(control: model.fanControl, rpm: fanSummary,
                                manual: model.fans?.contains(where: { $0.mode == 1 }) == true)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Circle().fill(thermalColor).frame(width: 6, height: 6)
                    Text(model.thermalStateText)
                }.frame(width: 45, alignment: .trailing)
            }
            .font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 3).contentShape(Rectangle())
        }.buttonStyle(.plain).help("查看温度、热压力和风扇控制")
    }

    private var thermalColor: Color {
        switch model.thermalStateText {
        case "正常": accent
        case "过热": .red
        case "未知": .secondary
        default: .orange
        }
    }

    private var quickActions: some View {
        HStack(spacing: 2) {
            ForEach(DetailSection.allCases) { section in
                OverviewShortcut(section: section) { openDetails(section) }
            }
        }.padding(.horizontal, 3).frame(height: OverviewLayout.actions).powerSurface()
    }

    private var powerFlow: some View {
        SculptedPowerFlow(
            isOnAC: model.isOnAC,
            batteryPresent: model.batteryPresent,
            batteryDirection: model.batteryFlowDirection,
            sourcePower: model.isOnAC ? model.adapterInputWatts : model.signedBatteryWatts.map(abs),
            batteryPower: model.batteryFlowWatts,
            systemPower: model.systemLoadAvailable ? model.systemLoadWatts : nil,
            cpuPower: model.systemLoadAvailable ? model.effectiveCPUPowerWatts : (model.rawCPUWatts ?? 0),
            gpuPower: model.systemLoadAvailable ? model.effectiveGPUPowerWatts : (model.rawGPUWatts ?? 0),
            displayPower: model.systemLoadAvailable ? model.effectiveDisplayPowerWatts : model.displayPowerWatts,
            unclassifiedPower: model.effectiveOtherPowerWatts,
            cpuAvailable: model.rawCPUWatts != nil,
            gpuAvailable: model.rawGPUWatts != nil,
            displayAvailable: model.powerAvailability.contains("display") || ["PBwo", "PDBR"].contains { model.smcReadings[$0]?.status == .available }
        )
        .frame(height: 158)
    }

    var componentDetailCard: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    detailExpanded.toggle()
                }
            } label: {
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                            .frame(width: 30, height: 30)
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.primary.opacity(0.66))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("其他功耗分项")
                            .font(.system(size: 12, weight: .semibold))
                        Text("当前功耗分配")
                            .font(.system(size: 11))
                            .foregroundStyle(secondary)
                    }

                    Spacer()

                    Text(watts(model.effectiveOtherPowerWatts))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()

                    Image(systemName: detailExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(secondary)
                }
                .contentShape(Rectangle())
                .padding(12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(detailExpanded ? "收起分项详情" : "展开分项详情")

            if detailExpanded {
                hairline
                    .padding(.horizontal, 12)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("当前分配")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(secondary)
                        Spacer()
                        Text(watts(model.effectiveOtherPowerWatts, allowZero: true))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.primary.opacity(0.62))
                    }

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 6),
                            GridItem(.flexible(), spacing: 6)
                        ],
                        spacing: 6
                    ) {
                        ForEach(model.readableOtherPowerComponents) { item in
                            miniMetric(
                                item.label,
                                watts(item.powerWatts, allowZero: true)
                            )
                            .help(item.basis)
                        }

                        ForEach(model.estimatedOtherPowerComponents) { item in
                            miniMetric(
                                item.label,
                                watts(item.powerWatts, allowZero: true)
                            )
                            .help(item.basis)
                        }
                    }

                    Text(otherModelNote)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.primary.opacity(0.52))
                        .fixedSize(horizontal: false, vertical: true)

                    Text(
                        "“其他”是整机负载扣除 CPU、GPU 与显示后的剩余功耗；"
                            + "分项会随系统活动及可用传感器同步变化。"
                    )
                        .font(.system(size: 11))
                        .foregroundStyle(Color.primary.opacity(0.56))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .graphiteCard()
    }

    var hardwareCard: some View {
        VStack(spacing: 0) {
            cardHeader("电源与电池", symbol: "battery.100")

            if model.batteryPresent {
                metricRow(
                    "电池温度",
                    symbol: "thermometer.medium",
                    value: temperature(model.batteryTempC)
                )
                metricRow(
                    model.isCharging
                        ? "预计充满"
                        : (model.isOnAC || model.chargingStatus == .unknown ? "充电状态" : "预计可用"),
                    symbol: "clock",
                    value: model.batteryTimeText
                )
                metricRow(
                    "电池电气",
                    symbol: "waveform.path.ecg",
                    value: electrical(
                        voltage: model.batteryVoltage,
                        current: model.batteryCurrent
                    )
                )
                metricRow(
                    "健康与循环",
                    symbol: "heart.text.square",
                    value: healthText,
                    detail: model.latestBattery?.reportedCycleCount.map { "\($0) 次" }
                )
                metricRow(
                    "当前 / 满充容量",
                    symbol: "gauge.with.dots.needle.50percent",
                    value: capacityText
                )
                hairline.padding(.horizontal, 12)
            }

            metricRow(
                "适配器供电",
                symbol: "powerplug.fill",
                value: model.adapterInputWatts.map { watts($0, allowZero: true) } ?? "—",
                detail: model.adapterRatedWatts > 0
                    ? "上限 \(watts(model.adapterRatedWatts))"
                    : nil
            )
            metricRow(
                "遥测输入电压 / 电流",
                symbol: "bolt.horizontal.fill",
                value: electrical(
                    voltage: model.systemInputVoltage,
                    current: model.systemInputCurrent
                ),
                detail: adapterContractText
            )
            metricRow(
                "遥测损耗 / 外设分配额度",
                symbol: "arrow.left.arrow.right",
                value: "\(watts(model.adapterEfficiencyLossWatts, allowZero: true))  /  \(watts(model.externalPowerOutWatts, allowZero: true))",
                detail: "额度并非实测外设消耗"
            )
            metricRow(
                "整机负载",
                symbol: "laptopcomputer",
                value: watts(model.systemLoadWatts),
                detail: model.lowPowerModeEnabled ? "低电量已开" : "低电量已关"
            )

            hairline.padding(.horizontal, 12)
            cardHeader("芯片与散热", symbol: "cpu")

            if model.administratorSamplingState == .active {
                metricRow(
                    "CPU / GPU 活跃度",
                    symbol: "speedometer",
                    value: "\(administratorPercent(model.administratorCPUActivePercent))  /  \(administratorPercent(model.administratorGPUActivePercent))"
                )
                metricRow(
                    "CPU / GPU 频率",
                    symbol: "waveform.path",
                    value: "\(administratorFrequency(model.administratorCPUFrequencyMHz))  /  \(administratorFrequency(model.administratorGPUFrequencyMHz))"
                )
                metricRow(
                    "增强热压力",
                    symbol: "thermometer.and.liquid.waves",
                    value: model.administratorSampleIsFresh
                        ? model.administratorThermalPressureText
                        : "—",
                    detail: "连续样本 \(model.administratorSampleCount)"
                )
            }
            metricRow(
                "CPU 平均 / 热点",
                symbol: "thermometer.high",
                value: "\(temperature(model.cpuTempC))  /  \(temperature(model.cpuDieHotspotC))"
            )
            metricRow(
                "GPU 温度 / 频率",
                symbol: "rectangle.3.group",
                value: "\(temperature(model.gpuTempC))  /  \(frequency(model.effectiveGPUFrequencyMHz))"
            )
            metricRow(
                "能效核活跃 / 频率",
                symbol: "e.circle",
                value: cluster(
                    usage: model.efficiencyClusterUsagePercent,
                    frequency: model.efficiencyClusterFrequencyMHz
                )
            )
            metricRow(
                "性能核活跃 / 频率",
                symbol: "p.circle",
                value: cluster(
                    usage: model.performanceClusterUsagePercent,
                    frequency: model.performanceClusterFrequencyMHz
                )
            )
            if model.superClusterFrequencyMHz > 0
                || model.superClusterUsagePercent > 0
            {
                metricRow(
                    "超大核活跃 / 频率",
                    symbol: "s.circle",
                    value: cluster(
                        usage: model.superClusterUsagePercent,
                        frequency: model.superClusterFrequencyMHz
                    )
                )
            }
            metricRow(
                "GPU 活跃度",
                symbol: "speedometer",
                value: percent(model.gpuUsagePercent),
                detail: "CPU \(percent(model.cpuUsagePercent))"
            )
            metricRow(
                "风扇转速",
                symbol: "fan",
                value: fanSummary,
                detail: model.thermalStateText
            )
        }
        .graphiteCard()
    }

    var processCard: some View {
        VStack(spacing: 0) {
            if model.topProcesses.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: model.processStatusSymbol)
                        .foregroundStyle(.secondary)
                    Text(model.processStatusText)
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(model.processDataReady ? "已采集" : "等待更新")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(secondary)
                }
                .padding(.horizontal, 13)
                .frame(minHeight: 48)
            } else {
                cardHeader("当前高负载进程", symbol: "chart.bar.xaxis")
                ForEach(model.topProcesses) { process in
                    HStack(spacing: 9) {
                        Text(process.name.prefix(1).uppercased())
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.07))
                            )
                        Text(process.name)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1f%% CPU", process.cpuPercent))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(0.63))
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                }
                Text("进程显示的是 CPU 占用，不是逐应用瓦数。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(0.44))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(accent.opacity(0.09))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(accent.opacity(0.18), lineWidth: 1)
                }
        )
    }

    private var footer: some View {
        HStack(spacing: 5) {
            Button { openDetails(.settings) } label: {
                HStack(spacing: 4) {
                    Image(systemName: administratorStatusSymbol)
                        .foregroundStyle(administratorStatusColor).frame(width: 14)
                    Text(model.isSampling ? administratorStatusText : (hasSample ? "示例数据" : "等待采样"))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(administratorStatusHelp)
            if model.lowPowerModeEnabled {
                Image(systemName: "leaf.fill").foregroundStyle(accent).help("低功耗模式")
            }
            Spacer(minLength: 2)
            Text(lastUpdatedText).monospacedDigit().frame(width: 72, alignment: .trailing)
        }
        .overlay {
            Text(model.compactChipName).lineLimit(1).minimumScaleFactor(0.82).truncationMode(.middle)
                .frame(width: 110).help(model.chipName)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Color.primary.opacity(0.60))
        .padding(.horizontal, 4)
        .lineLimit(1)
    }

    private func miniMetric(
        _ label: String,
        _ value: String,
        detail: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.45))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.72)

            if let detail {
                Text(detail)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.35))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            }
        }
        .padding(.horizontal, 8)
        .frame(
            maxWidth: .infinity,
            minHeight: detail == nil ? 40 : 50,
            alignment: .leading
        )
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue([value, detail].compactMap { $0 }.joined(separator: "，"))
    }

    private func cardHeader(_ title: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.58))
                .frame(width: 15)
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.76))
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    private func metricRow(
        _ label: String,
        symbol: String,
        value: String,
        detail: String? = nil
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(Color.primary.opacity(0.48))
                .frame(width: 15)

            Text(label)
                .font(.system(size: 10.8))
                .foregroundStyle(Color.primary.opacity(0.56))

            Spacer(minLength: 8)

            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(0.42))
                    .lineLimit(1)
            }

            Text(value)
                .font(.system(size: 10.8, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.primary.opacity(0.84))
                .lineLimit(1)
                .minimumScaleFactor(0.74)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 29)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue([detail, value].compactMap { $0 }.joined(separator: "，"))
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.09))
            .frame(height: 1)
    }

    private var administratorStatusSymbol: String {
        switch model.administratorSamplingState {
        case .inactive, .authorizing, .starting, .stopping:
            return "shield"
        case .active:
            return "checkmark.shield.fill"
        case .failed:
            return "exclamationmark.shield.fill"
        }
    }

    private var administratorStatusColor: Color {
        switch model.administratorSamplingState {
        case .active:
            return model.administratorSampleIsFresh
                ? accent
                : Color.yellow.opacity(0.78)
        case .failed:
            return .orange
        case .inactive, .authorizing, .starting, .stopping:
            return Color.primary.opacity(0.48)
        }
    }

    private var administratorStatusText: String {
        switch model.administratorSamplingState {
        case .inactive:
            return "标准采样"
        case .authorizing:
            return "连接增强采样…"
        case .starting:
            return "增强启动"
        case .active:
            return model.administratorSampleIsFresh ? "增强采样" : "等待读数"
        case .stopping:
            return "增强停止"
        case .failed:
            return model.enhancedNeedsUpdate ? "标准采样 · 启用增强" : "标准采样 · 重试增强"
        }
    }

    private var administratorStatusHelp: String {
        switch model.administratorSamplingState {
        case .inactive:
            return "增强服务尚未启动，当前使用标准采样"
        case .authorizing:
            return "正在连接增强服务；首次使用时只需批准安装一次"
        case .starting:
            return "增强服务已连接，正在等待第一组 CPU / GPU 数据"
        case .active:
            return model.administratorSampleIsFresh
                ? "免密增强采样已启用"
                : "免密增强采样已启用，正在等待兼容样本"
        case .stopping:
            return "正在停止增强采样"
        case .failed:
            return model.administratorErrorMessage.isEmpty
                ? "增强服务启动失败"
                : model.administratorErrorMessage
        }
    }

    private var hasSample: Bool {
        model.lastUpdated != Date.distantPast
    }

    private var healthText: String {
        guard model.healthPercent > 0 else { return "—" }
        return "\(model.healthPercent)%"
    }

    private var capacityText: String {
        guard model.fullCapacityMAh > 0 else { return "—" }
        let raw = model.latestBattery?.reportedCurrentCapacityMAh
        let current = raw.map(String.init) ?? (model.capacityIsEstimated ? "约 \(model.currentCapacityMAh)" : "—")
        return "\(current) / \(model.fullCapacityMAh) mAh"
    }

    private var fanSummary: String {
        if let fans = model.fans {
            if fans.isEmpty { return "无风扇" }
            if fans.count > 2 {
                let speeds = fans.compactMap(\.currentRPM)
                guard let fastest = speeds.max() else { return "\(fans.count) 个风扇 · —" }
                return "\(fans.count) 扇 · 最高 \(Int(fastest)) RPM"
            }
            return fans.map { $0.currentRPM.map { String(format: "%.0f", $0) } ?? "—" }.joined(separator: " / ") + " RPM"
        }
        if model.fanRPM > 0, model.fan2RPM > 0 {
            return "\(model.fanRPM) / \(model.fan2RPM) RPM"
        }
        if model.fanRPM > 0 {
            return "\(model.fanRPM) RPM"
        }
        return "—"
    }

    private var adapterContractText: String? {
        guard model.adapterVoltage > 0 else {
            return model.adapterName.isEmpty ? nil : model.adapterName
        }
        let contract = model.adapterCurrent > 0
            ? String(
                format: "协商上限 %.1f V · %.2f A",
                model.adapterVoltage,
                model.adapterCurrent
            )
            : String(format: "协商上限 %.1f V", model.adapterVoltage)
        return model.adapterName.isEmpty
            ? contract
            : "\(model.adapterName) · \(contract)"
    }

    private var otherModelNote: String {
        "独立通道保留原始值与有效零值；其余归为未归因，不再按固定权重分配网络、风扇或控制器瓦数。"
    }

    private var lastUpdatedText: String {
        guard hasSample else { return "等待首次采样" }
        return model.lastUpdated.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).locale(Locale(identifier: "zh_CN")))
    }

    private func watts(
        _ value: Double,
        allowZero: Bool = false
    ) -> String {
        guard value > 0.02 || allowZero else { return "—" }
        let number = value >= 100
            ? String(format: "%.0f", value)
            : String(format: "%.1f", max(0, value))
        return "\(number) W"
    }

    private func administratorPercent(_ value: Double) -> String {
        model.administratorSampleIsFresh ? percent(value) : "—"
    }

    private func administratorFrequency(_ value: Int) -> String {
        model.administratorSampleIsFresh ? frequency(value) : "—"
    }

    private func compactWatts(_ value: Double) -> String {
        value >= 100
            ? String(format: "%.0fW", value)
            : String(format: "%.1fW", value)
    }

    private func temperature(_ value: Double) -> String {
        value > 0 ? String(format: "%.1f°C", value) : "—"
    }

    private func percent(_ value: Double) -> String {
        value >= 0 ? String(format: "%.0f%%", value) : "—"
    }

    private func frequency(_ value: Int) -> String {
        value > 0 ? String(format: "%.2f GHz", Double(value) / 1000) : "—"
    }

    private func bandwidth(_ bytesPerSecond: Int64) -> String {
        guard bytesPerSecond > 0 else { return "—" }
        let rate = Double(bytesPerSecond)
        if rate >= 1_000_000_000 {
            return String(format: "%.1f GB/s", rate / 1_000_000_000)
        }
        if rate >= 1_000_000 {
            return String(format: "%.0f MB/s", rate / 1_000_000)
        }
        return String(format: "%.0f KB/s", rate / 1_000)
    }

    private func cluster(usage: Double, frequency: Int) -> String {
        let usageText = usage > 0 ? String(format: "%.0f%%", usage) : "—"
        return "\(usageText)  /  \(self.frequency(frequency))"
    }

    private func electrical(voltage: Double, current: Double) -> String {
        guard voltage > 0 else { return "—" }
        if abs(current) > 0.001 {
            return String(format: "%.1f V  ·  %+.2f A", voltage, current)
        }
        return String(format: "%.1f V", voltage)
    }
}

private struct FlowRibbonShape: Shape {
    let startX: CGFloat
    let endX: CGFloat
    var leftTop: CGFloat
    var leftBottom: CGFloat
    var rightTop: CGFloat
    var rightBottom: CGFloat

    var animatableData:
        AnimatablePair<
            AnimatablePair<CGFloat, CGFloat>,
            AnimatablePair<CGFloat, CGFloat>
        >
    {
        get {
            AnimatablePair(
                AnimatablePair(leftTop, leftBottom),
                AnimatablePair(rightTop, rightBottom)
            )
        }
        set {
            leftTop = newValue.first.first
            leftBottom = newValue.first.second
            rightTop = newValue.second.first
            rightBottom = newValue.second.second
        }
    }

    func path(in _: CGRect) -> Path {
        let distance = endX - startX
        let firstControlX = startX + distance * 0.38
        let secondControlX = endX - distance * 0.32

        var path = Path()
        path.move(to: CGPoint(x: startX, y: leftTop))
        path.addCurve(
            to: CGPoint(x: endX, y: rightTop),
            control1: CGPoint(x: firstControlX, y: leftTop),
            control2: CGPoint(x: secondControlX, y: rightTop)
        )
        path.addLine(to: CGPoint(x: endX, y: rightBottom))
        path.addCurve(
            to: CGPoint(x: startX, y: leftBottom),
            control1: CGPoint(x: secondControlX, y: rightBottom),
            control2: CGPoint(x: firstControlX, y: leftBottom)
        )
        path.closeSubpath()
        return path
    }
}

private struct SculptedPowerFlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isOnAC: Bool
    let batteryPresent: Bool
    let batteryDirection: BatteryFlowDirection
    let sourcePower: Double?
    let batteryPower: Double
    let systemPower: Double?
    let cpuPower: Double
    let gpuPower: Double
    let displayPower: Double
    let unclassifiedPower: Double
    let cpuAvailable: Bool
    let gpuAvailable: Bool
    let displayAvailable: Bool

    @Environment(\.colorScheme) private var scheme
    private var mint: Color { PowerStyle.mint(scheme) }
    private var discharging: Bool { batteryDirection == .supplying }
    private var usesTwoNodes: Bool { isOnAC && batteryPresent }

    private struct Branch: Identifiable {
        let id: String
        let symbol: String
        let power: Double?
        let color: Color
    }
    private var branches: [Branch] {
        [
            Branch(id: "CPU", symbol: "cpu", power: cpuAvailable ? cpuPower : nil, color: mint),
            Branch(id: "GPU", symbol: "rectangle.3.group", power: gpuAvailable ? gpuPower : nil, color: .blue),
            Branch(id: "显示", symbol: "display", power: displayAvailable ? displayPower : nil, color: .orange),
            Branch(id: cpuAvailable || gpuAvailable || displayAvailable ? "其他" : "未归类",
                   symbol: "ellipsis", power: systemPower == nil ? nil : unclassifiedPower, color: .indigo)
        ]
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let mid = height / 2
            let center = width * 0.423
            let nodeWidth: CGFloat = 78
            let destinationWidth: CGFloat = 110
            let sourceY = usesTwoNodes ? height * 0.255 : mid
            let items = branches
            ZStack {
                ribbon(72, center - nodeWidth / 2 + 4, sourceY, mid - (usesTwoNodes ? 18 : 0),
                       height: sourcePower == nil || sourcePower == 0 ? 1 : 25, color: mint)
                if usesTwoNodes {
                    let active = batteryDirection == .charging || discharging
                    let color = discharging ? Color.orange : mint
                    let thickness = active ? 5 + CGFloat(min(batteryPower / max(1, systemPower ?? 0, batteryPower), 1)) * 14 : 1
                    ribbon(72, center - nodeWidth / 2 + 4, height - sourceY, mid + 23,
                           height: thickness, color: active ? color : .secondary)
                    if active {
                        arrow(discharging ? "arrow.right" : "arrow.left", color)
                            .position(x: (72 + center - nodeWidth / 2) / 2, y: (height - sourceY + mid + 23) / 2)
                    }
                    sourceNode(batteryTitle, batterySymbol, active ? watts(batteryPower) : idleLabel,
                               color: active ? color : .secondary)
                        .position(x: 37, y: height - sourceY)
                }
                if let sourcePower, sourcePower > 0 {
                    arrow("arrow.right", mint)
                        .position(x: (72 + center - nodeWidth / 2) / 2, y: (sourceY + mid - (usesTwoNodes ? 18 : 0)) / 2)
                }
                sourceNode(isOnAC ? (batteryPresent ? "适配器" : "外接电源") : "电池", isOnAC ? "powerplug.fill" : "battery.100", watts(sourcePower), color: mint)
                    .position(x: 37, y: sourceY)

                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    let rowY = height * (CGFloat(index) + 0.5) / 4
                    let ratio = CGFloat(min((item.power ?? 0) / max(0.01, systemPower ?? 0), 1))
                    if ratio > 0 && systemPower != nil {
                        ribbon(center + nodeWidth / 2 - 3, width - destinationWidth + 4,
                               mid + (CGFloat(index) - 1.5) * 21, rowY,
                               height: 2 + sqrt(ratio) * 17, color: item.color)
                    }
                    HStack(spacing: 5) {
                        Image(systemName: item.symbol).foregroundStyle(item.color).frame(width: 16)
                        Text(item.id).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text(watts(item.power)).fontWeight(.semibold).monospacedDigit()
                    }
                    .font(.system(size: 11.5, design: .rounded)).lineLimit(1).minimumScaleFactor(0.76)
                    .padding(.horizontal, 7).frame(width: destinationWidth, height: 32)
                    .background(item.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .position(x: width - destinationWidth / 2, y: rowY)
                }

                VStack(spacing: 7) {
                    Image(systemName: batteryPresent ? "laptopcomputer" : "desktopcomputer").font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color(red: 0.40, green: 0.94, blue: 0.84))
                    Text(watts(systemPower)).font(.system(size: 16, weight: .bold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.78).monospacedDigit()
                    Text("整机").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.82))
                }
                .foregroundStyle(.white)
                .frame(width: nodeWidth, height: 105)
                .background(LinearGradient(colors: [Color(red: 0.10, green: 0.26, blue: 0.31),
                                                        Color(red: 0.05, green: 0.12, blue: 0.22)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(Color.teal.opacity(0.28)))
                .position(x: center, y: mid)
            }
            .transaction { $0.animation = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前能量流")
        .accessibilityValue(accessibilitySummary)
    }

    private func sourceNode(_ title: String, _ symbol: String, _ value: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(color).font(.system(size: 14, weight: .semibold))
            Text(title).foregroundStyle(.secondary).font(.system(size: 11))
            Text(value).font(.system(size: 13, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.82).monospacedDigit()
        }
        .frame(width: 74, height: 68)
        .background(color.opacity(0.085), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func ribbon(_ from: CGFloat, _ to: CGFloat, _ y1: CGFloat, _ y2: CGFloat, height: CGFloat, color: Color) -> some View {
        FlowRibbonShape(startX: from, endX: to, leftTop: y1 - height / 2, leftBottom: y1 + height / 2,
                        rightTop: y2 - height / 2, rightBottom: y2 + height / 2)
            .fill(LinearGradient(colors: [color.opacity(0.42), color.opacity(0.17)], startPoint: .leading, endPoint: .trailing))
    }

    private func arrow(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(Color.primary.opacity(0.82))
            .frame(width: 18, height: 18)
            .background(.background, in: Circle()).overlay(Circle().stroke(color.opacity(0.28)))
    }

    private var batteryTitle: String {
        switch batteryDirection {
        case .charging: "电池充入"
        case .supplying: "电池输出"
        default: "电池"
        }
    }
    private var batterySymbol: String { batteryDirection == .charging ? "battery.100.bolt" : "battery.100" }
    private var idleLabel: String {
        if batteryDirection == .unknown || batteryDirection == .unavailable { return "—" }
        return watts(batteryPower)
    }
    private func watts(_ value: Double?) -> String {
        value.map { String(format: $0 >= 100 ? "%.0f W" : "%.1f W", $0) } ?? "—"
    }
    private var accessibilitySummary: String {
        var values = [(isOnAC ? "适配器输入" : "电池输出") + watts(sourcePower)]
        if usesTwoNodes {
            values.append(batteryTitle + (batteryDirection == .charging || discharging ? watts(batteryPower) : idleLabel))
        }
        values.append("整机" + watts(systemPower))
        return (values + branches.map { $0.id + watts($0.power) }).joined(separator: "，")
    }
}

private extension View {
    func graphiteCard() -> some View {
        background(
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay {
                    RoundedRectangle(cornerRadius: 19, style: .continuous)
                        .stroke(Color.primary.opacity(0.11), lineWidth: 1)
                }
        )
    }
}
