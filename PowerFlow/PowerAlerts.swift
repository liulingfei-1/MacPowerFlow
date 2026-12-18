import Foundation
import Combine
import UserNotifications

@MainActor
protocol PowerNotificationClient {
    func setDelegate(_ delegate: UNUserNotificationCenterDelegate)
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func deliver(_ request: UNNotificationRequest) async throws
}

@MainActor
private final class SystemPowerNotificationClient: PowerNotificationClient {
    private let center = UNUserNotificationCenter.current()
    func setDelegate(_ delegate: UNUserNotificationCenterDelegate) { center.delegate = delegate }
    func authorizationStatus() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }
    func requestAuthorization() async throws -> Bool { try await center.requestAuthorization(options: [.alert, .sound]) }
    func deliver(_ request: UNNotificationRequest) async throws { try await center.add(request) }
}

/// Optional, local-only notifications. Constructing or observing this object
/// never asks for permission. Only an explicit switch-on can request access.
@MainActor
final class PowerAlerts: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var enabled = false
    @Published private(set) var requestedEnabled = false
    @Published private(set) var chargeReminderRequested = false
    @Published var chargeTarget = 80 {
        didSet {
            let next = ChargeReminderRule(target: chargeTarget)
            if chargeTarget != next.target { chargeTarget = next.target }
            guard next.target != chargeRule.target else { return }
            chargeRule = next
            preferences.set(chargeTarget, forKey: "alerts.chargeTarget")
            preferences.removeObject(forKey: "alerts.remindedTarget")
        }
    }
    @Published private(set) var status = "通知已关闭"
    @Published var highPowerThreshold: Double = 50 {
        didSet {
            let normalized = PowerAlertRules.normalizedThreshold(highPowerThreshold)
            if highPowerThreshold != normalized { highPowerThreshold = normalized }
            rules.setHighPowerThreshold(normalized)
            preferences.set(normalized, forKey: "alerts.highPowerThreshold")
        }
    }

    private let notificationClient: any PowerNotificationClient
    private let preferences: UserDefaults
    private var rules = PowerAlertRules()
    private var chargeRule = ChargeReminderRule()
    private var authorized = false
    private var chargeReminderEnabled: Bool { authorized && chargeReminderRequested }
    private var requestingPermission = false
    private var authorizationTask: Task<Void, Never>?
    private var authorizationGeneration = 0

    init(preferences: UserDefaults = .standard, notificationClient: (any PowerNotificationClient)? = nil) {
        self.preferences = preferences
        self.notificationClient = notificationClient ?? SystemPowerNotificationClient()
        super.init()
        self.notificationClient.setDelegate(self)
        let stored = preferences.object(forKey: "alerts.highPowerThreshold") as? Double
        highPowerThreshold = PowerAlertRules.normalizedThreshold(stored ?? 50)
        rules.setHighPowerThreshold(highPowerThreshold)
        requestedEnabled = preferences.bool(forKey: "alerts.enabled")
        chargeReminderRequested = preferences.bool(forKey: "alerts.chargeReminder")
        let target = preferences.object(forKey: "alerts.chargeTarget") as? Int ?? 80
        let remindedTarget = preferences.object(forKey: "alerts.remindedTarget") as? Int
        chargeRule = ChargeReminderRule(target: target, didRemind: remindedTarget == target)
        chargeTarget = chargeRule.target
    }

    /// Restoring or revisiting settings only checks permission, never prompts.
    func restorePreferences() {
        guard requestedEnabled || chargeReminderRequested, authorizationTask == nil else { return }
        checkPermission(request: false)
    }

    func setEnabled(_ value: Bool) {
        requestedEnabled = value
        preferences.set(value, forKey: "alerts.enabled")
        updatePermission(enabling: value)
    }

    func setChargeReminder(_ value: Bool) {
        if value != chargeReminderRequested { chargeRule.resetPending() }
        chargeReminderRequested = value
        preferences.set(value, forKey: "alerts.chargeReminder")
        updatePermission(enabling: value)
    }

    private func updatePermission(enabling: Bool) {
        if !requestedEnabled && !chargeReminderRequested {
            authorizationGeneration &+= 1
            authorizationTask?.cancel()
            authorizationTask = nil
            requestingPermission = false
            applyPermission(false)
        } else if authorized {
            applyPermission(true)
        } else if enabling && !requestingPermission {
            // An explicit opt-in takes priority over a pending read-only restore.
            authorizationTask?.cancel()
            checkPermission(request: true)
        }
    }

    private func applyPermission(_ granted: Bool) {
        if granted != authorized { chargeRule.resetPending() }
        authorized = granted
        let anomaliesEnabled = granted && requestedEnabled
        if enabled != anomaliesEnabled {
            enabled = anomaliesEnabled
            rules.resetPending()
        }
        if !requestedEnabled && !chargeReminderRequested {
            status = "通知已关闭"
        } else if !granted {
            status = "提醒偏好已保存，请在系统设置 → 通知中允许 MacPowerFlow"
        } else if enabled {
            status = "异常持续 30 秒后提醒，同类提醒间隔至少 10 分钟"
        } else {
            status = "电量达标提醒已开启，每次接电提醒一次"
        }
    }

    private func checkPermission(request: Bool) {
        authorizationGeneration &+= 1
        let generation = authorizationGeneration
        requestingPermission = request
        status = "正在检查通知权限…"
        authorizationTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if generation == authorizationGeneration {
                    authorizationTask = nil
                    requestingPermission = false
                }
            }
            do {
                let granted: Bool
                if request {
                    granted = try await notificationClient.requestAuthorization()
                } else {
                    let result = await notificationClient.authorizationStatus()
                    granted = result == .authorized || result == .provisional
                }
                guard !Task.isCancelled, generation == authorizationGeneration else { return }
                applyPermission(granted)
            } catch {
                guard !Task.isCancelled, generation == authorizationGeneration else { return }
                applyPermission(false)
                status = "无法开启通知，请检查系统通知设置"
            }
        }
    }

    func observe(
        date: Date,
        isOnAC: Bool,
        batteryLevel: Int?,
        signedBatteryWatts: Double?,
        systemWatts: Double?,
        thermalState: ProcessInfo.ThermalState
    ) {
        // Clear a saved milestone even if the user unplugged while alerts were off.
        if chargeReminderEnabled || (!isOnAC && chargeRule.didRemind) {
            let hadReminded = chargeRule.didRemind
            if let event = chargeRule.observe(date: date, isOnAC: isOnAC, batteryLevel: batteryLevel) {
                deliver(event)
            } else if hadReminded && !chargeRule.didRemind {
                preferences.removeObject(forKey: "alerts.remindedTarget")
            }
        }
        guard enabled else { return }
        let level: PowerAlertThermalLevel
        switch thermalState {
        case .nominal: level = .nominal
        case .fair: level = .fair
        case .serious: level = .serious
        case .critical: level = .critical
        @unknown default:
            // Unknown future pressure levels must not become a high-temperature alert.
            rules.resetPending()
            return
        }
        let events = rules.observe(PowerAlertObservation(
            date: date, isOnAC: isOnAC, batteryLevel: batteryLevel,
            signedBatteryWatts: signedBatteryWatts, systemWatts: systemWatts,
            thermalLevel: level
        ))
        for event in events { deliver(event) }
    }

    private func deliver(_ event: PowerAlertEvent) {
        let content = UNMutableNotificationContent()
        switch event.kind {
        case .chargeTarget:
            guard let level = event.observedValue else { return }
            content.title = "已达到 \(chargeTarget)% 充电目标"
            content.body = "当前电量 \(Int(level))%。如需停止充电，可拔下电源。"
        case .highPower:
            content.title = "整机功耗持续偏高"
            content.body = "功耗已连续30秒达到 \(watts(event.threshold)) W 或以上，当前约 \(watts(event.observedValue)) W。"
        case .lowBattery:
            content.title = "电池电量较低"
            content.body = "当前使用电池供电，电量约 \(Int(event.observedValue ?? 0))%。"
        case .thermal:
            content.title = "系统热压力持续偏高"
            content.body = "macOS 已连续30秒报告较高热压力，可查看高负载进程和散热情况。"
        case .batteryAssist:
            content.title = "接通电源时仍在消耗电池"
            content.body = "电池已连续30秒辅助供电，当前约 \(watts(event.observedValue)) W。可检查充电器、线缆或整机负载。"
        }
        content.sound = .default
        content.threadIdentifier = "MacPowerFlow.PowerAlerts"
        let request = UNNotificationRequest(
            identifier: "MacPowerFlow.\(event.kind.rawValue).\(UUID().uuidString)",
            content: content, trigger: nil
        )
        Task { [weak self] in
            guard let self, canDeliver(event) else { return }
            do {
                try await notificationClient.deliver(request)
                if event.kind == .chargeTarget, chargeRule.didRemind, event.threshold == Double(chargeTarget) {
                    preferences.set(chargeTarget, forKey: "alerts.remindedTarget")
                }
            } catch {
                guard canDeliver(event) else { return }
                if event.kind == .chargeTarget {
                    // A rejected notification must not suppress the next genuine crossing.
                    chargeRule = ChargeReminderRule(target: chargeTarget)
                }
                status = "提醒未能发送，请检查系统通知设置"
            }
        }
    }

    private func canDeliver(_ event: PowerAlertEvent) -> Bool {
        if event.kind == .chargeTarget {
            return chargeReminderEnabled && chargeRule.didRemind && event.threshold == Double(chargeTarget)
        }
        return enabled
    }

    private func watts(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f", value)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
