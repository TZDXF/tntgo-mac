import XCTest
@testable import TNTCore

final class GestureTests: XCTestCase {
    func testSingleTouchProducesDownDragAndUp() {
        var engine = TouchGestureEngine()
        let a = InputPoint(x: 10, y: 20)
        let b = InputPoint(x: 30, y: 40)
        XCTAssertEqual(engine.process(contacts: [(1, a)], timestamp: 0), [.leftDown(a)])
        XCTAssertEqual(engine.process(contacts: [(1, b)], timestamp: 0.1), [.leftDrag(b)])
        XCTAssertEqual(engine.process(contacts: [], timestamp: 0.2), [.leftUp(b)])
    }

    func testTwoFingerTapCancelsPrimaryClickAndPostsRightClick() {
        var engine = TouchGestureEngine()
        let a = InputPoint(x: 10, y: 20)
        let b = InputPoint(x: 30, y: 40)
        let center = InputPoint(x: 20, y: 30)
        _ = engine.process(contacts: [(1, a)], timestamp: 0)
        XCTAssertEqual(engine.process(contacts: [(1, a), (2, b)], timestamp: 0.05), [.leftUp(a)])
        XCTAssertEqual(engine.process(contacts: [], timestamp: 0.15), [.rightClick(center)])
    }

    func testTwoFingerScrollDoesNotBecomeDragWhenOneFingerRemains() {
        var engine = TouchGestureEngine()
        let a = InputPoint(x: 10, y: 10)
        let b = InputPoint(x: 30, y: 10)
        _ = engine.process(contacts: [(1, a), (2, b)], timestamp: 0)
        let actions = engine.process(
            contacts: [(1, InputPoint(x: 10, y: 30)), (2, InputPoint(x: 30, y: 30))],
            timestamp: 0.1
        )
        XCTAssertEqual(actions, [.scroll(delta: InputPoint(x: 0, y: 20), location: InputPoint(x: 20, y: 30), phase: .began)])
        XCTAssertEqual(engine.process(contacts: [(1, InputPoint(x: 10, y: 30))], timestamp: 0.2), [
            .scroll(delta: InputPoint(x: 0, y: 0), location: InputPoint(x: 20, y: 30), phase: .ended),
        ])
        XCTAssertEqual(engine.process(contacts: [], timestamp: 0.3), [])
    }

    func testTrackpadSingleFingerMovementAndTap() {
        var engine = TrackpadGestureEngine()
        XCTAssertEqual(engine.process(report: makePad(id: 1, x: 100, y: 100), timestamp: 0), [])
        XCTAssertEqual(engine.process(report: makePad(id: 1, x: 160, y: 100), timestamp: 0.01), [
            .relativeMove(InputPoint(x: 60, y: 0)),
        ])
        XCTAssertEqual(engine.process(report: makePad(id: 1, x: 160, y: 100, tip: false, count: 0), timestamp: 0.1), [])
    }

    func testTrackpadQuickTapClicks() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: makePad(id: 1, x: 100, y: 100), timestamp: 0)
        XCTAssertEqual(engine.process(report: makePad(id: 1, x: 100, y: 100, tip: false, count: 0), timestamp: 0.1), [.leftClick])
    }

    func testTrackpadPhysicalButtonMustReleaseLeftButton() {
        var engine = TrackpadGestureEngine()
        XCTAssertEqual(engine.process(report: makePad(id: 1, x: 100, y: 100, button: true), timestamp: 0), [.leftDown])
        XCTAssertEqual(engine.process(report: makePad(id: 1, x: 100, y: 100), timestamp: 0.1), [.leftUp])
    }

    func testTrackpadTwoFingerMovementBecomesScroll() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: makePad(id: 1, x: 100, y: 100, count: 2), timestamp: 0)
        _ = engine.process(report: makePad(id: 2, x: 300, y: 100, count: 2), timestamp: 0.01)
        _ = engine.process(report: makePad(id: 1, x: 110, y: 110, count: 2), timestamp: 0.02)
        _ = engine.process(report: makePad(id: 2, x: 310, y: 110, count: 2), timestamp: 0.03)
        let actions = engine.process(report: makePad(id: 1, x: 120, y: 120, count: 2), timestamp: 0.04)
        XCTAssertEqual(actions, [.scroll(InputPoint(x: 5, y: 5))])
    }

    func testTrackpadPinchDoesNotAlsoScroll() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: makePad(id: 1, x: 100, y: 100, count: 2), timestamp: 0)
        _ = engine.process(report: makePad(id: 2, x: 300, y: 100, count: 2), timestamp: 0.01)
        _ = engine.process(report: makePad(id: 1, x: 80, y: 100, count: 2), timestamp: 0.02)
        let actions = engine.process(report: makePad(id: 2, x: 320, y: 100, count: 2), timestamp: 0.03)
        XCTAssertTrue(actions.contains(.magnify(0, .began)))
        XCTAssertTrue(actions.contains { action in
            if case .magnify(_, .changed) = action { return true }
            return false
        })
        XCTAssertFalse(actions.contains { action in
            if case .scroll = action { return true }
            return false
        })
    }

    private func makePad(
        id: UInt8,
        x: UInt16,
        y: UInt16,
        tip: Bool = true,
        count: UInt8 = 1,
        button: Bool = false
    ) -> TouchpadReport {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = id << 4 | (tip ? 0x03 : 0x01)
        bytes[2] = UInt8(x & 0xFF)
        bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        bytes[4] = UInt8(y >> 4)
        bytes[7] = count | (button ? 0x80 : 0)
        return bytes.withUnsafeBufferPointer {
            TouchpadReport(bytes: $0.baseAddress!, count: $0.count)!
        }
    }
}
