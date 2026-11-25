import XCTest
@testable import TNTCore

final class HIDReportsTests: XCTestCase {
    func testTouchScreenDecodesTenSlotsAndContactMetadata() {
        var bytes = [UInt8](repeating: 0, count: TouchScreenReport.byteCount)
        bytes[0] = TouchScreenReport.reportID
        bytes[1] = 0x13
        bytes[2] = 0x6F
        bytes[3] = 0x08
        bytes[4] = 0x9F
        bytes[5] = 0x05
        bytes[26] = 0x17
        bytes[27] = 0x34
        bytes[28] = 0x12
        bytes[29] = 0x78
        bytes[30] = 0x56
        bytes[51] = 2
        bytes[52] = 0xCD
        bytes[53] = 0xAB

        let report = bytes.withUnsafeBufferPointer {
            TouchScreenReport(bytes: $0.baseAddress!, count: $0.count)
        }
        XCTAssertEqual(report?.contacts.count, 10)
        XCTAssertEqual(report?.contacts[0], TouchContact(id: 3, tipSwitch: true, x: 2159, y: 1439))
        XCTAssertEqual(report?.contacts[5], TouchContact(id: 7, tipSwitch: true, x: 0x1234, y: 0x5678))
        XCTAssertEqual(report?.contactCount, 2)
        XCTAssertEqual(report?.scanTime, 0xABCD)
    }

    func testTouchpadDecodesPackedTwelveBitCoordinates() {
        let bytes: [UInt8] = [2, 0xB3, 0xBC, 0xDA, 0x9A, 0x34, 0x12, 0x83]
        let report = bytes.withUnsafeBufferPointer {
            TouchpadReport(bytes: $0.baseAddress!, count: $0.count)
        }
        XCTAssertEqual(report?.contactID, 11)
        XCTAssertTrue(report?.confidence == true)
        XCTAssertTrue(report?.tipSwitch == true)
        XCTAssertEqual(report?.x, 0xABC)
        XCTAssertEqual(report?.y, 0x9AD)
        XCTAssertEqual(report?.scanTime, 0x1234)
        XCTAssertEqual(report?.contactCount, 3)
        XCTAssertTrue(report?.button == true)
    }

    func testMouseUsesSignedRelativeValues() {
        let bytes: [UInt8] = [10, 3, 0xFF, 0x80, 0x7F]
        let report = bytes.withUnsafeBufferPointer {
            RelativeMouseReport(bytes: $0.baseAddress!, count: $0.count)
        }
        XCTAssertEqual(report?.buttons, 3)
        XCTAssertEqual(report?.deltaX, -1)
        XCTAssertEqual(report?.deltaY, -128)
        XCTAssertEqual(report?.wheel, 127)
    }

    func testTouchpadDecodesCapturedHardwareReport() {
        // Captured from the attached TNT go during a single-contact drag.
        let bytes: [UInt8] = [0x02, 0x03, 0x03, 0xE4, 0x62, 0xD4, 0xF1, 0x11]
        let report = bytes.withUnsafeBufferPointer {
            TouchpadReport(bytes: $0.baseAddress!, count: $0.count)
        }
        XCTAssertEqual(report?.contactID, 0)
        XCTAssertTrue(report?.tipSwitch == true)
        XCTAssertTrue(report?.confidence == true)
        XCTAssertEqual(report?.x, 1027)
        XCTAssertEqual(report?.y, 1582)
        XCTAssertEqual(report?.scanTime, 61908)
        XCTAssertEqual(report?.contactCount, 1)
        XCTAssertFalse(report?.button == true)
    }

    func testRejectsShortOrWrongReports() {
        let bytes = [UInt8](repeating: 0, count: 54)
        XCTAssertNil(bytes.withUnsafeBufferPointer { TouchScreenReport(bytes: $0.baseAddress!, count: $0.count) })
        XCTAssertNil(bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: 7) })
        XCTAssertNil(bytes.withUnsafeBufferPointer { RelativeMouseReport(bytes: $0.baseAddress!, count: 4) })
    }
}

final class BatteryReportTests: XCTestCase {
    func testBatteryPercentage() {
        XCTAssertEqual(BatteryReport.percentage(in: "+BATCG=3618,10,3,-812,319,2\r\n"), 10)
        XCTAssertEqual(BatteryReport.percentage(in: "+BATCG=4100,100,3,0,0,2"), 100)
        XCTAssertNil(BatteryReport.percentage(in: "OK"))
        XCTAssertNil(BatteryReport.percentage(in: "+BATCG=3618,101,3"))
        XCTAssertNil(BatteryReport.percentage(in: "+BATCG=3618,unknown,3"))
    }

    func testCompleteBatteryStatus() {
        let charging = BatteryReport.status(in: "+BATCG=3618,10,3,319,285,2\r\n")
        XCTAssertEqual(charging?.voltageMillivolts, 3618)
        XCTAssertEqual(charging?.percentage, 10)
        XCTAssertEqual(charging?.statusCode, 3)
        XCTAssertEqual(charging?.currentMilliamps, 319)
        XCTAssertEqual(charging?.temperatureTenthsCelsius, 285)
        XCTAssertEqual(charging?.auxiliaryValue, 2)
        XCTAssertEqual(charging?.rawReport, "+BATCG=3618,10,3,319,285,2")
        XCTAssertEqual(charging?.chargingState, .charging)

        let discharging = BatteryReport.status(in: "+BATCG=3618,10,3,-812,319,2")
        XCTAssertEqual(discharging?.chargingState, .discharging)
        let idle = BatteryReport.status(in: "+BATCG=4100,100,3,0,250,2")
        XCTAssertEqual(idle?.chargingState, .notCharging)
    }

    func testRejectsIncompleteOrInvalidBatteryStatus() {
        XCTAssertNil(BatteryReport.status(in: "+BATCG=3618,10,3"))
        XCTAssertNil(BatteryReport.status(in: "+BATCG=3618,101,3,-812,319,2"))
        XCTAssertNil(BatteryReport.status(in: "+BATCG=3618,10,unknown,-812,319,2"))
        XCTAssertNil(BatteryReport.status(in: "OK"))
    }
}
