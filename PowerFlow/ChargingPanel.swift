import SwiftUI
import Charts

struct ChargingPanel: View {
    @ObservedObject var model: PowerMonitor
    @ViewState private var expanded = false
    @Environment(\.colorScheme) private var scheme

    private var status: ChargingStatus { model.chargingStatus }
    private var tint: Color {
        switch status {
        case .charging, .full: scheme == .dark ? .mint : Color(red: 0.03, green: 0.43, blue: 0.30)
        case .assisting, .drainingOnAC: scheme == .dark ? .orange : Color(red: 0.68, green: 0.32, blue: 0)
        default: .secondary
        }
    }
    private var icon: String {
        switch status {
        case .charging: "battery.100.bolt"
        case .full: "checkmark.circle.fill"
        case .assisting, .drainingOnAC: "arrow.up.right.circle.fill"
        case .waiting: "pause.circle"
        case .unknown: "questionmark.circle"
        case .battery: "battery.75"
        case .noBattery: "powerplug.fill"
        }
    }
    private var guidance: String {
        switch status {
        case .charging:
            model.batteryTimeText == "正在计算" ? "系统正在估算充电时间。" : "系统预计还需 \(model.batteryTimeText) 充满。"
        case .full:
            "系统报告充电已完成。此时适配器主要为电脑供电。"
        case .waiting:
            "已接电源，电池暂未充电。可在系统电池菜单查看充电状态。"
        case .assisting:
            "适配器和电池正在共同供电。如果电量持续下降，可降低负载，或检查充电器和线缆的供电能力。"
        case .drainingOnAC:
            "已接电源，电池仍在输出。请检查供电连接和适配器输入。"
        case .battery:
            model.batteryTimeText == "正在计算" ? "系统正在估算剩余使用时间。" : "预计还可使用 \(model.batteryTimeText)。"
        case .unknown:
            "暂时无法确认电池功率，等待读数更新。"
        case .noBattery:
            "这台 Mac 使用外接电源。"
        }
    }
    private var batteryLabel: String {
        switch status {
        case .charging: "电池充入"
        case .assisting, .drainingOnAC, .battery: "电池输出"
        default: "电池功率"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let battery = model.latestBattery {
                let diagnostics = ChargingDiagnostic.entries(
                    status: status, onAC: model.isOnAC,
                    notCharging: battery.chargerNotChargingReason, slow: battery.chargerSlowChargingReason,
                    optimized: battery.optimizedChargingEngaged, chargeCapable: battery.externalChargeCapable
                )
                HStack {
                    Label(status.title, systemImage: icon).font(.headline).foregroundStyle(tint)
                    if model.batteryPresent {
                        Text(model.batteryLevelText).font(.headline).monospacedDigit()
                    }
                    Spacer()
                    if let limit = model.adapterLimit {
                        Text((battery.currentPDProfile == nil ? "适配器额定 " : "协商上限 ") + watts(limit))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 16) {
                    if model.isOnAC {
                        reading("适配器输入", watts(model.adapterInputWatts))
                        Divider().frame(height: 38)
                    }
                    reading("整机负载", watts(model.systemLoadAvailable ? model.systemLoadWatts : nil))
                    if model.batteryPresent {
                        Divider().frame(height: 38)
                        reading(batteryLabel, watts(model.signedBatteryWatts.map(abs)), color: tint)
                    }
                }
                let summary = diagnostics.first { $0.kind == .notCharging && status == .waiting }
                Text(expanded ? guidance : (summary?.explanation ?? guidance))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.isOnAC && (!battery.pdProfiles.isEmpty || !diagnostics.isEmpty) {
                    DisclosureGroup("供电档位与诊断码", isExpanded: $expanded) {
                        VStack(alignment: .leading, spacing: 6) {
                            if let profile = battery.currentPDProfile {
                                Text(String(format: "当前档位  %.1f V × %.2f A（供电上限）", profile.voltage, profile.current))
                            }
                            if !battery.pdProfiles.isEmpty {
                                let profiles = battery.pdProfiles.map {
                                    String(format: "%.1f\u{00a0}V\u{00a0}/\u{00a0}%.2f\u{00a0}A", $0.voltage, $0.current)
                                }
                                Text("可用档位  " + profiles.joined(separator: "、"))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(diagnostics) { diagnostic in
                                diagnosticRow(diagnostic)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                    }
                    if !expanded, status == .charging,
                       let slow = diagnostics.first(where: { $0.kind == .slow }) {
                        Text(slow.explanation).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("正在读取电源状态…").foregroundStyle(.secondary)
            }
            if let session = model.chargingTracker.current ?? model.chargingTracker.previous {
                Divider()
                connection(session, active: model.chargingTracker.current != nil)
            }
        }
    }

    private func diagnosticRow(_ diagnostic: ChargingDiagnostic) -> some View {
        let code = HStack(spacing: 6) {
            Text(diagnostic.kind.rawValue).fontWeight(.medium)
            Text(verbatim: String(diagnostic.code)).monospacedDigit().textSelection(.enabled)
        }
        let explanation = Text(diagnostic.explanation).foregroundStyle(.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                code
                explanation
            }.fixedSize()
            VStack(alignment: .leading, spacing: 3) {
                code
                explanation.fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }

    private func reading(_ label: String, _ value: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 21, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func connection(_ session: ChargingSession, active: Bool) -> some View {
        let measured = session.coveredSeconds > 0
        let delta = session.levelChange.map { $0 > 0 ? "+\($0)%" : "\($0)%" } ?? "—"
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(active ? "本次接电" : "上次接电").font(.headline)
                Spacer()
                Text("已观测 \(duration(session.elapsedSeconds)) · 有效 \(duration(session.coveredSeconds))")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(spacing: 16) {
                reading("电量变化", delta)
                Divider().frame(height: 38)
                reading("累计充入", measured ? String(format: "%.2f Wh", session.chargedWh) : "—")
                Divider().frame(height: 38)
                reading("累计输出", measured ? String(format: "%.2f Wh", session.suppliedWh) : "—")
            }
            if session.points.count > 1 {
                let start = max(session.startedAt, session.lastSeen.addingTimeInterval(-900))
                let end = session.lastSeen
                Chart {
                    RuleMark(y: .value("零功率", 0)).foregroundStyle(Color.secondary.opacity(0.45))
                    ForEach(session.points) { point in
                        LineMark(x: .value("时间", point.date), y: .value("电池功率", point.watts),
                                 series: .value("连续段", point.segment)).foregroundStyle(PowerStyle.mint(scheme))
                    }
                }
                .chartXScale(domain: start...end)
                .chartXAxis {
                    AxisMarks(values: [start, start.addingTimeInterval(end.timeIntervalSince(start) / 2), end]) { value in
                        AxisGridLine()
                        AxisValueLabel(anchor: value.index == 0 ? .topLeading : value.index == 2 ? .topTrailing : .top) {
                            if let date = value.as(Date.self) {
                                Text(date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartYAxisLabel("W")
                .frame(height: 105)
                .accessibilityLabel("最近 15 分钟内的电池功率，正值充入，负值输出")
                Text("近 15 分钟内的电池功率，正值充入，负值输出。").foregroundStyle(.secondary)
            }
            Text("从启动、唤醒或接电时开始统计，仅估算有效采样时段的能量。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) 秒" }
        if s < 3600 { return "\(s / 60) 分 \(s % 60) 秒" }
        return "\(s / 3600) 小时 \(s % 3600 / 60) 分"
    }

    private func watts(_ value: Double?) -> String {
        value.map { String(format: "%.1f W", $0) } ?? "—"
    }
}
