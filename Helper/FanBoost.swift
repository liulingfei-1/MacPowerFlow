import Darwin
import Foundation
import IOKit
import IOKit.ps

typealias FanBoostReply = (Bool, Int, Int, String?) -> Void

struct FanBoostStatus {
    let success: Bool
    let percent: Int
    let remaining: Int
    let message: String?

    init(_ success: Bool, _ percent: Int = 0, _ remaining: Int = 0, _ message: String? = nil) {
        self.success = success
        self.percent = percent
        self.remaining = remaining
        self.message = message
    }
}

struct FanBoostFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Fan: Int, CaseIterable {
    case first = 0, second = 1
    var mask: UInt8 { 1 << rawValue }

    static func installed(_ count: Double) throws -> [Fan] {
        if count == 1 { return [.first] }
        if count == 2 { return [.first, .second] }
        throw FanBoostFailure(count == 0 ? "本机没有风扇。" : "风扇数量未知或不受支持。")
    }
}

struct FanReading {
    let minRPM: Double
    let maxRPM: Double
    let rpm: Double
    let target: Double
    let manual: Bool

    func proposedTarget(_ percent: Int) throws -> Int {
        guard (100...3500).contains(minRPM), (2000...9000).contains(maxRPM),
              minRPM < maxRPM, (0...maxRPM + 200).contains(rpm), (0...maxRPM).contains(target) else {
            throw FanBoostFailure("风扇限值或转速异常。")
        }
        let desired = (maxRPM * Double(percent) / 100).rounded(.down)
        guard desired >= minRPM, desired >= max(rpm, target) else {
            throw FanBoostFailure("风扇已在更高转速运行，不能通过提速降低转速。")
        }
        return Int(desired)
    }
}

protocol FanDevice: AnyObject {
    var fans: [Fan] { get }
    func checkSafety() throws
    func read(_ fan: Fan) throws -> FanReading
    func isManual(_ fan: Fan) throws -> Bool
    func setManual(_ manual: Bool, for fan: Fan) throws
    func setTarget(_ rpm: Int, for fan: Fan) throws
    func waitForUpdate()
}

enum FanWrite {
    case mode(Fan, lowercase: Bool, manual: Bool)
    case target(Fan, Int)

    // Only mode and target keys for the two supported fans. No arbitrary key.
    func packet() throws -> SMCKeyData_t {
        var request = SMCKeyData_t()
        request.data8 = 6 // SMC write bytes
        switch self {
        case let .mode(fan, lowercase, manual):
            request.key = (fan == .first ? 0x46304d64 : 0x46314d64) | (lowercase ? 0x2000 : 0)
            request.keyInfo.dataSize = 1
            request.bytes.0 = manual ? 1 : 0
        case let .target(fan, rpm):
            guard (1400...9000).contains(rpm) else { throw FanBoostFailure("风扇目标超出范围。") }
            request.key = fan == .first ? 0x46305467 : 0x46315467 // F0Tg, F1Tg
            request.keyInfo.dataSize = 4
            withUnsafeMutableBytes(of: &request.bytes) { $0.storeBytes(of: Float(rpm), as: Float.self) }
        }
        return request
    }
}

final class AppleFanDevice: FanDevice {
    private let connection: io_connect_t
    private(set) var fans: [Fan] = []
    private var lowercase = [Fan: Bool]()
    private var cpuKeys: [String] = []
    private var gpuKeys: [String] = []
    private var batteryKeys: [String] = []
    private let hasBattery: Bool
    // FourCC values for the verified Apple Silicon firmware fields.
    private let float: UInt32 = 0x666c7420
    private let byte: UInt32 = 0x75693820

