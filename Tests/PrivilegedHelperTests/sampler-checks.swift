import Foundation

final class MockMetricsRunner: MPFPrivilegedMetricsRunner {
    var fanQueries = 0
    var fanCommands: [(Int, Int)] = []
    var fanCallback: MPFFanReply?
    override func queryFanBoost(completion: @escaping MPFFanReply) {
        fanQueries += 1
        fanCallback = completion
    }
    override func setFanBoost(percent: Int, durationSeconds: Int, completion: @escaping MPFFanReply) {
        fanCommands.append((percent, durationSeconds))
        fanCallback = completion
    }
    override func recoverFanAutomatic(completion: @escaping MPFFanReply) {
        fanCallback = completion
    }
    override func disconnectFanControl() {}
    var interval = 2
    var starts: [Int] = []
    var stops = 0
    var active = false
    var callback: MPFPrivilegedMetricsStateHandler?
    var dataCallback: MPFPrivilegedMetricsDataHandler?
    override func configureSamplingInterval(_ seconds: Int) -> Bool {
        guard !active, [2, 5, 10].contains(seconds) else { return false }
        interval = seconds; return true
    }
    override func startAllowingInstallation(_ allowInstallation: Bool, dataHandler: @escaping MPFPrivilegedMetricsDataHandler, stateHandler: @escaping MPFPrivilegedMetricsStateHandler) {
        assert(!allowInstallation)
        starts.append(interval); active = true; callback = stateHandler; dataCallback = dataHandler
        stateHandler(.running, nil)
    }
    override func stop() {
        stops += 1; callback?(.stopping, nil)
    }
    func finishStop() { active = false; callback?(.idle, nil) }
}

@main struct SamplerChecks {
    @MainActor static func main() async throws {
        let runner = MockMetricsRunner()
        let sampler = PrivilegedPowerSampler(runner: runner)
        assert(!sampler.setSamplingInterval(seconds: 99))
        assert(sampler.setSamplingInterval(seconds: 5) && runner.starts.isEmpty)
        assert(sampler.start(onSample: { _ in }, onStateChange: { _ in }, completion: { assert($0 == nil) }))
        assert(runner.starts == [5])
        let oldCallback = runner.callback
        assert(sampler.setSamplingInterval(seconds: 10))
        assert(runner.stops == 1 && sampler.state == .stopping)
        assert(sampler.setSamplingInterval(seconds: 2)) // latest desired interval wins
        runner.finishStop()
        assert(runner.starts == [5, 2] && sampler.state == .running)
        oldCallback?(.failed, "old queued callback")
        assert(sampler.state == .running)
        assert(sampler.setSamplingInterval(seconds: 10))
        sampler.stop() // explicit stop revokes pending automatic cadence restart
        runner.finishStop()
        assert(runner.starts == [5, 2] && sampler.state == .idle)
        assert(sampler.setSamplingInterval(seconds: 5))
        assert(runner.starts == [5, 2])
        print("PASS: cadence restarts real runner facade, latest cadence wins, idle configuration cannot start, explicit stop cancels restart, stale callbacks rejected")

        let controls = FanControl(runner: runner)
        controls.boost(percent: 70, minutes: 5)
        assert(runner.fanCommands.isEmpty)
        controls.check()
        runner.fanCallback?(true, 0, 0, nil)
        try await Task.sleep(for: .milliseconds(30))
        assert(controls.canBoost)
        controls.boost(percent: 75, minutes: 5)
        controls.boost(percent: 85, minutes: 10)
        assert(runner.fanCommands.count == 1 && runner.fanCommands[0] == (85, 600))
        runner.fanCallback?(false, -1, 0, "firmware denied")
        try await Task.sleep(for: .milliseconds(1200))
        assert(runner.fanQueries == 1 && controls.warning && !controls.canBoost &&
               controls.message == "firmware denied" && !controls.busy)
        controls.check(automatic: true)
        assert(controls.stateTitle == "提速未生效" && runner.fanQueries == 1)
        controls.check()
        runner.fanCallback?(true, 0, 0, nil)
        try await Task.sleep(for: .milliseconds(30))
        controls.boost(percent: 70, minutes: 5)
        controls.restore()
        runner.fanCallback?(true, 70, 300, nil)
        try await Task.sleep(for: .milliseconds(30))
        assert(controls.activePercent == 70 && runner.fanCommands.last?.0 == 0 && controls.busy)
        runner.fanCallback?(false, -1, 0, "unknown state")
        try await Task.sleep(for: .milliseconds(1200))
        assert(runner.fanQueries == 3 && controls.warning)
        controls.endSession()
        runner.fanCallback?(true, 70, 300, nil)
        try await Task.sleep(for: .milliseconds(30))
        assert(controls.activePercent == nil && !controls.canBoost && !controls.busy)
        print("PASS: boost requires preflight, rejection remains visible, queued stop, recovery poll and stale response handling")
        controls.check()
        runner.fanCallback?(true, 0, 0, nil)
        try await Task.sleep(for: .milliseconds(40))
        controls.boost(percent: 85, minutes: -1)
        assert(controls.applying && runner.fanCommands.last?.1 == -1)
        runner.fanCallback?(true, 85, -1, nil)
        try await Task.sleep(for: .milliseconds(4250))
        assert(controls.continuous && controls.stateTitle == "连续运行 · 85%" && runner.fanQueries == 5)
        runner.fanCallback?(true, 85, -1, nil)
        try await Task.sleep(for: .milliseconds(40))
        controls.restore()
        assert(controls.restoring && runner.fanCommands.last?.0 == 0)
        runner.fanCallback?(true, 0, 0, nil)
        try await Task.sleep(for: .milliseconds(40))
        assert(!controls.continuous && controls.message.contains("已恢复"))
        controls.tryBriefly()
        assert(runner.fanCommands.last?.1 == 20)
        runner.fanCallback?(true, 70, 20, nil)
        try await Task.sleep(for: .milliseconds(40))
        assert(controls.trial && !controls.continuous && controls.remaining > 0)
        controls.endSession()
        print("PASS: continuous client heartbeat, visible status, stop, stable handback and short-trial UI")
    }
}
