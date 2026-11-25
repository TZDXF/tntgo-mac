import XCTest
@testable import TNTCore

final class NativeTouchEdgeGestureTests: XCTestCase {
    func testBottomEdgeUpwardStrokeRevealsDockOnlyOnce() {
        var tracker = NativeTouchEdgeGestureTracker()
        XCTAssertFalse(tracker.process(contacts: [contact(y: 1400)]))
        XCTAssertFalse(tracker.process(contacts: [contact(y: 1360)]))
        XCTAssertTrue(tracker.process(contacts: [contact(y: 1250)]))
        XCTAssertFalse(tracker.process(contacts: [contact(y: 1150)]))
    }

    func testInteriorAndHorizontalStrokesDoNotRevealDock() {
        var interior = NativeTouchEdgeGestureTracker()
        XCTAssertFalse(interior.process(contacts: [contact(y: 1200)]))
        XCTAssertFalse(interior.process(contacts: [contact(y: 900)]))

        var horizontal = NativeTouchEdgeGestureTracker()
        XCTAssertFalse(horizontal.process(contacts: [contact(x: 500, y: 1400)]))
        XCTAssertFalse(horizontal.process(contacts: [contact(x: 900, y: 1250)]))
    }

    func testMultiTouchAndReleaseResetTheSession() {
        var tracker = NativeTouchEdgeGestureTracker()
        XCTAssertFalse(tracker.process(contacts: [contact(id: 1, y: 1400), contact(id: 2, y: 1400)]))
        XCTAssertFalse(tracker.process(contacts: [contact(id: 1, y: 1200)]))
        XCTAssertFalse(tracker.process(contacts: []))
        XCTAssertFalse(tracker.process(contacts: [contact(y: 1400)]))
        XCTAssertTrue(tracker.process(contacts: [contact(y: 1240)]))
    }

    private func contact(id: UInt8 = 1, x: UInt16 = 1000, y: UInt16) -> TouchContact {
        TouchContact(id: id, tipSwitch: true, x: x, y: y)
    }
}
