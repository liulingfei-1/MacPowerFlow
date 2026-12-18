import Darwin
import Foundation

private final class SimulatedFans: FanDevice {
    var fans = Fan.allCases
    var manual = [false, false]
    var targets = [0.0, 0.0]
    var measured = [0.0, 0.0]
    var maximum = [5779.0, 6241.0]
    var writes: [String] = []
    var unsafe = false
    var denied: Fan?
    var ignored: Fan?
    var stuck: Fan?
    var badMode: Fan?
    var missing: Fan?
    var ticks = 0
    var onTick: ((Int) -> Void)?
    var delayManual = false
    var delayTarget = false
    func waitForUpdate() { ticks += 1; onTick?(ticks) }
    func checkSafety() throws {
        if unsafe { throw FanBoostFailure("thermal protection") }
    }
    func isManual(_ fan: Fan) throws -> Bool { manual[fan.rawValue] }
    func read(_ fan: Fan) throws -> FanReading {
        if missing == fan { throw FanBoostFailure("missing sensor") }
        let i = fan.rawValue
        return FanReading(minRPM: 1200, maxRPM: maximum[i], rpm: measured[i],
                          target: targets[i], manual: manual[i])
    }
    func setManual(_ value: Bool, for fan: Fan) throws {
        let i = fan.rawValue
        writes.append("mode\(i)=\(value)")
        if !value && stuck == fan { throw FanBoostFailure("failed to restore") }
        if value && (badMode == fan || delayManual) { return }
        manual[i] = value
    }
    func setTarget(_ rpm: Int, for fan: Fan) throws {
        writes.append("target\(fan.rawValue)=\(rpm)")
        if denied == fan { throw FanBoostFailure("write rejected") }
        if ignored != fan && !delayTarget { targets[fan.rawValue] = Double(rpm) }
    }
}

private final class SimulatedGuard: FanWatchdog {
    var masks: [UInt8] = []
    var failed = false
    var stopped = false
    func protect(mask: UInt8) throws {
        if failed { throw FanBoostFailure("guard lost") }
        masks.append(mask)
    }
    func finish() { stopped = true }
}

private final class Rig {
    let fans = SimulatedFans()
    let guardProcess = SimulatedGuard()
    var connected = true
    var now = 100.0
    let owner = UUID()
    lazy var session = FanBoostSession(makeDevice: { [unowned self] in fans },
        makeGuard: { [unowned self] _ in guardProcess }, now: { [unowned self] in now })
    func request(_ preset: (Int, Int)? = (70, 300), as client: UUID? = nil) -> FanBoostStatus {
        session.handle(owner: client ?? owner, preset: preset, connected: { [unowned self] in connected })
    }
}

enum FanBoostChecks {
    private static func expect(_ test: Bool, _ message: String) {
        if !test { fatalError(message) }
    }

