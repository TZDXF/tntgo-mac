import XCTest
@testable import TNTCore

final class NativeTouchPointerTrackerTests: XCTestCase {
    private typealias Tracker = NativeTouchPointerTracker<Int>

    func testStationaryBottomContactProducesTapOnRelease() {
        var tracker = Tracker()
        let start = sample(y: 1400, point: InputPoint(x: 200, y: 700))
        XCTAssertNil(process([start], with: &tracker))
        XCTAssertEqual(process([], with: &tracker)?.actions, [.tap(InputPoint(x: 200, y: 700), clickCount: 1)])
    }

    func testMovedBottomContactDoesNotProduceSecondClickAfterDockGesture() {
        var tracker = Tracker()
        XCTAssertNil(process([sample(y: 1400, point: InputPoint(x: 200, y: 700))], with: &tracker))
        XCTAssertNil(process([sample(y: 1300, point: InputPoint(x: 200, y: 650))], with: &tracker))
        XCTAssertNil(process([], with: &tracker))
    }

    func testManySmallMovementsStillCountAsADrag() {
        var tracker = Tracker()
        XCTAssertNil(process([sample(y: 1400, point: InputPoint(x: 200, y: 700))], with: &tracker))
        XCTAssertNil(process([sample(y: 1390, point: InputPoint(x: 200, y: 695))], with: &tracker))
        XCTAssertNil(process([sample(y: 1380, point: InputPoint(x: 200, y: 690))], with: &tracker))
        XCTAssertNil(process([sample(y: 1370, point: InputPoint(x: 200, y: 685))], with: &tracker))
        XCTAssertNil(process([sample(y: 1400, point: InputPoint(x: 200, y: 700))], with: &tracker))
        XCTAssertNil(process([], with: &tracker))
    }

    func testInteriorAndMultiContactSessionsDoNotProduceTap() {
        var tracker = Tracker()
        let first = sample(id: 1, y: 1400, point: .zero)
        let second = sample(id: 2, y: 1400, point: .zero)
        XCTAssertNil(process([sample(y: 1200, point: .zero)], with: &tracker))
        XCTAssertNil(process([first], with: &tracker))
        XCTAssertNil(process([], with: &tracker))

        // A gesture that begins with one finger often reports it before the
        // other fingers arrive. The last finger lifting still isn't a tap.
        XCTAssertNil(process([first], with: &tracker))
        XCTAssertNil(process([first, second], with: &tracker))
        XCTAssertNil(process([first], with: &tracker))
        XCTAssertNil(process([], with: &tracker))
    }

    func testTapRetainsTheOriginalTargetAndUsesTheReleasePosition() {
        var tracker = Tracker()
        let down = sample(y: 600, point: InputPoint(x: 200, y: 300))
        let moved = sample(y: 605, point: InputPoint(x: 200, y: 302))
        XCTAssertNil(tracker.process(samples: [down], timestamp: 1) { _ in (42, .tapAndDrag(maximumTapDuration: 0.5)) })
        XCTAssertNil(tracker.process(samples: [moved], timestamp: 1.1) { _ in (43, .tapOnly) })
        let tap = tracker.process(samples: [], timestamp: 1.25) { _ in (43, .tapOnly) }
        XCTAssertEqual(tap?.target, 42)
        XCTAssertEqual(tap?.actions, [.tap(moved.point, clickCount: 1)])
    }

    func testWindowDragStartsAtTheOriginalTouchAndEndsWithoutClicking() {
        var tracker = Tracker()
        let first = sample(y: 600, point: InputPoint(x: 200, y: 300))
        let insideTolerance = sample(y: 604, point: InputPoint(x: 202, y: 302))
        let moved = sample(y: 640, point: InputPoint(x: 220, y: 320))
        let last = sample(y: 660, point: InputPoint(x: 236, y: 330))

        XCTAssertNil(drag([first], at: 1, with: &tracker))
        XCTAssertNil(drag([insideTolerance], at: 1.05, with: &tracker))
        XCTAssertEqual(drag([moved], at: 1.1, with: &tracker)?.actions, [
            .directDragStarted(first.point), .directDragChanged(moved.point),
        ])
        XCTAssertEqual(drag([last], at: 1.2, with: &tracker)?.actions, [.directDragChanged(last.point)])
        XCTAssertEqual(drag([], at: 1.3, with: &tracker)?.actions, [.directDragEnded(last.point)])
        XCTAssertNil(drag([], at: 1.4, with: &tracker))
    }

    func testSecondFingerEndsAnActiveDragAndDrainsTheRestOfTheGesture() {
        var tracker = Tracker()
        let first = sample(y: 600, point: .zero)
        let moved = sample(y: 640, point: InputPoint(x: 20, y: 0))
        let second = sample(id: 2, y: 600, point: InputPoint(x: 25, y: 0))

        XCTAssertNil(drag([first], at: 1, with: &tracker))
        XCTAssertNotNil(drag([moved], at: 1.1, with: &tracker))
        XCTAssertEqual(drag([moved, second], at: 1.2, with: &tracker)?.actions, [.directDragEnded(moved.point)])
        XCTAssertNil(drag([moved], at: 1.3, with: &tracker))
        XCTAssertNil(drag([], at: 1.4, with: &tracker))
    }

    func testStationaryHoldInMissionControlDoesNotClickOnRelease() {
        var tracker = Tracker()
        XCTAssertNil(drag([sample(y: 600, point: .zero)], at: 1, with: &tracker))
        XCTAssertNil(drag([], at: 1.6, with: &tracker))
    }

    private func drag(_ samples: [Tracker.Sample], at timestamp: TimeInterval, with tracker: inout Tracker) -> Tracker.Output? {
        tracker.process(samples: samples, timestamp: timestamp) { _ in (42, .tapAndDrag(maximumTapDuration: 0.5)) }
    }

    private func process(_ samples: [Tracker.Sample], with tracker: inout Tracker) -> Tracker.Output? {
        tracker.process(samples: samples, timestamp: 0) { sample in
            Double(sample.contact.y) / TouchScreenReport.maximumY >= 0.94 ? (1, .tapOnly) : nil
        }
    }

    private func sample(id: UInt8 = 1, y: UInt16, point: InputPoint) -> Tracker.Sample {
        Tracker.Sample(
            contact: TouchContact(id: id, tipSwitch: true, x: 1000, y: y),
            point: point
        )
    }
}
