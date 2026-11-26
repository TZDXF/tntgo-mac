import XCTest
@testable import TNTCore

final class PencilButtonTests: XCTestCase {
    func testDecodesCapturedShortLongAndReleaseReports() {
        XCTAssertEqual(decode([0x2C, 0x02, 0x01, 0x01, 0x01]), .shortPress)
        XCTAssertEqual(decode([0x2C, 0x02, 0x01, 0x01, 0x03]), .longPress)
        XCTAssertEqual(decode(Array(repeating: 0, count: 20)), .release)
    }

    func testRejectsUnknownOrTruncatedReports() {
        XCTAssertNil(decode([0x2C, 0x02, 0x01, 0x01]))
        XCTAssertNil(decode([0x2C, 0x02, 0x01, 0x01, 0x02]))
        XCTAssertNil(decode([0x2C, 0x02, 0x01, 0x02, 0x01]))
        XCTAssertNil(decode([0x2C, 0x02, 0x01, 0x01, 0x01, 0x01]))
    }

    func testDelaysSingleClickUntilDoubleClickIntervalExpires() {
        var tracker = PencilButtonGestureTracker(doubleClickInterval: 0.35)
        XCTAssertEqual(tracker.handleShortPress(at: 10), [])
        XCTAssertTrue(tracker.hasPendingSingleClick)
        XCTAssertEqual(tracker.expirePendingSingleClick(at: 10.2), [])
        XCTAssertEqual(tracker.expirePendingSingleClick(at: 10.35), [.singleClick])
        XCTAssertFalse(tracker.hasPendingSingleClick)
    }

    func testRecognizesDoubleClickAndSeparatedSingleClicks() {
        var tracker = PencilButtonGestureTracker(doubleClickInterval: 0.35)
        XCTAssertEqual(tracker.handleShortPress(at: 10), [])
        XCTAssertEqual(tracker.handleShortPress(at: 10.2), [.doubleClick])
        XCTAssertFalse(tracker.hasPendingSingleClick)

        XCTAssertEqual(tracker.handleShortPress(at: 20), [])
        XCTAssertEqual(tracker.handleShortPress(at: 20.5), [.singleClick])
        XCTAssertTrue(tracker.hasPendingSingleClick)
        XCTAssertEqual(tracker.expirePendingSingleClick(at: 20.85), [.singleClick])
    }

    func testLongPressCancelsPendingSingleClick() {
        var tracker = PencilButtonGestureTracker()
        XCTAssertEqual(tracker.handleShortPress(at: 10), [])
        XCTAssertEqual(tracker.handleLongPress(), [.longPress])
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
}