    private static func internalBattery() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            let installed = IORegistryEntryCreateCFProperty(service, "BatteryInstalled" as CFString,
                kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
            if installed?.boolValue != false { return true }
        }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() else { return true }
        for source in sources as Array {
            guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                    as? [String: Any] else { return true }
            if details["Type"] as? String == "InternalBattery" { return true }
        }
        return false
    }

    private static func machine(_ name: String) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        var size = buffer.count
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0, size > 0, size <= buffer.count,
              buffer[size - 1] == 0 else { return "" }
        return String(cString: buffer)
    }

    init() throws {
        guard Self.machine("machdep.cpu.brand_string").hasPrefix("Apple M") else {
            throw FanBoostFailure("当前仅支持兼容的 Apple 芯片 Mac。")
        }
        hasBattery = Self.internalBattery()
        connection = SMCOpen()
        guard connection != 0 else { throw FanBoostFailure("无法连接风扇控制器。") }
        fans = try Fan.installed(value("FNum", type: byte))
        for fan in fans {
            var info = SMCKeyData_keyInfo_t()
            let result = SMCGetKeyInfo(connection, "F\(fan.rawValue)md", &info)
            guard result == KERN_SUCCESS || result == kIOReturnNotFound else {
                throw FanBoostFailure("风扇模式键不可用。")
            }
            lowercase[fan] = result == KERN_SUCCESS
        }
    }

    deinit { if connection != 0 { SMCClose(connection) } }

    private func value(_ key: String, type: UInt32, writable: Bool = false) throws -> Double {
        var reading = SMCNumericValue_t()
        guard SMCReadNumericValue(connection, key, &reading) == KERN_SUCCESS,
              reading.dataType == type, reading.dataSize == (type == float ? 4 : 1),
              reading.value.isFinite else { throw FanBoostFailure("风扇或温度读数不可用。") }
        if writable {
            var info = SMCKeyData_keyInfo_t()
            guard SMCGetKeyInfo(connection, key, &info) == KERN_SUCCESS,
                  info.dataType == type, info.dataSize == reading.dataSize,
                  UInt8(bitPattern: info.dataAttributes) & 0xc0 == 0xc0 else {
                throw FanBoostFailure("此固件不支持直接调节风扇。")
            }
        }
        return reading.value
    }

    private func temperature(_ key: String) throws -> Double {
        var item = SMCNumericValue_t()
        guard SMCReadNumericValue(connection, key, &item) == KERN_SUCCESS,
              (item.dataType == float && item.dataSize == 4) ||
              (item.dataType == 0x73703738 && item.dataSize == 2) else {
            throw FanBoostFailure("温度读数不可用，已停止提速。")
        }
        return item.value
    }

    static func thermalCheck(cpu: [Double], gpu: [Double], battery: [Double], hasBattery: Bool,
                             state: ProcessInfo.ThermalState) throws {
        guard state == .nominal || state == .fair else { throw FanBoostFailure("系统热压力较高。") }
        guard !cpu.isEmpty, !gpu.isEmpty, !hasBattery || !battery.isEmpty else {
            throw FanBoostFailure("缺少温度保护所需的传感器。")
        }
        guard cpu.allSatisfy({ (1..<90).contains($0) }), gpu.allSatisfy({ (1..<85).contains($0) }),
              battery.allSatisfy({ (1..<45).contains($0) }) else {
            throw FanBoostFailure("芯片或电池温度超出提速保护范围。")
        }
    }

    func checkSafety() throws {
        guard try value("FNum", type: byte) == Double(fans.count) else {
            throw FanBoostFailure("风扇数量发生变化。")
        }
        // Keep the sensors that were valid at preflight. Losing one during a
        // boost is a safety failure, even when others are still available.
        if cpuKeys.isEmpty {
            func present(_ key: String) -> Bool { (try? temperature(key)).map { $0 > 0 } == true }
            // Sensor candidates cross-checked with Stats, Modules/Sensors/values.swift
            // 1cda8ce6076375aa2cbf4b89ec82792db4c806ad (MIT). Never infer temperatures
            // from an arbitrary readable SMC key or an unrelated sensor.
            cpuKeys = ["TCMz", "Tp0P", "Tp0Q", "Tp0T", "Tp0Y", "Te02", "Te05",
                       "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0G", "Tp0V", "Tp0b", "Tp0e",
                       "Tp1h", "Tp1l", "Tp1p", "Tp1t", "Te07", "Te09", "Te0P"].filter(present)
            gpuKeys = ["Tg0D", "Tg0C", "Tg0P", "Tg1P", "Tg04", "Tg05", "Tg0f", "Tg0j",
                       "Tg0L", "Tg0T", "Tg0b", "Tg0d", "Tg07", "Tg09", "Tg0G", "Tg0H",
                       "Tg0K", "Tg0U", "Tg0X", "Tg1U", "Tg1Y", "Tg1k"].filter(present)
            if hasBattery { batteryKeys = ["TB0T", "TB1T", "TB2T"].filter(present) }
        }
        try Self.thermalCheck(cpu: cpuKeys.map(temperature), gpu: gpuKeys.map(temperature),
                              battery: batteryKeys.map(temperature), hasBattery: hasBattery,
                              state: ProcessInfo.processInfo.thermalState)
    }

    func isManual(_ fan: Fan) throws -> Bool {
        guard let lower = lowercase[fan] else { throw FanBoostFailure("风扇不存在。") }
        let mode = try value("F\(fan.rawValue)" + (lower ? "md" : "Md"), type: byte, writable: true)
        guard mode == 0 || mode == 1 else { throw FanBoostFailure("风扇模式不支持直接切换。") }
        return mode == 1
    }

    func read(_ fan: Fan) throws -> FanReading {
        let prefix = "F\(fan.rawValue)"
        return try FanReading(minRPM: value(prefix + "Mn", type: float),
                              maxRPM: value(prefix + "Mx", type: float),
                              rpm: value(prefix + "Ac", type: float),
                              target: value(prefix + "Tg", type: float, writable: true),
                              manual: isManual(fan))
    }

    func waitForUpdate() { usleep(100_000) }

    func setManual(_ manual: Bool, for fan: Fan) throws {
        // An initial automatic reading may predate a just-issued manual write.
        // Always issue a compensating zero for every mode we tried to change.
        if manual, try isManual(fan) { throw FanBoostFailure("风扇已由其他程序控制。") }
        guard let lower = lowercase[fan] else { throw FanBoostFailure("风扇不存在。") }
        try send(.mode(fan, lowercase: lower, manual: manual))
    }

    func setTarget(_ rpm: Int, for fan: Fan) throws {
        let reading = try read(fan)
        guard reading.manual, Double(rpm) >= max(reading.minRPM, reading.rpm, reading.target),
              Double(rpm) <= reading.maxRPM else { throw FanBoostFailure("风扇模式或目标已变化。") }
        try send(.target(fan, rpm))
    }

    private func send(_ write: FanWrite) throws {
        guard geteuid() == 0 else { throw FanBoostFailure("只有系统增强服务可以调节风扇。") }
        var input = try write.packet()
        var output = SMCKeyData_t()
        let size = MemoryLayout<SMCKeyData_t>.stride
        var length = size
        let result = IOConnectCallStructMethod(connection, UInt32(KERNEL_INDEX_SMC), &input,
                                               size, &output, &length)
        guard result == KERN_SUCCESS, length == size, output.result == 0 else {
            throw FanBoostFailure("系统或固件拒绝了风扇调节。")
        }
    }
}

