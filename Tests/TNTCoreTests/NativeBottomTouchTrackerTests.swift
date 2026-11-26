import XCTest
@testable import TNTCore

final class NativeBottomTouchTrackerTests: XCTestCase {
    func testStationaryBottomContactProducesTapOnRelease() {
        var tracker = NativeBottomTouchTracker()
        let start = sample(y: 1400, point: InputPoint(x: 200, y: 700))
        XCTAssertNil(tracker.process(samples: [start]))
        XCTAssertEqual(tracker.process(samples: []), InputPoint(x: 200, y: 700))
    }

    func testMovedBottomContactDoesNotProduceSecondClickAfterDockGesture() {
        var tracker = NativeBottomTouchTracker()
        XCTAssertNil(tracker.process(samples: [sample(y: 1400, point: InputPoint(x: 200, y: 700))]))
        XCTAssertNil(tracker.process(samples: [sample(y: 1300, point: InputPoint(x: 200, y: 650))]))
        XCTAssertNil(tracker.process(samples: []))
    }

    func testManySmallMovementsStillCountAsADrag() {
        var tracker = NativeBottomTouchTracker()
        XCTAssertNil(tracker.process(samples: [sample(y: 1400, point: InputPoint(x: 200, y: 700))]))
        XCTAssertNil(tracker.process(samples: [sample(y: 1390, point: InputPoint(x: 200, y: 695))]))
        XCTAssertNil(tracker.process(samples: [sample(y: 1380, point: InputPoint(x: 200, y: 690))]))
        XCTAssertNil(tracker.process(samples: [sample(y: 1370, point: InputPoint(x: 200, y: 685))]))
        XCTAssertNil(tracker.process(samples: []))
    }

    func testInteriorAndMultiContactSessionsDoNotProduceTap() {
        var interior = NativeBottomTouchTracker()
        XCTAssertNil(interior.process(samples: [sample(y: 1200, point: .zero)]))
        XCTAssertNil(interior.process(samples: []))

        var multiple = NativeBottomTouchTracker()
        XCTAssertNil(multiple.process(samples: [
            sample(id: 1, y: 1400, point: .zero),
            sample(id: 2, y: 1400, point: .zero),
        ]))
        XCTAssertNil(multiple.process(samples: []))
    }

    private func sample(id: UInt8 = 1, y: UInt16, point: InputPoint) -> NativeBottomTouchTracker.Sample {
        NativeBottomTouchTracker.Sample(
            contact: TouchContact(id: id, tipSwitch: true, x: 1000, y: y),
            point: point
        )
    }
}
