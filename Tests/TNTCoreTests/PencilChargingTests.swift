import Foundation
import XCTest
@testable import TNTCore

final class PencilChargingTests: XCTestCase {
    func testRecognizesObservedChargingHeartbeatValues() {
        XCTAssertTrue(PencilChargingNotification.isChargingHeartbeat(Data([0x20])))
        XCTAssertTrue(PencilChargingNotification.isChargingHeartbeat(Data([0x21])))
    }

    func testRejectsUnknownOrUnexpectedHeartbeatPayloads() {
        XCTAssertFalse(PencilChargingNotification.isChargingHeartbeat(Data()))
        XCTAssertFalse(PencilChargingNotification.isChargingHeartbeat(Data([0x1F])))
        XCTAssertFalse(PencilChargingNotification.isChargingHeartbeat(Data([0x20, 0x00])))
    }
}