protocol FanWatchdog: AnyObject {
    func protect(mask: UInt8) throws
    func finish()
}

// Attempt every touched fan even when the other one is not responding. Never
// write zero RPM. Only a verified return to automatic mode clears ownership.
@discardableResult
func restoreAutomatic(_ device: FanDevice, mask: UInt8) -> UInt8 {
    guard mask != 0 else { return 0 }
    var pending = mask
    var confirmed: UInt8 = 0
    var stable = [Fan: Int]()
    // A mode write can be acknowledged before the SMC starts reporting it.
    // Disarm only after explicit compensation and a continuous stable window.
    for tick in 0..<18 {
        for fan in device.fans where pending & fan.mask != 0 {
            if tick % 5 == 0, (confirmed & fan.mask == 0 || stable[fan, default: 0] == 0) {
                do { try device.setManual(false, for: fan); confirmed |= fan.mask } catch {}
            }
        }
        device.waitForUpdate()
        for fan in device.fans where mask & fan.mask != 0 {
            if (try? device.isManual(fan)) == false, confirmed & fan.mask != 0 {
                stable[fan, default: 0] += 1
                if stable[fan, default: 0] >= 10 { pending &= ~fan.mask }
            } else {
                stable[fan] = 0
                pending |= fan.mask
            }
        }
        if pending == 0 { break }
    }
    return pending
}

// All access is serialized by FanBoostCoordinator. Unit tests use fake devices,
// a fake watchdog and a controllable monotonic clock.
final class FanBoostSession {
    private let makeDevice: () throws -> FanDevice
    private let makeGuard: (Bool) throws -> FanWatchdog
    private let now: () -> TimeInterval
    private var device: FanDevice?
    private var watchdog: FanWatchdog?
    private var targets = [Fan: Int]()
    private var owner: UUID?
    private var percent = 0
    private var deadline: TimeInterval = 0
    private var continuous = false
    private let heartbeatLimit: TimeInterval = 25
    private var started: TimeInterval = 0
    private var mask: UInt8 = 0
    private var lastReason: String?
    private var restoring = false
    private var connected: (() -> Bool)?
    var active: Bool { owner != nil }

