import AppKit
import Darwin

/// A process instance, including the launch time at microsecond resolution.
/// Neither an application name nor a PID alone is sufficient for quitting.
nonisolated struct ApplicationIdentity: Codable, Hashable, Sendable {
    let pid: Int32
    let startSeconds: UInt64
    let startMicroseconds: UInt64
    let bundleID: String
    let bundlePath: String

    var canRequestQuit: Bool {
        let protected = ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow",
                         "com.apple.systemuiserver", "com.apple.controlcenter", "com.apple.windowmanager",
                         "com.apple.windowserver", "com.apple.securityagent", "com.llf.macpowerflow"]
        return getuid() != 0 && pid > 1 && pid != getpid() && startSeconds > 0 &&
            !bundleID.isEmpty && !protected.contains(bundleID.lowercased()) &&
            bundleID != Bundle.main.bundleIdentifier && bundlePath.hasSuffix(".app") &&
            !bundlePath.hasPrefix("/System/Library/") && !bundlePath.hasPrefix("/Library/Apple/")
    }

    /// Re-read the process and the app registration after confirmation. Use
    /// AppKit's normal quit request so the app can save work, prompt or decline.
    @MainActor
    func requestQuit() -> Bool {
        guard canRequestQuit, let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, app.activationPolicy == .regular,
              app.bundleIdentifier == bundleID, app.bundleURL?.path == bundlePath else { return false }
        var info = proc_bsdinfo()
        let length = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, length) == length,
              info.pbi_pid == UInt32(pid), info.pbi_ruid == getuid(), info.pbi_uid == geteuid(),
              info.pbi_start_tvsec == startSeconds, info.pbi_start_tvusec == startMicroseconds,
              !app.isTerminated else { return false }
        return app.terminate()
    }
}

nonisolated struct ApplicationInsight: Identifiable, Codable, Sendable {
    let id: ApplicationIdentity
    let name: String
    let processCount: Int
    let cpuPercent: Double?
    let cpuCount: Int
    /// Estimated CPU energy over this sampling window, not whole-app energy.
    let energyMillijoules: Double?
    let energyCount: Int
    let interval: Double?

    var estimatedCPUWatts: Double? {
        guard let interval, interval.isFinite, (0.25...30).contains(interval),
              let energyMillijoules, energyMillijoules.isFinite, energyMillijoules >= 0 else { return nil }
        return energyMillijoules / 1_000 / interval
    }

    enum Sort: String, CaseIterable, Sendable {
        case energy = "CPU 功率"
        case cpu = "CPU 占用"
        case name = "名称"
    }

    static func ranked(_ apps: [Self], by sort: Sort, query: String = "") -> [Self] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = apps.filter {
            keyword.isEmpty || $0.name.localizedCaseInsensitiveContains(keyword)
                || $0.id.bundleID.localizedCaseInsensitiveContains(keyword) || String($0.id.pid) == keyword
        }
        return matches.sorted {
            if sort == .energy && $0.estimatedCPUWatts != $1.estimatedCPUWatts {
                return ($0.estimatedCPUWatts ?? -1) > ($1.estimatedCPUWatts ?? -1)
            }
            if sort != .name && $0.cpuPercent != $1.cpuPercent {
                return ($0.cpuPercent ?? -1) > ($1.cpuPercent ?? -1)
            }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.pid < $1.id.pid : order == .orderedAscending
        }
    }
}

nonisolated struct ApplicationRoot: Sendable {
    let pid: Int32
    let name: String
    let bundleID: String
    let bundlePath: String

    static func running() -> [Self] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier > 1,
                  let path = app.bundleURL?.path, let name = app.localizedName else { return nil }
            return Self(pid: app.processIdentifier, name: name,
                        bundleID: app.bundleIdentifier ?? "", bundlePath: path)
        }
    }
}

nonisolated struct ApplicationEnergyCounter: Sendable {
    let startTicks: UInt64
    let nanojoules: UInt64

    // XNU recount.h defines ru_energy_nj as CPU energy. Avoid mistaking
    // unsupported all-zero counters for observations of idle work.
    static func read(_ pid: Int32) -> Self? {
        var usage = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        guard result == 0, usage.ri_proc_start_abstime > 0, usage.ri_energy_nj > 0 else { return nil }
        return Self(startTicks: usage.ri_proc_start_abstime, nanojoules: usage.ri_energy_nj)
    }
}

nonisolated enum ApplicationActivity {
    /// Assign each same-user process to its nearest app before any top-N cut.
    /// A nested app owns its own subtree. Never guess from a helper's name.
    static func aggregate(roots: [ApplicationRoot], current: [Int32: InsightsProcessCounter],
                          previous: [Int32: InsightsProcessCounter]?, seconds: Double) -> [ApplicationInsight] {
        var owners: [Int32: ApplicationRoot] = [:]
        for root in roots where current[root.pid]?.ownedByUser == true {
            owners[root.pid] = root
        }
        var members: [Int32: [InsightsProcessCounter]] = [:]
        for process in current.values where process.ownedByUser {
            var candidate = process
            var visited: Set<Int32> = []
            while owners[candidate.pid] == nil {
                guard visited.insert(candidate.pid).inserted,
                      let parent = current[candidate.parentPID], parent.ownedByUser,
                      (parent.startSeconds, parent.startMicroseconds) <= (candidate.startSeconds, candidate.startMicroseconds)
                else { break }
                candidate = parent
            }
            if let owner = owners[candidate.pid] { members[owner.pid, default: []].append(process) }
        }

        return owners.values.compactMap { app in
            guard let root = current[app.pid], let processes = members[app.pid] else { return nil }
            let id = ApplicationIdentity(pid: root.pid, startSeconds: root.startSeconds,
                                         startMicroseconds: root.startMicroseconds,
                                         bundleID: app.bundleID, bundlePath: app.bundlePath)
            var cpu = 0.0, energy = 0.0
            var cpuCount = 0, energyCount = 0
            for process in processes {
                guard let old = previous?[process.pid], old.ownedByUser,
                      let percent = InsightsDelta.cpuPercent(current: process, previous: old, seconds: seconds)
                else { continue }
                cpu += percent
                cpuCount += 1
                guard let now = process.energy, let before = old.energy,
                      now.startTicks == before.startTicks, now.nanojoules >= before.nanojoules else { continue }
                energy += Double(now.nanojoules - before.nanojoules) / 1_000_000
                energyCount += 1
            }
            return ApplicationInsight(id: id, name: app.name, processCount: processes.count,
                                      cpuPercent: cpuCount > 0 ? cpu : nil, cpuCount: cpuCount,
                                      energyMillijoules: energyCount > 0 ? energy : nil,
                                      energyCount: energyCount, interval: cpuCount > 0 ? seconds : nil)
        }
    }
}
