import Foundation

/// Current connection as observed by the app. Only the last connection is
/// retained after unplugging. Points are bounded, totals are incremental.
nonisolated struct ChargingSession: Sendable {
    nonisolated enum Source: Sendable { case telemetry, pack }
    nonisolated struct Point: Identifiable, Sendable {
        let date: Date
        let watts: Double
        let segment: Int
        var id: Date { date }
    }

    let startedAt: Date
    let startLevel: Int?
    private(set) var lastSeen: Date
    private(set) var lastLevel: Int?
    private(set) var coveredSeconds: TimeInterval = 0
    private(set) var chargedWh = 0.0
    private(set) var suppliedWh = 0.0
    private(set) var points: [Point] = []
    private var lastSource: Source?
    private var segment = 0

    var elapsedSeconds: TimeInterval { lastSeen.timeIntervalSince(startedAt) }
    var levelChange: Int? {
        guard let startLevel, let lastLevel else { return nil }
        return lastLevel - startLevel
    }

    init(start: Date, level: Int?) {
        startedAt = start
        lastSeen = start
        startLevel = level
        lastLevel = level
    }

    mutating func append(date: Date, level: Int?, watts: Double?, source: Source?) {
        lastSeen = date
        lastLevel = level
        let cutoff = date.addingTimeInterval(-900)
        points.removeAll { $0.date < cutoff }
        guard let source, let watts = PowerMetricsCore.finiteSignedBatteryPower(watts) else {
            lastSource = nil
            return
        }
        if let previous = points.last, lastSource == source,
           (0...12).contains(date.timeIntervalSince(previous.date)) {
            let seconds = date.timeIntervalSince(previous.date)
            let hours = seconds / 3600
            let a = previous.watts
            let b = watts
            // Split the trapezoid at its zero crossing so a reversal cannot
            // cancel charge and discharge or count both for the entire span.
            if (a < 0 && b > 0) || (a > 0 && b < 0) {
                let positive = max(a, b)
                let negative = -min(a, b)
                let scale = hours / (2 * (positive + negative))
                chargedWh += positive * positive * scale
                suppliedWh += negative * negative * scale
            } else {
                let delta = (a + b) * 0.5 * hours
                chargedWh += max(0, delta)
                suppliedWh += max(0, -delta)
            }
            coveredSeconds += seconds
        } else {
            segment += 1
        }
        lastSource = source
        points.append(Point(date: date, watts: watts, segment: segment))
        if points.count > 600 { points.removeFirst(points.count - 600) }
    }
}

nonisolated struct ChargingTracker: Sendable {
    private(set) var current: ChargingSession?
    private(set) var previous: ChargingSession?

    mutating func disconnect() {
        if let current { previous = current }
        current = nil
    }

    mutating func observe(date: Date, onAC: Bool, level: Int?, watts: Double?,
                          source: ChargingSession.Source?) {
        guard onAC else { disconnect(); return }
        guard date.timeIntervalSinceReferenceDate.isFinite else { return }
        if let last = current?.lastSeen {
            if date == last { return }
            if date < last { disconnect() }
        }
        let validLevel = level.flatMap { (0...100).contains($0) ? $0 : nil }
        if current == nil { current = ChargingSession(start: date, level: validLevel) }
        current?.append(date: date, level: validLevel, watts: watts, source: source)
    }
}

/// A single set of user-facing states for the menu, overview and diagnostics.
/// Tiny signed samples are retained in raw history without flickering the UI.
nonisolated enum ChargingStatus: Equatable, Sendable {
    case noBattery, unknown, charging, full, waiting, assisting, drainingOnAC, battery

    static func resolve(present: Bool, onAC: Bool, full: Bool, input: Double?, signed: Double?) -> Self {
        guard present else { return .noBattery }
        guard let watts = PowerMetricsCore.finiteSignedBatteryPower(signed) else { return .unknown }
        if !onAC { return watts > 0 ? .unknown : .battery }
        if watts > 0.2 { return .charging }
        if watts < -0.2 { return (input ?? 0) > 0.2 ? .assisting : .drainingOnAC }
        return full ? .full : .waiting
    }

    var title: String {
        switch self {
        case .noBattery: "无内置电池"
        case .unknown: "方向待确认"
        case .charging: "正在充电"
        case .full: "已充满"
        case .waiting: "暂未充电"
        case .assisting: "共同供电"
        case .drainingOnAC: "电池输出"
        case .battery: "电池供电"
        }
    }
}