    init(makeDevice: @escaping () throws -> FanDevice, makeGuard: @escaping (Bool) throws -> FanWatchdog,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.makeDevice = makeDevice
        self.makeGuard = makeGuard
        self.now = now
    }

    private func state(_ success: Bool, _ message: String? = nil) -> FanBoostStatus {
        if restoring {
            return FanBoostStatus(false, -1, 0, "未能确认风扇恢复自动，正在重试。请检查风扇模式。")
        }
        let left = active ? (continuous ? -1 : Int(max(0, ceil(deadline - now())))) : 0
        return FanBoostStatus(success, percent, left, message)
    }

    private func automatic(_ device: FanDevice, fan: Fan) throws -> FanReading {
        let reading = try device.read(fan)
        guard !reading.manual else { throw FanBoostFailure("其他程序已在控制风扇，无法接管。") }
        return reading
    }

    // Separate, explicit recovery for a user-confirmed manual mode with
    // no live boost session. A read-only query can never initiate it.
    func recover(connected: () -> Bool) -> FanBoostStatus {
        guard !active, connected() else {
            return FanBoostStatus(false, -1, 0, "仍有提速任务或连接已关闭，请先检查当前任务。")
        }
        do {
            let probe = try makeDevice()
            var manual: UInt8 = 0
            for fan in probe.fans where try probe.isManual(fan) { manual |= fan.mask }
            guard connected() else { throw FanBoostFailure("连接已断开。") }
            guard restoreAutomatic(probe, mask: manual) == 0 else {
                throw FanBoostFailure("未能确认恢复自动。请检查其他风扇工具并重新检测。")
            }
            lastReason = nil
            return FanBoostStatus(true)
        } catch { return FanBoostStatus(false, -1, 0, error.localizedDescription) }
    }

    func handle(owner client: UUID, preset: (Int, Int)?, connected: @escaping () -> Bool) -> FanBoostStatus {
        guard connected() else { return FanBoostStatus(false, -1, 0, "连接已断开。") }
        if let owner, owner != client {
            return FanBoostStatus(false, -1, 0, "提速由另一个连接管理。")
        }
        guard let (value, seconds) = preset else {
            if active {
                // Only a live owner can renew. A late heartbeat must not revive an expired boost.
                if continuous, !restoring, now() < deadline { deadline = now() + heartbeatLimit }
                return check()
            }
            do {
                let probe = try makeDevice()
                for fan in probe.fans { _ = try automatic(probe, fan: fan).proposedTarget(100) }
                try probe.checkSafety()
                return state(true, lastReason)
            } catch { return FanBoostStatus(false, -1, 0, error.localizedDescription) }
        }
        if value == 0 && seconds == 0 {
            guard active else { return handle(owner: client, preset: nil, connected: connected) }
            return finish(nil)
        }
        guard [70, 85, 100].contains(value), [-1, 300, 600, 900].contains(seconds) || (value == 70 && seconds == 20) else {
            return state(false, "请选择可用的提速档位和时长。")
        }
        guard !active else { return state(false, "请先恢复自动，再重新设置提速。") }
        do {
            let device = try makeDevice()
            try device.checkSafety()
            var proposed = [Fan: Int]()
            for fan in device.fans {
                let reading = try automatic(device, fan: fan)
                proposed[fan] = try reading.proposedTarget(value)
            }
            guard connected() else { return state(false, "连接已断开。") }
            let watchdog = try makeGuard(seconds == -1)
            self.owner = client
            self.device = device
            self.watchdog = watchdog
            self.connected = connected
            self.started = now()
            self.continuous = seconds == -1
            self.deadline = started + (continuous ? heartbeatLimit : Double(seconds))
            self.percent = value
            self.targets = proposed
            self.lastReason = nil
            for fan in device.fans {
                try device.checkSafety()
                let current = try automatic(device, fan: fan)
                let rpm = try current.proposedTarget(value)
                guard connected(), proposed[fan] == rpm else { throw FanBoostFailure("连接或风扇状态已变化。") }
                try watchdog.protect(mask: mask | fan.mask)
                guard connected() else {
                    try? watchdog.protect(mask: mask)
                    throw FanBoostFailure("连接已断开。")
                }
                mask |= fan.mask // include indeterminate writes in rollback
                try device.setManual(true, for: fan)
                try waitForChange(fan, device: device, target: nil)
                try device.checkSafety()
                guard connected() else { throw FanBoostFailure("连接已断开。") }
                try device.setTarget(rpm, for: fan)
                try waitForChange(fan, device: device, target: rpm)
                try verify(fan: fan, device: device)
                try watchdog.protect(mask: mask)
            }
            return check()
        } catch {
            if active { return finish(error.localizedDescription) }
            return FanBoostStatus(false, -1, 0, error.localizedDescription)
        }
    }

