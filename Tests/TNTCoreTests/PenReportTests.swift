import XCTest
@testable import TNTCore

final class PenReportTests: XCTestCase {
    func testDecodesCapturedTNTGoPenReport() {
        let bytes: [UInt8] = [0x2D, 0x19, 0x75, 0xF2, 0x00, 0x6A, 0x05, 0xCE, 0x02, 0xBF, 0xBF]
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress,
                  let report = PenReport(bytes: base, count: buffer.count) else {
                return XCTFail("Expected report 45 to decode")
            }
            XCTAssertEqual(report.pressure, 1305)
            XCTAssertTrue(report.tipSwitch)
            XCTAssertTrue(report.inRange)
            XCTAssertTrue(report.barrelSwitch)
            XCTAssertFalse(report.eraser)
            XCTAssertEqual(report.tiltX, -14)
            XCTAssertEqual(report.tiltY, 0)
            XCTAssertEqual(report.x, 1386)
            XCTAssertEqual(report.y, 718)
            XCTAssertEqual(report.scanTime, 0xBFBF)
            XCTAssertTrue(report.isContact)
            XCTAssertEqual(report.normalizedPressure, 1305.0 / 4095.0, accuracy: 0.000_001)
        }
    }

    func testDecodesHoverAndRejectsMultitouchReport() {
        let hover: [UInt8] = [0x2D, 0x00, 0x20, 0x00, 0x00, 0x87, 0x05, 0xAD, 0x02, 0x6A, 0xBF]
        hover.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress,
                  let report = PenReport(bytes: base, count: buffer.count) else {
                return XCTFail("Expected report 45 to decode")
            }
            XCTAssertEqual(report.pressure, 0)
            XCTAssertFalse(report.tipSwitch)
            XCTAssertTrue(report.inRange)
            XCTAssertEqual(report.x, 1415)
            XCTAssertEqual(report.y, 685)
            XCTAssertFalse(report.isContact)
        }

        let touch: [UInt8] = [0x2B, 0x00]
        touch.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return XCTFail("Missing buffer") }
            XCTAssertNil(PenReport(bytes: base, count: buffer.count))
        }
    }

    func testMinimalPressureAndTipSwitchIndependentlyMeanContact() {
        let lightTouch: [UInt8] = [0x2D, 0x01, 0x20, 0x00, 0x00, 0x87, 0x05, 0xAD, 0x02, 0x6A, 0xBF]
        lightTouch.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress,
                  let report = PenReport(bytes: base, count: buffer.count) else {
                return XCTFail("Expected light-touch report to decode")
            }
            XCTAssertEqual(report.pressure, 1)
            XCTAssertFalse(report.tipSwitch)
            XCTAssertTrue(report.isContact)
        }

        let zeroPressureTip: [UInt8] = [0x2D, 0x00, 0x30, 0x00, 0x00, 0x87, 0x05, 0xAD, 0x02, 0x6A, 0xBF]
        zeroPressureTip.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress,
                  let report = PenReport(bytes: base, count: buffer.count) else {
                return XCTFail("Expected zero-pressure tip report to decode")
            }
            XCTAssertEqual(report.pressure, 0)
            XCTAssertTrue(report.tipSwitch)
            XCTAssertTrue(report.isContact)
        }
    }
}
