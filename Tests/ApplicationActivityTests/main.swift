import Foundation
import AppKit

@main
struct ApplicationActivityTests {
    static func process(_ pid: Int32, parent: Int32 = 1, started: UInt64 = 10,
                        cpu: UInt64 = 0, mj: UInt64? = 1, owned: Bool = true) -> InsightsProcessCounter {
        InsightsProcessCounter(pid: pid, startSeconds: started, startMicroseconds: 1,
            name: "Fixture", cpuNanoseconds: cpu, residentBytes: 1, parentPID: parent,
            ownedByUser: owned, energy: mj.map { .init(startTicks: started, nanojoules: $0 * 1_000_000) })
    }

    static func checkAggregation() {
        let roots = [ApplicationRoot(pid: 100, name: "Alta", bundleID: "org.test.one", bundlePath: "/Alta.app"),
                     ApplicationRoot(pid: 200, name: "Beta", bundleID: "org.test.two", bundlePath: "/Beta.app")]
        var current: [Int32: InsightsProcessCounter] = [
            100: process(100), 200: process(200, parent: 100, cpu: 500_000_000, mj: 81),
            301: process(301, parent: 100, started: 5, cpu: 900_000_000, mj: 500),
            302: process(302, parent: 100, cpu: 900_000_000, mj: 500, owned: false),
            303: process(303, parent: 304), 304: process(304, parent: 303),
            305: process(305, parent: 100, started: 16, cpu: 900_000_000, mj: 500),
            306: process(306, parent: 100, mj: nil)
        ]
        for pid in Int32(101)...110 { current[pid] = process(pid, parent: pid - 1, cpu: 100_000_000, mj: 11) }
        let previous = current.mapValues { process($0.pid) }
        let apps = ApplicationActivity.aggregate(roots: roots, current: current, previous: previous, seconds: 1)
        let sorted = ApplicationInsight.ranked(apps, by: .energy)
        precondition(sorted.count == 2 && sorted[0].id.pid == 100 && sorted[0].processCount == 13)
        precondition(sorted[0].cpuCount == 12 && sorted[0].energyCount == 11 && sorted[0].cpuPercent == 100)
        precondition(sorted[0].energyMillijoules == 100 && sorted[1].energyMillijoules == 80)
        let longer = ApplicationActivity.aggregate(roots: roots, current: current, previous: previous, seconds: 4)
        precondition(ApplicationInsight.ranked(longer, by: .energy).first?.estimatedCPUWatts == 0.025)
        let tiny = ApplicationActivity.aggregate(roots: roots, current: current, previous: previous, seconds: 0.05)
        precondition(tiny.allSatisfy { $0.estimatedCPUWatts == nil })
        precondition(ApplicationInsight.ranked(apps, by: .cpu, query: "bet").first?.id.pid == 200)
        precondition(ApplicationInsight.ranked(apps, by: .name, query: "100").count == 1)
        for interval in [0.0, 31, .nan] {
            let stale = ApplicationActivity.aggregate(roots: roots, current: current, previous: previous, seconds: interval)
            precondition(stale.allSatisfy { $0.cpuPercent == nil && $0.energyMillijoules == nil })
        }
        let unknown = ApplicationActivity.aggregate(roots: roots, current: current, previous: nil, seconds: 1)
        precondition(unknown.allSatisfy { $0.cpuPercent == nil && $0.energyMillijoules == nil })
        let zero = ApplicationActivity.aggregate(roots: roots, current: current, previous: current, seconds: 1)
        precondition(zero.allSatisfy { $0.cpuPercent == 0 && $0.energyMillijoules == 0 })
        for id in ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.llf.MacPowerFlow", ""] {
            let protected = ApplicationIdentity(pid: 123, startSeconds: 1, startMicroseconds: 0,
                                              bundleID: id, bundlePath: "/Protected.app")
            precondition(!protected.canRequestQuit)
        }
        print("PASS: whole subtrees, nested apps, PID reuse, ownership, cycles, missing counters, search, protected apps")
    }

    @MainActor
    static func main() async throws {
        checkAggregation()
        let sampler = SystemInsightsSampler()
        let first = await sampler.sample()
        precondition(first.applications?.allSatisfy { $0.energyMillijoules == nil } == true)
        let start = ApplicationEnergyCounter.read(getpid())
        let began = Date()
        while -began.timeIntervalSinceNow < 0.35 {}
        let end = ApplicationEnergyCounter.read(getpid())
        if let start, let end {
            print("Self CPU energy change during 350ms loop: \(Double(end.nanojoules - start.nanojoules) / 1_000_000) mJ")
        }
        let sample = await sampler.sample()
        let apps = sample.applications ?? []
        print("Read \(apps.count) regular apps, \(apps.reduce(0) { $0 + $1.processCount }) member processes, \(apps.filter { $0.energyMillijoules != nil }.count) with CPU energy")
        let light = await sampler.sample(includeDetails: false)
        precondition(light.applications == nil)
        let resumed = await sampler.sample()
        precondition(resumed.applications?.allSatisfy { $0.energyMillijoules == nil } == true)
        guard CommandLine.arguments.count == 3 else { return }

        let path = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let identifier = CommandLine.arguments[2]
        precondition(identifier.hasPrefix("local.mpf.QuitTest.") && path.lastPathComponent == "QuitTest.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = true
        let app = try await NSWorkspace.shared.openApplication(at: path, configuration: config)
        precondition(app.bundleIdentifier == identifier && app.bundleURL?.resolvingSymlinksInPath() == path)
        let pid = app.processIdentifier
        var row: ApplicationInsight?
        for _ in 0..<20 {
            let snapshot = await sampler.sample()
            row = snapshot.applications?.first { $0.id.pid == pid && $0.id.bundleID == identifier }
            if row != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let id = row?.id else { fatalError("Fixture app missing") }
        let stale = ApplicationIdentity(pid: pid, startSeconds: id.startSeconds,
                                        startMicroseconds: id.startMicroseconds + 1,
                                        bundleID: id.bundleID, bundlePath: id.bundlePath)
        precondition(!stale.requestQuit() && !app.isTerminated)
        precondition(id.requestQuit())
        for _ in 0..<40 where !app.isTerminated { try await Task.sleep(for: .milliseconds(100)) }
        precondition(app.isTerminated && !id.requestQuit())
        print("PASS: normal quit of isolated app, stale and exited identities rejected")
    }
}