    static func run() throws {
        for count: Double in [0, 1.5, 3, .nan, .infinity] {
            expect((try? Fan.installed(count)) == nil, "invalid fan count")
        }
        try AppleFanDevice.thermalCheck(cpu: [61], gpu: [59], battery: [], hasBattery: false, state: .fair)
        for values: ([Double], [Double], [Double], ProcessInfo.ThermalState) in [
            ([60], [45], [], .nominal), ([], [40], [24], .nominal),
            ([55], [], [24], .nominal), ([50, 90], [60], [23], .nominal),
            ([60], [85], [30], .nominal), ([61], [60], [45], .nominal),
            ([60], [.nan], [30], .nominal), ([62], [55], [34], .serious)] {
            let result: Void? = try? AppleFanDevice.thermalCheck(cpu: values.0, gpu: values.1,
                battery: values.2, hasBattery: true, state: values.3)
            expect(result == nil, "missing/hot sensor must deny boost")
        }
        let mode = try FanWrite.mode(.first, lowercase: false, manual: true).packet()
        let lower = try FanWrite.mode(.second, lowercase: true, manual: false).packet()
        let rpm = try FanWrite.target(.second, 5304).packet()
        let decoded = withUnsafeBytes(of: rpm.bytes) { $0.loadUnaligned(as: Float.self) }
        expect(mode.key == 0x46304d64 && mode.data8 == 6 && mode.bytes.0 == 1 && mode.keyInfo.dataSize == 1,
               "SMC mode encoding")
        expect(lower.key == 0x46316d64 && lower.bytes.0 == 0, "lowercase automatic mode")
        expect(rpm.key == 0x46315467 && rpm.data8 == 6 && decoded == 5304 && rpm.keyInfo.dataSize == 4,
               "SMC float target encoding")
        expect((try? FanWrite.target(.first, 0).packet()) == nil, "no zero target")
        for preset in [(0, 300), (70, 0), (71, 300), (100, 901), (-1, -1), (Int.max, Int.min)] {
            let rig = Rig()
            expect(!rig.request(preset).success && rig.fans.writes.isEmpty, "invalid request must never write")
        }
        for setup: (Rig) -> Void in [
            { $0.fans.maximum[1] = .nan }, { $0.fans.measured[0] = 4200 },
            { $0.fans.targets[1] = 5500 }, { $0.fans.manual[1] = true },
            { $0.fans.missing = .second }, { $0.fans.unsafe = true },
            { $0.connected = false }, { $0.guardProcess.failed = true }
        ] {
            let rig = Rig()
            setup(rig)
            expect(!rig.request().success && rig.fans.writes.isEmpty, "preflight did not fail closed")
        }
        let lag = Rig()
        lag.fans.fans = [.first]
        lag.fans.delayManual = true
        lag.fans.delayTarget = true
        lag.fans.onTick = { [unowned lag] tick in
            if tick == 4 { lag.fans.manual[0] = true }
            if tick == 9 { lag.fans.targets[0] = 4045 }
        }
        let trial = lag.request((70, 20))
        expect(trial.success && trial.remaining == 20, "late mode and target acknowledgements")
        expect(!lag.session.recover(connected: { true }).success, "no takeover of an existing session")
        lag.fans.measured[0] = 4045
        lag.now += 20
        expect(lag.session.check().success && !lag.fans.manual[0], "trial timeout and release")
        expect(!lag.request((85, 20)).success, "test restricted to 70 percent")
        let orphan = Rig()
        orphan.fans.manual[0] = true
        expect(!orphan.session.recover(connected: { false }).success && orphan.fans.writes.isEmpty, "recovery needs a connection")
        expect(orphan.session.recover(connected: { true }).success && orphan.fans.writes == ["mode0=false"], "only release manual fan")
        let stale = Rig()
        stale.fans.delayManual = true
        stale.fans.onTick = { [unowned stale] tick in
            if tick == 15 { stale.fans.manual[0] = true }
        }
        let late = stale.request()
        expect(!late.success && !stale.session.active && !stale.fans.manual[0] && stale.guardProcess.stopped &&
               stale.fans.writes.filter { $0 == "mode0=false" }.count == 2,
               "late first-fan manual state must be detected and compensated before disarming")
        print("PASS: delayed mode, delayed target, 20-second trial, late manual transition during recovery, isolated handback")
        let sustained = Rig()
        let lease = sustained.request((85, -1))
        expect(lease.success && lease.remaining == -1 && lease.percent == 85, "continuous status")
        sustained.fans.measured = sustained.fans.targets
        for _ in 0..<500 {
            sustained.now += 4
            expect(sustained.session.check().success && sustained.request(nil).remaining == -1,
                   "continuous must stay active beyond 15 minutes")
        }
        sustained.now += 24
        expect(!sustained.request(nil, as: UUID()).success, "foreign heartbeat refused")
        sustained.now += 2
        expect(!sustained.request(nil).success && !sustained.session.active &&
               sustained.fans.manual == [false, false], "a late owner cannot reactivate a timed out session")
        let stopped = Rig()
        expect(stopped.request((70,-1)).success && stopped.request((0,0)).success &&
               stopped.fans.manual == [false,false], "user ends continuous boost")
        print("PASS: 2,000 seconds of continuous operation, owner heartbeat, timeout, stop and stable release")
        let single = Rig()
        single.fans.fans = try Fan.installed(1)
        single.fans.maximum[0] = 3100
        expect(single.request().success && single.fans.targets == [2170, 0], "one fan desktop")
        expect(single.request((0,0)).success && single.fans.manual == [false, false], "single fan released")
        let cancelled = Rig()
        var checks = 0
        let cancelledStatus = cancelled.session.handle(owner: cancelled.owner, preset: (70, 300)) {
            checks += 1
            return checks < 4
        }
        expect(!cancelledStatus.success && cancelled.fans.writes.isEmpty && !cancelled.session.active,
               "lost XPC during watchdog acknowledgement must not mutate")
        let rig = Rig()
        expect(rig.request(nil).success && rig.fans.writes.isEmpty, "read-only status")
        expect(rig.request().success && rig.fans.targets == [4045, 4368], "individual fan goals")
        expect(rig.guardProcess.masks.first == 1 && rig.guardProcess.masks.contains(3), "guardian armed before writes")
        rig.fans.measured = rig.fans.targets
        rig.now += 299
        expect(rig.request(nil).remaining == 1, "countdown")
        expect(!rig.request((100, 900)).success, "no silent extension")
        rig.session.disconnected(UUID())
        let stranger = UUID()
        let writesBefore = rig.fans.writes
        for otherRequest: (Int, Int)? in [nil, (0, 0), (85, 600)] {
            let refused = rig.request(otherRequest, as: stranger)
            expect(!refused.success && refused.percent == -1 && refused.remaining == 0 &&
                   rig.session.active && rig.fans.writes == writesBefore, "another client cannot read or change this boost")
        }
        rig.now += 1
        expect(rig.session.check().success && !rig.session.active && rig.guardProcess.stopped, "timed reset")
        expect(rig.fans.manual == [false, false], "automatic mode at expiry")
        for setup: (Rig) -> Void in [
            { $0.fans.denied = .second }, { $0.fans.ignored = .second }, { $0.fans.badMode = .second }
        ] {
            let broken = Rig()
            setup(broken)
            expect(!broken.request().success && broken.fans.manual == [false, false], "partial rollback")
        }
        for event: (Rig) -> Void in [
            { $0.fans.unsafe = true }, { $0.fans.missing = .first }, { $0.connected = false },
            { $0.guardProcess.failed = true }, { $0.now += 15 }, { $0.fans.targets[0] += 50 }
        ] {
            let rig = Rig()
            expect(rig.request((85, 600)).success, "start prior to interruption")
            event(rig)
            expect(!rig.session.check().success && !rig.session.active && rig.fans.manual == [false, false],
                   "sensor, motor, owner or watchdog failure must restore automatic")
        }
        let retry = Rig()
        expect(retry.request((100, 900)).success, "maximum speed")
        retry.fans.stuck = .first
        let notRestored = retry.request((0, 0))
        expect(!notRestored.success && notRestored.percent == -1 && retry.fans.manual == [true, false],
               "failed restoration visible and other fan released")
        retry.fans.stuck = nil
        expect(retry.session.check().success && !retry.session.active, "restore retry")
        let lost = Rig()
        expect(lost.request().success, "start before loss")
        lost.session.disconnected(lost.owner)
        expect(lost.fans.manual == [false, false], "XPC invalidation")
        let sleep = Rig()
        expect(sleep.request().success, "start before sleep")
        sleep.session.finish("sleep")
        expect(sleep.fans.manual == [false, false] && !sleep.session.active, "sleep rollback")
        for sequence: [UInt8] in [[1, 3, 0], [1], [1, 3], [1, 3, 4]] {
            let input = Pipe(), output = Pipe()
            expect(fcntl(output.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0, "pipe protection")
            try input.fileHandleForWriting.write(contentsOf: Data(sequence))
            try input.fileHandleForWriting.close()
            var restored: UInt8 = 0
            let result = FanBoostGuard.monitor(input: input.fileHandleForReading.fileDescriptor,
                                               output: output.fileHandleForWriting.fileDescriptor,
                                               timeout: 20, restore: { restored = $0; return 0 })
            expect(result == 0 && restored == (sequence.last == 0 ? 0 : sequence.count == 1 ? 1 : 3),
                   "child EOF and malformed input recovery")
        }
        let timeout = Pipe(), output = Pipe()
        try timeout.fileHandleForWriting.write(contentsOf: Data([1]))
        var recovered = false
        _ = FanBoostGuard.monitor(input: timeout.fileHandleForReading.fileDescriptor,
                                  output: output.fileHandleForWriting.fileDescriptor, timeout: 20,
                                  restore: { recovered = $0 == 1; return 0 })
        expect(recovered, "watchdog heartbeat timeout")
        print("PASS: simulated single and dual fans, thermal limits, SMC packets, ownership, rollback, watchdog EOF/timeout")
        if CommandLine.arguments.contains("--live-query") {
            // A read-only result can legitimately be unavailable on a fanless
            // Mac, an unrecognized firmware layout or while the Mac is hot.
            do { try readOnlyPreflight() }
            catch { print("READ-ONLY: fan preflight unavailable: \(error.localizedDescription)") }
        }
    }

    private static func readOnlyPreflight() throws {
            let probe = try AppleFanDevice()
            for fan in probe.fans {
                let value = try probe.read(fan)
                print("READ-ONLY: fan \(fan.rawValue), range \(value.minRPM)-\(value.maxRPM), manual=\(value.manual)")
            }
            try probe.checkSafety()
            print("READ-ONLY: thermal preflight confirmed")
    }
}