    // Do not act on a single immediate read. Wait for two consecutive
    // acknowledgements while the independent guardian remains armed.
    private func waitForChange(_ fan: Fan, device: FanDevice, target: Int?) throws {
        var confirmations = 0
        for _ in 0..<11 {
            device.waitForUpdate()
            guard connected?() == true else { throw FanBoostFailure("连接已断开。") }
            let ready: Bool
            if let target {
                let reading = try device.read(fan)
                ready = reading.manual && abs(reading.target - Double(target)) <= 1
            } else { ready = try device.isManual(fan) }
            confirmations = ready ? confirmations + 1 : 0
            if confirmations == 2 { return }
        }
        let field = target == nil ? "模式" : "目标转速"
        throw FanBoostFailure("风扇 \(fan.rawValue + 1) 未确认\(field)，已取消提速。")
    }

    private func verify(fan: Fan, device: FanDevice) throws {
        let reading = try device.read(fan)
        guard let target = targets[fan], reading.manual,
              abs(reading.target - Double(target)) <= 1,
              reading.minRPM > 0, reading.minRPM <= Double(target),
              (Double(target)...9000).contains(reading.maxRPM),
              (0...reading.maxRPM + 200).contains(reading.rpm) else {
            throw FanBoostFailure("风扇模式或目标转速回读不一致。")
        }
        if now() - started >= 15, reading.rpm < Double(target) * 0.75 {
            throw FanBoostFailure("风扇未达到安全转速。")
        }
    }

    @discardableResult
    func check() -> FanBoostStatus {
        guard let device, let watchdog, active else { return state(true, lastReason) }
        if restoring { return finish(lastReason) }
        guard connected?() == true else { return finish("连接已断开。") }
        guard now() < deadline else { return finish(continuous ? "连续运行已失去应用响应。" : nil) }
        do {
            try device.checkSafety()
            for fan in device.fans { try verify(fan: fan, device: device) }
            try watchdog.protect(mask: mask)
            return state(true)
        } catch { return finish(error.localizedDescription) }
    }

    func disconnected(_ client: UUID) {
        if client == owner { finish("连接已断开。") }
    }

    @discardableResult
    func finish(_ reason: String?) -> FanBoostStatus {
        guard let device, active else { return state(true) }
        restoring = true
        lastReason = reason
        mask = restoreAutomatic(device, mask: mask)
        guard mask == 0 else {
            try? watchdog?.protect(mask: mask)
            return state(false)
        }
        watchdog?.finish()
        watchdog = nil
        owner = nil
        self.device = nil
        targets.removeAll()
        connected = nil
        restoring = false
        percent = 0
        continuous = false
        if let reason { lastReason = reason + "已恢复系统自动调节。" }
        return state(reason == nil, lastReason)
    }
}

// Runs a second copy of the fixed, installed root helper only while a boost
// is armed. Acknowledged one-byte masks grant only the ability to return the
// touched fans to automatic mode. EOF, a missed heartbeat or expiry disarms.
final class FanBoostGuard: FanWatchdog {
    private let child = Process()
    private let outgoing = Pipe()
    private let incoming = Pipe()

    init(continuous: Bool) throws {
        child.executableURL = URL(fileURLWithPath: MPFPrivilegedService.installedHelperPath)
        child.arguments = [continuous ? "--continuous-fan-guard" : "--fan-guard"]
        child.environment = [:]
        child.standardInput = outgoing
        child.standardOutput = incoming
        guard fcntl(outgoing.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw FanBoostFailure("无法建立风扇保护连接。")
        }
        try child.run()
    }

    private static func receive(_ fd: Int32, timeout: Int32) -> UInt8? {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        guard poll(&descriptor, 1, timeout) == 1, Darwin.read(fd, &byte, 1) == 1 else { return nil }
        return byte
    }

    func protect(mask: UInt8) throws {
        var byte = mask
        guard child.isRunning,
              Darwin.write(outgoing.fileHandleForWriting.fileDescriptor, &byte, 1) == 1,
              Self.receive(incoming.fileHandleForReading.fileDescriptor, timeout: 1500) == mask else {
            throw FanBoostFailure("独立风扇保护进程未响应。")
        }
    }

