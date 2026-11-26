import XCTest
@testable import TNTCore

final class PencilButtonTests: XCTestCase {
    func testDecodesPhysicalButtonsAndReleaseReports() {
        XCTAssertEqual(decode([0x2C, 0x02, 0x01, 0x01, 0x01]), .press(.barrel))
        XCTAssertEqual(decode([0x2C, 0x02, 0x01, 0x01, 0x03]), .press(.top))
        XCTAssertEqual(decode(Array(repeating: 0, count: 20)), .release)
    }

    func testRejectsUnknownOrTruncatedReports() {
        XCTAssertNil(decode([0x2C, 0x02, 0x01, 0x01]))
        XCTAssertNil(decode([0x2C, 0x02, 0x01, 0x01, 0x02]))
        XCTAssertNil(decode([0x2C, 0x02, 0x01, 0x02, 0x01]))
        XCTAssertNil(decode([0x2C, 0x02, 0x01, 0x01, 0x01, 0x01]))
    }

    func testDecodesAuxiliaryButtonEvents() {
        XCTAssertEqual(decodeAuxiliary([0x90]), .clickConfirmed)
        XCTAssertEqual(decodeAuxiliary([0x80]), .barrelDoubleClick)
        XCTAssertEqual(decodeAuxiliary([0x91]), .topDoubleClick)
        XCTAssertEqual(decodeAuxiliary([0x93]), .longPressBegan)
        XCTAssertEqual(decodeAuxiliary([0x94]), .longPressEnded)
        XCTAssertEqual(decodeAuxiliary([0x92]), .other(0x92))
        XCTAssertNil(decodeAuxiliary([0x90, 0x00]))
    }

    func testDelaysSingleClickUntilDoubleClickIntervalExpires() {
        var tracker = PencilButtonGestureTracker(doubleClickInterval: 0.35)
        XCTAssertEqual(tracker.handlePress(at: 10), [])
        XCTAssertTrue(tracker.hasPendingSingleClick)
        XCTAssertEqual(tracker.expirePendingSingleClick(at: 10.2), [])
        XCTAssertEqual(tracker.expirePendingSingleClick(at: 10.35), [.singleClick])
        XCTAssertFalse(tracker.hasPendingSingleClick)
    }

    func testRecognizesDoubleClickAndSeparatedSingleClicks() {
        var tracker = PencilButtonGestureTracker(doubleClickInterval: 0.35)
        XCTAssertEqual(tracker.handlePress(at: 10), [])
        XCTAssertEqual(tracker.handlePress(at: 10.2), [.doubleClick])
        XCTAssertFalse(tracker.hasPendingSingleClick)

        XCTAssertEqual(tracker.handlePress(at: 20), [])
        XCTAssertEqual(tracker.handlePress(at: 20.5), [.singleClick])
        XCTAssertTrue(tracker.hasPendingSingleClick)
        XCTAssertEqual(tracker.expirePendingSingleClick(at: 20.85), [.singleClick])
    }

    func testResetCancelsPendingSingleClick() {
        var tracker = PencilButtonGestureTracker()
        XCTAssertEqual(tracker.handlePress(at: 10), [])
        tracker.reset()
        XCTAssertFalse(tracker.hasPendingSingleClick)
        XCTAssertEqual(tracker.expirePendingSingleClick(at: 11), [])
    }

    private func decode(_ prefix: [UInt8]) -> PencilButtonEvent? {
        let bytes = prefix + Array(repeating: 0, count: max(0, 20 - prefix.count))
        return bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return nil }
            return PencilButtonEvent(bytes: base, count: buffer.count)
        }
    }

    private func decodeAuxiliary(_ bytes: [UInt8]) -> PencilAuxiliaryButtonEvent? {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return nil }
            return PencilAuxiliaryButtonEvent(bytes: base, count: buffer.count)
        }
    }
}
