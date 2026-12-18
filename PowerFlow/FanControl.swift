import Combine
import Foundation

/// Only a responsive app can renew continuous operation. The helper watches
/// the connection, the sensors and its own clock independently of this view.
@MainActor
final class FanControl: ObservableObject {
    private enum Request: Equatable, Sendable {
        case check, start(Int, Int), stop, recover
    }

    @Published private(set) var activePercent: Int?
    @Published private(set) var deadline: TimeInterval?
    @Published private(set) var startedAt: TimeInterval?
    @Published private(set) var trial = false
    @Published private var pending: Request?
    @Published private(set) var message = ""
    @Published private(set) var warning = false
    @Published private(set) var canBoost = false
    @Published private var pendingStop = false
    private let runner: MPFPrivilegedMetricsRunner
    private var polling: Task<Void, Never>?
    private var sequence = 0
    private var unconfirmedChecks = 0
    private var lastRequestFailed = false

    init(runner: MPFPrivilegedMetricsRunner = MPFPrivilegedMetricsRunner()) {
        self.runner = runner
    }

    var busy: Bool { pendingStop || (pending != nil && (pending != .check || activePercent == nil)) }
    var applying: Bool { if case .start = pending { return true }; return false }
    var restoring: Bool { pendingStop || pending == .stop || pending == .recover }
    var continuous: Bool { activePercent != nil && deadline == nil }
    var remaining: Int {
        guard let deadline else { return 0 }
        return max(0, Int(ceil(deadline - ProcessInfo.processInfo.systemUptime)))
    }
    var elapsed: Int { max(0, Int(ProcessInfo.processInfo.systemUptime - (startedAt ?? ProcessInfo.processInfo.systemUptime))) }
    var stateTitle: String? {
        if restoring { return "正在恢复自动" }
        if case let .start(percent, _) = pending { return "正在应用 \(percent)%" }
        if let percent = activePercent {
            let label = continuous ? "连续运行" : (trial ? "试转中" : "提速中")
            return "\(label) · \(percent)%"
        }
        if lastRequestFailed { return "提速未生效" }
        return nil
    }

    func check(automatic: Bool = false) {
        guard pending == nil, activePercent == nil, !automatic || (!lastRequestFailed && !canBoost) else { return }
        perform(.check)
    }

    func boost(percent: Int, minutes: Int) {
        guard canBoost, pending == nil, activePercent == nil,
              [70, 85, 100].contains(percent), [-1, 5, 10, 15].contains(minutes) else { return }
        perform(.start(percent, minutes == -1 ? -1 : minutes * 60))
    }

    func tryBriefly() {
        guard canBoost, pending == nil, activePercent == nil else { return }
        perform(.start(70, 20))
    }

    func recover() {
        guard pending == nil, activePercent == nil else { return }
        perform(.recover)
    }

    func restore() {
        if pending != nil {
            pendingStop = true
        } else if activePercent != nil {
            perform(.stop)
        }
    }

    func endSession() {
        sequence += 1
        polling?.cancel()
        polling = nil
        if activePercent != nil || applying || restoring {
            warning = true
            message = "提速连接已关闭，请核对当前风扇模式。"
        }
        runner.disconnectFanControl()
        activePercent = nil
        deadline = nil
        startedAt = nil
        pending = nil
        trial = false
        canBoost = false
        pendingStop = false
        unconfirmedChecks = 0
        lastRequestFailed = false
    }

    private func perform(_ request: Request) {
        guard pending == nil else { return }
        pending = request
        sequence += 1
        let ticket = sequence
        if request != .check || (activePercent == nil && unconfirmedChecks == 0) {
            lastRequestFailed = false
            message = ""
            warning = false
        }
        let response: @Sendable (Bool, Int, Int, String?) -> Void = { [weak self] success, actual, seconds, result in
            Task { @MainActor [weak self] in
                self?.receive(ticket: ticket, success: success, actual: actual, seconds: seconds, result: result)
            }
        }
        switch request {
        case .check: runner.queryFanBoost(completion: response)
        case let .start(percent, seconds): runner.setFanBoost(percent: percent, durationSeconds: seconds, completion: response)
        case .stop: runner.setFanBoost(percent: 0, durationSeconds: 0, completion: response)
        case .recover: runner.recoverFanAutomatic(completion: response)
        }
    }

    private func receive(ticket: Int, success: Bool, actual: Int, seconds: Int, result: String?) {
        guard ticket == sequence, let request = pending else { return }
        let wasActive = activePercent != nil
        let wasStarting = applying
        let wasTrial = trial
        let wasRecovering = unconfirmedChecks > 0
        pending = nil
        warning = !success || (actual == 0 && result != nil)
        message = result ?? (success ? "" : "操作未获确认，请检查风扇模式。")
        canBoost = success && actual == 0
        if success, [70, 85, 100].contains(actual), seconds == -1 || (1...900).contains(seconds) {
            activePercent = actual
            if startedAt == nil { startedAt = ProcessInfo.processInfo.systemUptime }
            if case let .start(_, duration) = request { trial = duration == 20 }
            deadline = seconds == -1 ? nil : ProcessInfo.processInfo.systemUptime + Double(seconds)
            unconfirmedChecks = 0
        } else {
            activePercent = nil
            startedAt = nil
            deadline = nil
            trial = false
            lastRequestFailed = wasStarting
            if !success && actual < 0 && (wasActive || request == .stop || request == .recover) {
                unconfirmedChecks = 3
            } else if actual == 0 {
                unconfirmedChecks = 0
                if result == nil && success && (wasActive || wasRecovering || request == .recover || request == .stop) {
                    message = wasTrial && request == .check ? "试转已结束，已恢复系统自动调节。" : "已恢复系统自动调节。"
                }
            }
        }
        if pendingStop {
            pendingStop = false
            if activePercent != nil { restore(); return }
        }
        scheduleCheck()
    }

    private func scheduleCheck() {
        polling?.cancel()
        guard activePercent != nil || unconfirmedChecks > 0 else { return }
        if activePercent == nil { unconfirmedChecks -= 1 }
        let delay = continuous ? 4 : max(1, min(4, remaining))
        polling = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.perform(.check)
        }
    }

    #if DEBUG
    func previewContinuous() {
        activePercent = 70
        startedAt = ProcessInfo.processInfo.systemUptime - 85
    }
    #endif
}
