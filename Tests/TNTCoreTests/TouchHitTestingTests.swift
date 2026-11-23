import CoreGraphics
import XCTest
@testable import TNTCore

final class TouchHitTestingTests: XCTestCase {
    func testControlHitSlopUsesNearestInteriorPoint() {
        let frame = CGRect(x: 100, y: 100, width: 60, height: 30)
        XCTAssertEqual(
            TouchHitTesting.snappedPoint(.init(x: 92, y: 115), to: frame),
            InputPoint(x: 101, y: 115)
        )
        XCTAssertEqual(
            TouchHitTesting.snappedPoint(.init(x: 120, y: 110), to: frame),
            InputPoint(x: 120, y: 110)
        )
        XCTAssertNil(TouchHitTesting.snappedPoint(.init(x: 80, y: 115), to: frame))
    }

    func testWindowEdgesAndTitleBarAreDirectManipulationRegions() {
        let frame = CGRect(x: 100, y: 100, width: 500, height: 400)
        XCTAssertEqual(
            TouchHitTesting.windowManipulationPoint(.init(x: 96, y: 300), frame: frame),
            InputPoint(x: 101, y: 300)
        )
        XCTAssertEqual(
            TouchHitTesting.windowManipulationPoint(.init(x: 300, y: 112), frame: frame),
            InputPoint(x: 300, y: 112)
        )
        XCTAssertNil(TouchHitTesting.windowManipulationPoint(.init(x: 300, y: 300), frame: frame))
    }
}