    func finish() {
        try? protect(mask: 0)
        try? outgoing.fileHandleForWriting.close()
        try? incoming.fileHandleForReading.close()
    }

    static func run(continuous: Bool) -> Int32 {
        guard geteuid() == 0, fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1) == 0 else { return EXIT_FAILURE }
        // The parent handles normal termination. Keep watching the pipe if the
        // process group receives the same signal while cleanup is in progress.
        for number in [SIGTERM, SIGINT, SIGHUP] { signal(number, SIG_IGN) }
        return monitor(input: STDIN_FILENO, output: STDOUT_FILENO, continuous: continuous, restore: { mask in
            guard let device = try? AppleFanDevice() else { return mask }
            return restoreAutomatic(device, mask: mask)
        })
    }

    static func monitor(input: Int32, output: Int32, timeout: Int32 = 8000, continuous: Bool = false,
                        restore: (UInt8) -> UInt8) -> Int32 {
        var mask: UInt8 = 0
        let deadline = ContinuousClock.now + .seconds(905)
        while continuous || ContinuousClock.now < deadline,
              var byte = receive(input, timeout: timeout), byte <= 3 {
            mask = byte
            if Darwin.write(output, &byte, 1) != 1 || mask == 0 { break }
        }
        for _ in 0..<10 where mask != 0 {
            mask = restore(mask)
            if mask != 0 { usleep(250_000) }
        }
        return mask == 0 ? EXIT_SUCCESS : EXIT_FAILURE
    }
}

final class FanBoostCoordinator {
    static let shared = FanBoostCoordinator()
    private let queue = DispatchQueue(label: "com.llf.MacPowerFlow.Helper.fans")
    private let session = FanBoostSession(makeDevice: { try AppleFanDevice() },
                                         makeGuard: { try FanBoostGuard(continuous: $0) })
    private var timer: DispatchSourceTimer?
    private var powerPort: IONotificationPortRef?
    private var powerRoot: io_connect_t = 0
    private var notifier: io_object_t = 0
    private var sleeping = false
    private var signals: [DispatchSourceSignal] = []

    private init() {}

    func installLifecycleProtection() {
        powerRoot = IORegisterForSystemPower(nil, &powerPort, { _, _, kind, argument in
            FanBoostCoordinator.shared.powerEvent(kind: kind, token: Int(bitPattern: argument))
        }, &notifier)
        if let powerPort { IONotificationPortSetDispatchQueue(powerPort, queue) }
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [weak self] in
                self?.session.finish("增强服务正在退出。")
                exit(EXIT_SUCCESS)
            }
            source.resume()
            signals.append(source)
        }
    }

    private func powerEvent(kind: UInt32, token: Int) {
        switch kind {
        case UInt32(MPFCanSleep):
            IOAllowPowerChange(powerRoot, token)
        case UInt32(MPFWillSleep):
            sleeping = true
            session.finish("电脑即将睡眠。")
            scheduleChecks()
            IOAllowPowerChange(powerRoot, token)
        case UInt32(MPFDidWake):
            session.finish("电脑已唤醒。")
            sleeping = false
            scheduleChecks()
        default: break
        }
    }

    func request(owner: UUID, preset: (Int, Int)?, connected: @escaping () -> Bool,
                 reply: @escaping FanBoostReply) {
        queue.async {
            if let preset, preset.0 != 0, (self.powerRoot == 0 || self.powerPort == nil || self.sleeping) {
                reply(false, -1, 0, "系统睡眠保护尚未就绪。")
                return
            }
            let status = self.session.handle(owner: owner, preset: preset, connected: connected)
            self.scheduleChecks()
            reply(status.success, status.percent, status.remaining, status.message)
        }
    }

    func recover(connected: @escaping () -> Bool, reply: @escaping FanBoostReply) {
        queue.async {
            guard !self.sleeping else { reply(false, -1, 0, "系统正在睡眠。"); return }
            let result = self.session.recover(connected: connected)
            reply(result.success, result.percent, result.remaining, result.message)
        }
    }

    func disconnected(owner: UUID) {
        queue.async {
            self.session.disconnected(owner)
            self.scheduleChecks()
        }
    }

    private func scheduleChecks() {
        if !session.active {
            timer?.cancel()
            timer = nil
        } else if timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in
                self?.session.check()
                self?.scheduleChecks()
            }
            self.timer = timer
            timer.resume()
        }
    }
}
