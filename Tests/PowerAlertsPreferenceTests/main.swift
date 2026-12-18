import Foundation
import UserNotifications

@MainActor final class FakeNotificationClient: PowerNotificationClient {
    var status = UNAuthorizationStatus.denied
    var requests = 0
    var delivered: [UNNotificationRequest] = []
    var deliveryError: Error?
    var continuation: CheckedContinuation<Bool, Never>?
    func setDelegate(_ delegate: UNUserNotificationCenterDelegate) {}
    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization() async throws -> Bool {
        requests += 1
        return await withCheckedContinuation { continuation = $0 }
    }
    func deliver(_ request: UNNotificationRequest) async throws {
        if let deliveryError { throw deliveryError }
        delivered.append(request)
    }
}
@main struct Checks {
    @MainActor static func settle() async {
        for _ in 0..<8 { await Task.yield() }
    }
    @MainActor static func main() async {
        let suite = "mpf-alerts-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = FakeNotificationClient()
        let alerts = PowerAlerts(preferences: defaults, notificationClient: client)
        precondition(!alerts.enabled && !alerts.requestedEnabled)
        precondition(!alerts.chargeReminderRequested && alerts.chargeTarget == 80)
        alerts.restorePreferences()
        await settle()
        precondition(client.requests == 0)
        alerts.highPowerThreshold = 73
        alerts.setEnabled(true)
        await settle()
        precondition(alerts.requestedEnabled && !alerts.enabled && client.requests == 1)
        client.continuation?.resume(returning: false); client.continuation = nil
        await settle()
        precondition(alerts.requestedEnabled && !alerts.enabled)
        alerts.setEnabled(false)
        precondition(!defaults.bool(forKey: "alerts.enabled"))
        alerts.setEnabled(true)
        await settle()
        alerts.setEnabled(false)
        client.continuation?.resume(returning: true); client.continuation = nil
        await settle()
        precondition(!alerts.requestedEnabled && !alerts.enabled, "cancelled permission must not reactivate")
        defaults.set(true, forKey: "alerts.enabled")
        let restored = PowerAlerts(preferences: defaults, notificationClient: client)
        precondition(restored.highPowerThreshold == 73 && restored.requestedEnabled)
        let requestCount = client.requests
        client.status = .authorized
        restored.restorePreferences(); await settle()
        precondition(restored.enabled && client.requests == requestCount)
        client.status = .denied
        restored.restorePreferences(); await settle()
        precondition(!restored.enabled && restored.requestedEnabled)
        restored.setEnabled(false)
        precondition(!restored.requestedEnabled && !defaults.bool(forKey: "alerts.enabled"))
        print("PASS: default off, threshold restore, denial, cancellation, silent restore, revocation")

        @MainActor func feed(_ target: PowerAlerts, _ levels: [Int?], from start: Int, plugged: Bool = true) {
            for (i, level) in levels.enumerated() {
                target.observe(date: Date(timeIntervalSince1970: Double(start + i * 5)),
                               isOnAC: plugged, batteryLevel: level, signedBatteryWatts: 3,
                               systemWatts: 90, thermalState: .nominal)
            }
        }

        restored.chargeTarget = 84
        precondition(restored.chargeTarget == 85 && client.requests == requestCount)
        restored.setChargeReminder(true)
        await settle()
        precondition(client.requests == requestCount + 1 && restored.chargeReminderRequested)
        client.continuation?.resume(returning: true); client.continuation = nil
        client.status = .authorized
        await settle()
        precondition(!restored.enabled && !restored.requestedEnabled)
        feed(restored, [nil, 85, 85, 84, 85, 84, 85], from: 0)
        await settle()
        precondition(client.delivered.isEmpty, "Missing, initially high and fleeting spikes must not trigger")
        feed(restored, [86, 86, 84, 85, 85], from: 35)
        await settle()
        precondition(client.delivered.count == 1 && client.delivered[0].content.title.contains("85%"))
        precondition(client.delivered[0].content.body.contains("86%"))

        let relaunched = PowerAlerts(preferences: defaults, notificationClient: client)
        precondition(relaunched.chargeReminderRequested && relaunched.chargeTarget == 85)
        relaunched.restorePreferences()
        await settle()
        precondition(!relaunched.enabled && client.requests == requestCount + 1)
        feed(relaunched, [84, 85, 85], from: 60)
        await settle()
        precondition(client.delivered.count == 1, "Restart must not rearm this connection")
        feed(relaunched, [84], from: 75, plugged: false)
        feed(relaunched, [84, 85, 85], from: 80)
        await settle()
        precondition(client.delivered.count == 2, "A new connection should rearm")
        relaunched.setEnabled(true)
        precondition(relaunched.enabled && client.requests == requestCount + 1)
        feed(relaunched, [85, 85, 85], from: 100)
        relaunched.setChargeReminder(false)
        feed(relaunched, [85, 85, 85, 85], from: 115)
        await settle()
        precondition(client.delivered.count == 3 && client.delivered.last!.identifier.contains("highPower"))
        precondition(relaunched.enabled && !relaunched.chargeReminderRequested)
        print("PASS: charge-only opt-in, debounce, threshold persistence, restart, unplug, independent anomalies")

        relaunched.setEnabled(false)
        relaunched.setChargeReminder(true)
        relaunched.setEnabled(true)
        relaunched.setEnabled(false)
        await settle()
        precondition(client.requests == requestCount + 2, "Both switches share one authorization request")
        client.continuation?.resume(returning: true); client.continuation = nil
        await settle()
        relaunched.chargeTarget = 100
        feed(relaunched, [99, 100, 100], from: 140)
        await settle()
        precondition(!relaunched.enabled && client.delivered.count == 4)
        precondition(client.delivered.last!.content.title.contains("100%"))
        print("PASS: shared in-flight authorization, changed target, charge-only delivery at 100%")
        feed(relaunched, [99], from: 155, plugged: false)
        client.deliveryError = CocoaError(.userCancelled)
        feed(relaunched, [99, 100, 100], from: 160)
        await settle()
        precondition(client.delivered.count == 4 && defaults.object(forKey: "alerts.remindedTarget") == nil)
        client.deliveryError = nil
        feed(relaunched, [99, 100, 100], from: 175)
        await settle()
        precondition(client.delivered.count == 5)
        print("PASS: rejected notification does not suppress a later crossing")
    }
}
