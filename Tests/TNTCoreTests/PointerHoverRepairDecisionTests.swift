import XCTest
@testable import TNTCore

final class PointerHoverRepairDecisionTests: XCTestCase {
    func testLeakedHoverMovementIsRewritten() {
        XCTAssertTrue(PointerHoverRepairDecision.shouldRewriteToMouseMoved(
            clickState: 0, pressure: 0))
    }

    func testARealClickDragIsNeverRewritten() {
        XCTAssertFalse(PointerHoverRepairDecision.shouldRewriteToMouseMoved(
            clickState: 1, pressure: 0))
        XCTAssertFalse(PointerHoverRepairDecision.shouldRewriteToMouseMoved(
            clickState: 0, pressure: 1))
        XCTAssertFalse(PointerHoverRepairDecision.shouldRewriteToMouseMoved(
            clickState: 2, pressure: 1))
    }
}
