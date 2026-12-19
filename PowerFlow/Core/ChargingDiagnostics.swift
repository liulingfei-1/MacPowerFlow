import Foundation

/// ChargerData can retain flags from the previous state. The measured direction
/// takes precedence. Firmware flags are hints only when the state agrees.
nonisolated struct ChargingDiagnostic: Equatable, Identifiable, Sendable {
    nonisolated enum Kind: String, Sendable {
        case notCharging = "未充电原因码"
        case slow = "慢充原因码"
    }

    // Undocumented ChargerData hints. Interpret only while the battery is
    // idle on AC, never as proof of a particular setting or application.
    private static let limitHint = 1 << 24
    private static let pauseHints = (1 << 14) | (1 << 15)

    let kind: Kind
    let code: Int
    let explanation: String
    var id: Kind { kind }

    static func entries(status: ChargingStatus, onAC: Bool, notCharging: Int?, slow: Int?,
                        optimized: Bool, chargeCapable: Bool?) -> [Self] {
        guard onAC, status != .noBattery, status != .battery else { return [] }
        var result: [Self] = []
        if let code = notCharging, code != 0 {
            let text: String
            switch status {
            case .full:
                text = "电池已充满，系统已停止充电，无需处理。"
            case .charging:
                text = "电池正在充电，系统的未充电标记可能还没刷新。"
            case .assisting:
                text = "适配器和电池正在共同供电。若电量持续下降，可降低负载或检查电源。"
            case .drainingOnAC:
                text = "已接电源，但电池仍在供电。请检查适配器和线缆是否接好。"
            case .waiting:
                if chargeCapable == false {
                    text = "系统报告当前电源无法给电池充电。请检查适配器和线缆。"
                } else if optimized {
                    text = "macOS 已启用优化充电，暂缓给电池充电。需要立即充满时，请查看电池菜单。"
                } else if code > 0, code & limitHint != 0 {
                    text = "可能已达到充电上限。可在“系统设置 → 电池”中核对。"
                } else if code > 0, code & pauseHints != 0 {
                    text = "充电可能被暂停。请查看系统电池菜单和充电管理工具的设置。"
                } else {
                    text = "电池暂未充电。仅凭此码无法确认原因，请查看系统电池菜单。"
                }
            case .unknown:
                text = "系统记录了未充电标记，当前电池功率未知。请等待读数更新。"
            case .noBattery, .battery:
                return []
            }
            result.append(Self(kind: .notCharging, code: code, explanation: text))
        }
        if let code = slow, code != 0 {
            let text: String
            switch status {
            case .charging:
                text = "系统提示充电较慢。可降低电脑负载，或将功率合适的适配器直接接到 Mac。"
            case .full:
                text = "电池已充满。此标记无法说明之前充电慢的具体原因。"
            case .assisting, .drainingOnAC:
                text = "电池目前在输出，无法判断充电速度。可绕过扩展坞，直接连接适配器。"
            case .waiting, .unknown:
                text = "系统记录了慢充标记，暂时无法确认当前充电速度。"
            case .noBattery, .battery:
                return []
            }
            result.append(Self(kind: .slow, code: code, explanation: text))
        }
        return result
    }
}
