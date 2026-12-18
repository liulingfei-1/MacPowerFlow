import XCTest
@testable import PowerMetricsCore

final class ChargingSessionTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1700000000)

    func testDirectionNeverInventsACOrCharging() {
        XCTAssertEqual(ChargingStatus.resolve(present: false, onAC: true, full: false, input: 24, signed: 4), .noBattery)
        XCTAssertEqual(ChargingStatus.resolve(present: true, onAC: false, full: true, input: 0, signed: 0), .battery)
        XCTAssertEqual(ChargingStatus.resolve(present: true, onAC: false, full: false, input: 0, signed: 2), .unknown)
        XCTAssertEqual(ChargingStatus.resolve(present: true, onAC: true, full: true, input: 20, signed: -5), .assisting)
        XCTAssertEqual(ChargingStatus.resolve(present: true, onAC: true, full: true, input: nil, signed: -8), .drainingOnAC)
        XCTAssertEqual(ChargingStatus.resolve(present: true, onAC: true, full: true, input: 20, signed: nil), .unknown)
        XCTAssertEqual(ChargingStatus.resolve(present: true, onAC: true, full: true, input: 20, signed: -0.16), .full)
        XCTAssertEqual(ChargingStatus.resolve(present: true, onAC: true, full: false, input: 20, signed: 0), .waiting)
        XCTAssertEqual(ChargingStatus.resolve(present: true, onAC: true, full: true, input: 20, signed: 16), .charging)
    }

    func testPositiveTelemetryWithinToleranceStillRejectedAfterUnplug() {
        let balance = PowerMetricsCore.resolvePowerBalance(smcPDTRWatts: nil, smcPSTRWatts: nil,
            telemetrySystemPowerInWatts: 0, telemetrySystemLoadWatts: 0, telemetryBatteryPowerWatts: 0.21,
            signedPackBatteryWatts: -10, isOnAC: false)
        XCTAssertEqual(balance.signedBatteryWatts, -10)
        XCTAssertEqual(balance.systemLoadWatts, 10)
    }

    func testReversalSplitsAtZeroAndPreservesBothEnergies() throws {
        var tracker = ChargingTracker()
        tracker.observe(date: origin, onAC: true, level: 40, watts: 30, source: .pack)
        tracker.observe(date: origin.addingTimeInterval(8), onAC: true, level: 41, watts: -10, source: .pack)
        let session = try XCTUnwrap(tracker.current)
        XCTAssertEqual(session.chargedWh, 90.0 / 3600, accuracy: 1e-10)
        XCTAssertEqual(session.suppliedWh, 10.0 / 3600, accuracy: 1e-10)
        XCTAssertEqual(session.levelChange, 1)
        XCTAssertEqual(session.coveredSeconds, 8)
    }

    func testGapsMissingSourcesAndInvalidReadingsDoNotCreateEnergy() throws {
        var tracker = ChargingTracker()
        for (t, w, source) in [(0, 5.0, ChargingSession.Source.telemetry), (5, .nan, .telemetry),
                                (10, 4, .telemetry), (15, 4, .pack), (70, 0, .pack), (80, 0, .pack)] {
            tracker.observe(date: origin.addingTimeInterval(Double(t)), onAC: true, level: nil, watts: w, source: source)
        }
        tracker.observe(date: origin.addingTimeInterval(85), onAC: true, level: 50, watts: 23, source: nil)
        tracker.observe(date: origin.addingTimeInterval(90), onAC: true, level: 50, watts: 25, source: .pack)
        let session = try XCTUnwrap(tracker.current)
        XCTAssertEqual(session.chargedWh, 0)
        XCTAssertEqual(session.coveredSeconds, 10)
        XCTAssertEqual(Set(session.points.map(\.segment)).count, 5)
        XCTAssertNil(session.levelChange)
    }

    func testUnplugWakeAndClockCorrectionStartNewSessions() throws {
        var tracker = ChargingTracker()
        tracker.observe(date: origin, onAC: true, level: 0, watts: 36, source: .pack)
        tracker.observe(date: origin.addingTimeInterval(10), onAC: true, level: 2, watts: 36, source: .pack)
        tracker.observe(date: origin.addingTimeInterval(10), onAC: true, level: 5, watts: 32, source: .pack)
        tracker.observe(date: origin.addingTimeInterval(11), onAC: false, level: 2, watts: -10, source: .pack)
        XCTAssertNil(tracker.current)
        XCTAssertEqual(tracker.previous?.levelChange, 2)
        XCTAssertEqual(try XCTUnwrap(tracker.previous).chargedWh, 0.1, accuracy: 1e-10)
        tracker.observe(date: origin.addingTimeInterval(12), onAC: true, level: 2, watts: 30, source: .pack)
        XCTAssertEqual(tracker.current?.coveredSeconds, 0)
        tracker.disconnect()
        tracker.observe(date: origin.addingTimeInterval(18), onAC: true, level: 2, watts: 30, source: .pack)
        XCTAssertEqual(tracker.current?.coveredSeconds, 0)
        tracker.observe(date: origin, onAC: true, level: 3, watts: 30, source: .pack)
        XCTAssertEqual(tracker.current?.startedAt, origin)
    }

    func testBoundedChartPreservesLifetimeTotals() throws {
        var tracker = ChargingTracker()
        for t in 0...1000 {
            tracker.observe(date: origin.addingTimeInterval(Double(t)), onAC: true, level: 51, watts: 18, source: .pack)
        }
        let session = try XCTUnwrap(tracker.current)
        XCTAssertLessThanOrEqual(session.points.count, 600)
        XCTAssertEqual(session.chargedWh, 5, accuracy: 1e-10)
    }
}
