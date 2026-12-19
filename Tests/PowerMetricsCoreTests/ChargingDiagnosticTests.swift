import XCTest
@testable import PowerMetricsCore

final class ChargingDiagnosticTests: XCTestCase {
    private func rows(_ status: ChargingStatus, code: Int? = 4_194_305, slow: Int? = 0,
                      optimized: Bool = false, capable: Bool? = nil, onAC: Bool = true) -> [ChargingDiagnostic] {
        ChargingDiagnostic.entries(status: status, onAC: onAC, notCharging: code,
                                   slow: slow, optimized: optimized, chargeCapable: capable)
    }

    func testSameCodeFollowsPowerChangesAndDoesNotOverrideFreshReadings() throws {
        let full = try XCTUnwrap(rows(.full).first)
        XCTAssertEqual(full.code, 4_194_305)
        XCTAssertTrue(full.explanation.contains("已充满"))
        for (watts, phrase) in [(5.0, "正在充电"), (-4.0, "共同供电"), (0.0, "暂未充电")] {
            let state = ChargingStatus.resolve(present: true, onAC: true, full: false, input: 20, signed: watts)
            let item = try XCTUnwrap(rows(state).first)
            XCTAssertTrue(item.explanation.contains(phrase))
            XCTAssertFalse(item.explanation.contains("已充满"))
        }
        XCTAssertFalse(try XCTUnwrap(rows(.unknown).first).explanation.contains("已充满"))
        XCTAssertTrue(rows(.unknown, slow: 1, onAC: false).isEmpty)
        XCTAssertTrue(rows(.noBattery, slow: 1).isEmpty)
        XCTAssertTrue(rows(.battery, slow: 1).isEmpty)
    }

    func testOptionalSignalsAndUnknownCodesDoNotInventSpecificFaults() throws {
        let oddCode = 1 << 45
        let unknown = try XCTUnwrap(rows(.waiting, code: oddCode).first)
        XCTAssertEqual(unknown.code, oddCode)
        XCTAssertTrue(unknown.explanation.contains("无法确认"))
        XCTAssertTrue(try XCTUnwrap(rows(.waiting, code: oddCode, optimized: true).first)
            .explanation.contains("优化"))
        XCTAssertTrue(try XCTUnwrap(rows(.waiting, code: 1 << 24, capable: false).first)
            .explanation.contains("电源无法"))
        XCTAssertTrue(try XCTUnwrap(rows(.waiting, code: 1 << 24).first)
            .explanation.contains("可能"))
    }

    func testSimultaneousCodesRemainSeparateAndClearIndependently() throws {
        let pair = rows(.charging, slow: 2)
        XCTAssertEqual(pair.map(\.kind), [.notCharging, .slow])
        XCTAssertEqual(pair.map(\.code), [4_194_305, 2])
        XCTAssertTrue(try XCTUnwrap(pair.last).explanation.contains("较慢"))
        XCTAssertEqual(rows(.charging, code: 0, slow: 2).map(\.kind), [.slow])
        XCTAssertTrue(rows(.waiting, code: nil).isEmpty)
        XCTAssertTrue(rows(.waiting, code: 0, slow: nil).isEmpty)
    }
}
