import SwiftUI
import Charts

struct CoolingView: View {
    @ObservedObject var model: PowerMonitor
    @ObservedObject var control: FanControl
    @Environment(\.colorScheme) private var scheme
    @ViewState private var selected = 70
    @ViewState private var minutes = 5
    private enum Action: String, Identifiable {
        case start, trial, recover
        var id: String { rawValue }
    }
    @ViewState private var action: Action?
    private var manual: Bool { model.fans?.contains { $0.mode == 1 } == true }
    private var supported: Bool {
        model.chipName.hasPrefix("Apple M") && (1...2).contains(model.fans?.count ?? 0)
    }
    private var tint: Color { PowerStyle.mint(scheme) }
    private var available: Bool { model.administratorSamplingState == .active || model.administratorSamplingState == .starting }
    private var reason: String? {
        guard let fans = model.fans else { return "暂时无法读取风扇。温度监控仍可使用。" }
        guard !fans.isEmpty else { return "这台 Mac 没有报告风扇，系统会自动管理散热。" }
        guard model.chipName.hasPrefix("Apple M"), fans.count <= 2 else {
            return "当前硬件支持转速监控，风扇由系统或已有工具管理。"
        }
        guard fans.allSatisfy({ $0.mode != nil && $0.currentRPM != nil && $0.targetRPM != nil &&
            $0.minimumRPM != nil && ($0.maximumRPM ?? 0) > 0 }) else {
            return "此机型未提供完整的控制读数，目前仅显示转速。"
        }
        if manual, control.activePercent == nil, !control.applying, !control.restoring {
            return "检测到手动模式，当前没有本应用正在执行的提速任务。"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                temperature("CPU", value: model.cpuTempC)
                temperature("GPU", value: model.gpuTempC)
                if model.batteryPresent { temperature("电池", value: model.batteryTempC) }
                VStack(alignment: .leading, spacing: 6) {
                    Text("系统热压力").font(.caption).foregroundStyle(.secondary)
                    Text(model.thermalStateText).font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(model.thermalStateText == "正常" ? tint : Color.orange)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(16).powerSurface()
            if let fans = model.fans, !fans.isEmpty {
                let tracks = fans.count <= 2 || fans.count.isMultiple(of: 2)
                    ? Array(repeating: GridItem(.flexible(), spacing: 12), count: min(fans.count, 2))
                    : [GridItem(.adaptive(minimum: 228), spacing: 12)]
                LazyVGrid(columns: tracks, spacing: 12) {
                    ForEach(fans) { fan in fanCard(fan) }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(control.stateTitle ?? (reason == nil ? "风扇调节" : "风扇状态"), systemImage: "fanblades")
                        .font(.headline)
                        .foregroundStyle(control.activePercent != nil ? tint : .primary)
                    Spacer()
                    if control.busy { ProgressView().controlSize(.small) }
                    if control.activePercent == nil, available, reason == nil {
                        Button("重新检测") { control.check() }.disabled(control.busy).controlSize(.small)
                    }
                }
                if control.restoring {
                    Text("正在逐只确认风扇已交还系统…").foregroundStyle(.secondary)
                } else if control.applying {
                    HStack {
                        Text("正在核对模式和目标转速…").foregroundStyle(.secondary)
                        Spacer()
                        Button("取消提速") { control.restore() }
                    }
                } else if control.activePercent != nil {
                    HStack {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            let seconds = control.continuous ? control.elapsed : control.remaining
                            let time = String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                            Text((control.continuous ? "已运行 " : "剩余 ") + time)
                                .font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(tint)
                        }
                        Spacer()
                        Button("恢复系统自动") { control.restore() }.buttonStyle(.borderedProminent)
                    }
                    Text(control.continuous ? "关闭窗口后继续运行。睡眠、退出、失去连接或过热时交还系统。" : "转速会逐步变化，到时自动交还系统。")
                        .font(.callout).foregroundStyle(.secondary)
                } else if let reason {
                    Text(reason).foregroundStyle(.secondary)
                    if manual && supported {
                        if available {
                            Button("恢复系统自动…") { action = .recover }.disabled(control.busy)
                        } else { enableService }
                    }
                } else {
                    HStack(spacing: 14) {
                        Picker("转速", selection: $selected) {
                            ForEach([70, 85, 100], id: \.self) { Text("\($0)%").tag($0) }
                        }.pickerStyle(.segmented)
                        Picker("时长", selection: $minutes) {
                            ForEach([5, 10, 15], id: \.self) { Text("\($0) 分钟").tag($0) }
                            Text("连续运行").tag(-1)
                        }.frame(width: 148)
                    }
                    HStack {
                        Text(targets(selected)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        if !available { enableService }
                        else {
                            Button("试转 20 秒…") { action = .trial }
                                .disabled(!control.canBoost || control.busy)
                            Button(minutes == -1 ? "开始连续运行…" : "开始提速…") { action = .start }
                                .buttonStyle(.borderedProminent).disabled(!control.canBoost || control.busy)
                        }
                    }
                    Text(minutes == -1 ? "连续运行到你手动停止。睡眠、退出、失联或过热时交还系统。" :
                         "按各自最高转速计算，只允许提速。到时、睡眠、退出、失联或过热时交还系统。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !available && supported && (reason == nil || manual) {
                    Text(model.administratorErrorMessage.isEmpty ? "调节风扇需要当前版本的增强服务。首次启用或更新时需管理员授权。" : model.administratorErrorMessage)
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !control.message.isEmpty {
                    Text(control.message).foregroundStyle(control.warning ? .orange : tint)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).powerSurface()
            TemperatureHistory(readings: model.recentTemperatures, includeBattery: model.batteryPresent)
        }
        .task(id: available && reason == nil) {
            if available, reason == nil { control.check(automatic: true) }
        }
        .onChange(of: control.busy) { busy in if !busy { model.refreshNow() } }
        .onChange(of: control.activePercent) { _ in model.refreshNow() }
        .alert(item: $action) { choice in
            switch choice {
            case .recover:
                return Alert(title: Text("将手动风扇交还系统？"),
                             message: Text("请先退出其他风扇控制工具。确认后会恢复手动风扇的自动模式并核对结果。"),
                             primaryButton: .default(Text("恢复系统自动")) { control.recover() },
                             secondaryButton: .cancel(Text("取消")))
            case .trial:
                return Alert(title: Text("以 70% 试转 20 秒？"),
                             message: Text(targets(70) + "。试转结束后自动交还系统。"),
                             primaryButton: .default(Text("试转 20 秒")) { control.tryBriefly() },
                             secondaryButton: .cancel(Text("取消")))
            case .start:
                let label = minutes == -1 ? "连续运行" : "提速 \(minutes) 分钟"
                return Alert(title: Text("以 \(selected)% \(label)？"),
                             message: Text(targets(selected) + "。噪声和耗电可能增加，可随时恢复系统自动调节。"),
                             primaryButton: .default(Text(label)) { control.boost(percent: selected, minutes: minutes) },
                             secondaryButton: .cancel(Text("取消")))
            }
        }
    }

    private var enableService: some View {
        Button("启用或更新增强服务…") {
            model.startAdministratorSampling(allowInstallation: true)
        }.disabled(model.administratorSamplingState == .authorizing || model.administratorSamplingState == .stopping)
    }

    private func targets(_ percent: Int) -> String {
        let values = (model.fans ?? []).compactMap { fan in
            fan.maximumRPM.map { String(Int(floor($0 * Double(percent) / 100))) }
        }
        return "目标 " + values.joined(separator: " / ") + " RPM"
    }

    private func temperature(_ label: String, value: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value > 0 ? String(format: "%.1f °C", value) : "—")
                .font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fanCard(_ fan: FanSnapshot) -> some View {
        let value = fan.currentRPM ?? 0
        let maxValue = fan.maximumRPM ?? 0
        let fraction = maxValue > 0 ? min(1, max(0, value / maxValue)) : 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("风扇 \(fan.id + 1)", systemImage: "fanblades").font(.headline)
                Spacer()
                Text(control.restoring ? "正在恢复" : control.applying ? "正在应用" :
                     fan.mode == 0 ? "系统自动" : fan.mode == 1 ? (control.activePercent == nil ? "手动模式" : control.continuous ? "连续运行" : "提速中") : "模式未知")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(number(fan.currentRPM)).font(.system(size: 26, weight: .semibold, design: .rounded))
                Text("RPM").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("目标 " + number(fan.targetRPM)).font(.callout).foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                Capsule().fill(Color.primary.opacity(0.07))
                    .overlay(alignment: .leading) {
                        if fraction > 0 {
                            Capsule().fill(LinearGradient(colors: [tint, .cyan], startPoint: .leading, endPoint: .trailing))
                                .frame(width: fraction * proxy.size.width)
                        }
                    }
            }.frame(height: 6)
                .accessibilityLabel("当前转速占比")
                .accessibilityValue(maxValue > 0 && fan.currentRPM != nil ? String(format: "%.0f%%", fraction * 100) : "未知")
            Text("范围 \(number(fan.minimumRPM)) – \(number(fan.maximumRPM)) RPM")
                .foregroundStyle(.secondary).font(.caption)
        }.monospacedDigit().padding(16).powerSurface()
    }

    private func number(_ value: Double?) -> String { value.map { String(format: "%.0f", $0) } ?? "—" }
}
