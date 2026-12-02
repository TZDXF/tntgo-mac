import XCTest
@testable import TNTCore

final class InteractionTests: XCTestCase {
    private let a = InputPoint(x: 100, y: 100)
    private let b = InputPoint(x: 300, y: 100)

    func testTrackpadSingleFingerMovementAndQuickTap() {
        var engine = TrackpadGestureEngine()
        XCTAssertEqual(engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: 0), [])
        XCTAssertNil(engine.recognizedGestureThisReport)
        XCTAssertEqual(engine.process(report: makePad(id: 0, x: 160, y: 100), timestamp: 0.01), [.relativeMove(InputPoint(x: 60, y: 0))])
        XCTAssertEqual(engine.recognizedGestureThisReport, .singleFingerMove)
        XCTAssertEqual(engine.process(report: makePad(id: 0, x: 160, y: 100, tip: false, count: 0), timestamp: 0.1), [])
        XCTAssertNil(engine.recognizedGestureThisReport)

        _ = engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: 0.2)
        XCTAssertEqual(engine.process(report: makePad(id: 0, x: 100, y: 100, tip: false, count: 0), timestamp: 0.3), [.leftClick])
        XCTAssertEqual(engine.recognizedGestureThisReport, .singleTap)
    }

    func testTrackpadContactPositionsFollowMovementAndRelease() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: 0)
        _ = engine.process(report: makePad(id: 1, x: 300, y: 100, count: 0), timestamp: 0.01)
        XCTAssertEqual(engine.activeContactPositions, [0: a, 1: b])

        _ = engine.process(report: makePad(id: 0, x: 100, y: 160), timestamp: 0.02)
        XCTAssertEqual(engine.activeContactPositions, [0: InputPoint(x: 100, y: 160), 1: b])

        _ = engine.process(report: makePad(id: 0, x: 100, y: 160, tip: false), timestamp: 0.03)
        XCTAssertEqual(engine.activeContactPositions, [1: b])

        _ = engine.process(report: makePad(id: 1, x: 300, y: 100, tip: false), timestamp: 0.04)
        XCTAssertTrue(engine.activeContactPositions.isEmpty)

        _ = engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: 0.05)
        _ = engine.reset()
        XCTAssertTrue(engine.activeContactPositions.isEmpty)
    }

    func testTrackpadDoubleTapHoldThenMoveDragsUntilRelease() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: 0)
        XCTAssertEqual(
            engine.process(report: makePad(id: 0, x: 100, y: 100, tip: false, count: 0), timestamp: 0.1),
            [.leftClick]
        )

        XCTAssertEqual(engine.process(report: makePad(id: 0, x: 105, y: 100), timestamp: 0.2), [])
        XCTAssertEqual(engine.process(report: makePad(id: 0, x: 165, y: 100), timestamp: 0.22), [
            .tapDragStarted,
            .relativeMove(InputPoint(x: 60, y: 0)),
        ])
        XCTAssertEqual(engine.recognizedGestureThisReport, .tapDrag)
        XCTAssertEqual(engine.process(report: makePad(id: 0, x: 185, y: 110), timestamp: 0.24), [
            .relativeMove(InputPoint(x: 20, y: 10)),
        ])
        XCTAssertNil(engine.recognizedGestureThisReport)
        XCTAssertEqual(
            engine.process(report: makePad(id: 0, x: 185, y: 110, tip: false, count: 0), timestamp: 0.35),
            [.tapDragEnded]
        )
    }

    func testTrackpadSecondTapWithoutMovementRemainsDoubleClick() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: 0)
        _ = engine.process(report: makePad(id: 0, x: 100, y: 100, tip: false, count: 0), timestamp: 0.1)
        _ = engine.process(report: makePad(id: 0, x: 105, y: 100), timestamp: 0.2)
        XCTAssertEqual(
            engine.process(report: makePad(id: 0, x: 105, y: 100, tip: false, count: 0), timestamp: 0.3),
            [.leftDoubleClick]
        )
        XCTAssertEqual(engine.recognizedGestureThisReport, .doubleTap)
    }

    func testTrackpadTripleTapEmitsTripleClickThenStartsANewSequence() {
        var engine = TrackpadGestureEngine()
        let expected: [TrackpadAction] = [.leftClick, .leftDoubleClick, .leftTripleClick]
        for (index, action) in expected.enumerated() {
            let start = Double(index) * 0.2
            _ = engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: start)
            XCTAssertEqual(
                engine.process(report: makePad(id: 0, x: 100, y: 100, tip: false, count: 0), timestamp: start + 0.1),
                [action],
                "tap \(index + 1)"
            )
        }

        _ = engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: 0.7)
        XCTAssertEqual(
            engine.process(report: makePad(id: 0, x: 100, y: 100, tip: false, count: 0), timestamp: 0.8),
            [.leftClick]
        )
    }

    func testTrackpadExpiredOrDistantSecondTapDoesNotStartDrag() {
        for secondTouch in [(time: 0.5, point: InputPoint(x: 100, y: 100)), (time: 0.2, point: InputPoint(x: 300, y: 100))] {
            var engine = TrackpadGestureEngine()
            _ = engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: 0)
            _ = engine.process(report: makePad(id: 0, x: 100, y: 100, tip: false, count: 0), timestamp: 0.1)
            _ = engine.process(
                report: makePad(id: 0, x: UInt16(secondTouch.point.x), y: UInt16(secondTouch.point.y)),
                timestamp: secondTouch.time
            )
            let moved = InputPoint(x: secondTouch.point.x + 60, y: secondTouch.point.y)
            XCTAssertEqual(
                engine.process(
                    report: makePad(id: 0, x: UInt16(moved.x), y: UInt16(moved.y)),
                    timestamp: secondTouch.time + 0.02
                ),
                [.relativeMove(InputPoint(x: 60, y: 0))]
            )
        }
    }

    func testTrackpadLowerRightPhysicalClickIsRightClick() {
        var engine = TrackpadGestureEngine()
        let actions = engine.process(report: makePad(id: 0, x: 2600, y: 1600, button: true), timestamp: 0)
        XCTAssertEqual(actions, [.rightClick])
    }

    func testTrackpadTwoFingerScrollHasLifecycleAndEndsOnRelease() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: makePad(id: 0, x: 100, y: 100, count: 2), timestamp: 0)
        _ = engine.process(report: makePad(id: 1, x: 300, y: 100, count: 0), timestamp: 0.01)
        var actions = engine.process(report: makePad(id: 0, x: 110, y: 110, count: 2), timestamp: 0.02)
        actions += engine.process(report: makePad(id: 1, x: 310, y: 110, count: 0), timestamp: 0.03)
        actions += engine.process(report: makePad(id: 0, x: 120, y: 120, count: 2), timestamp: 0.04)
        XCTAssertTrue(actions.contains { if case .scroll(_, .began) = $0 { return true }; return false })
        let ended = engine.process(report: makePad(id: 0, x: 120, y: 120, tip: false, count: 0), timestamp: 0.05)
        XCTAssertTrue(ended.contains(.scroll(.zero, .ended)))
    }

    func testEndingTrackpadOutputPreservesContactsForContinuedRecognition() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: makePad(id: 0, x: 100, y: 100), timestamp: 0)
        _ = engine.process(report: makePad(id: 1, x: 300, y: 100), timestamp: 0.01)
        _ = engine.process(report: makePad(id: 0, x: 120, y: 120), timestamp: 0.02)
        _ = engine.process(report: makePad(id: 1, x: 320, y: 120), timestamp: 0.03)
        XCTAssertEqual(engine.endActiveGestures(), [.scroll(.zero, .ended)])
        XCTAssertEqual(engine.endActiveGestures(), [])
        XCTAssertTrue(engine.hasActiveInput)
        XCTAssertEqual(engine.activeContactPositions, [
            0: InputPoint(x: 120, y: 120), 1: InputPoint(x: 320, y: 120),
        ])

        _ = engine.process(report: makePad(id: 0, x: 125, y: 125), timestamp: 0.04)
        XCTAssertEqual(engine.recognizedGestureThisReport, .twoFingerScroll)
        _ = engine.process(report: makePad(id: 0, x: 125, y: 125, tip: false), timestamp: 0.05)
        XCTAssertTrue(engine.hasActiveInput)
        _ = engine.process(report: makePad(id: 1, x: 320, y: 120, tip: false), timestamp: 0.06)
        XCTAssertFalse(engine.hasActiveInput)
    }

    func testTrackpadPhysicalButtonCountsAsActiveInputWithoutContacts() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: makePad(id: 0, x: 0, y: 0, tip: false, button: true), timestamp: 0)
        XCTAssertTrue(engine.activeContactPositions.isEmpty)
        XCTAssertTrue(engine.hasActiveInput)
        _ = engine.process(report: makePad(id: 0, x: 0, y: 0, tip: false), timestamp: 0.01)
        XCTAssertFalse(engine.hasActiveInput)
    }

    func testTrackpadThreeAndFourFingerTaps() {
        for (count, expected) in [(3, SystemAction.spotlight), (4, .notificationCenter)] {
            var engine = TrackpadGestureEngine()
            for id in 0..<count {
                _ = engine.process(report: makePad(id: UInt8(id), x: UInt16(100 + id * 80), y: 100, count: 1), timestamp: Double(id) * 0.005)
            }
            var actions: [TrackpadAction] = []
            for id in 0..<count {
                actions += engine.process(report: makePad(id: UInt8(id), x: UInt16(100 + id * 80), y: 100, tip: false, count: 0), timestamp: 0.1 + Double(id) * 0.005)
            }
            XCTAssertEqual(actions, [.system(expected)])
        }
    }

    func testTrackpadThreeFingerDownShowsDesktop() {
        var engine = TrackpadGestureEngine()
        let initial = [(0, a), (1, b), (2, InputPoint(x: 200, y: 300))]
        for (id, point) in initial {
            _ = engine.process(report: makePad(id: UInt8(id), x: UInt16(point.x), y: UInt16(point.y)), timestamp: Double(id) * 0.005)
        }
        // The device streams held contacts continuously; keep every finger fresh
        // across the arm delay, then move.
        for frame in 1...8 {
            for (id, point) in initial {
                _ = engine.process(report: makePad(id: UInt8(id), x: UInt16(point.x), y: UInt16(point.y)), timestamp: 0.01 * Double(frame))
            }
        }
        var actions: [TrackpadAction] = []
        for (id, point) in initial {
            actions += engine.process(report: makePad(id: UInt8(id), x: UInt16(point.x), y: UInt16(point.y + 220)), timestamp: 0.09 + Double(id) * 0.005)
        }
        XCTAssertTrue(actions.contains(.system(.showDesktop)))
    }

    func testTrackpadSystemSwipeDoesNotTurnIntoScrollWhenOneFingerLifts() {
        var engine = TrackpadGestureEngine()
        let initial = [
            (0, InputPoint(x: 100, y: 300)),
            (1, InputPoint(x: 300, y: 300)),
            (2, InputPoint(x: 200, y: 300)),
        ]
        for (id, point) in initial {
            _ = engine.process(report: makePad(id: UInt8(id), x: UInt16(point.x), y: UInt16(point.y)), timestamp: Double(id) * 0.005)
        }
        // Keep every finger fresh across the arm delay, then swipe.
        for frame in 1...8 {
            for (id, point) in initial {
                _ = engine.process(report: makePad(id: UInt8(id), x: UInt16(point.x), y: UInt16(point.y)), timestamp: 0.01 * Double(frame))
            }
        }
        var actions: [TrackpadAction] = []
        for (id, point) in initial {
            actions += engine.process(report: makePad(id: UInt8(id), x: UInt16(point.x), y: UInt16(point.y - 220)), timestamp: 0.09 + Double(id) * 0.005)
        }
        XCTAssertTrue(actions.contains(.system(.missionControl)))

        // Mission Control fired; lift one finger and keep moving the remaining
        // two. The remainder of the same contact group must stay a system
        // gesture, never become a scroll or pinch.
        let remaining = [(0, InputPoint(x: a.x, y: 80)), (1, InputPoint(x: b.x, y: 80))]
        for (id, point) in remaining {
            actions += engine.process(report: makePad(id: UInt8(id), x: UInt16(point.x), y: UInt16(point.y + 30)), timestamp: 0.10 + Double(id) * 0.005)
        }
        for (id, point) in remaining {
            actions += engine.process(report: makePad(id: UInt8(id), x: UInt16(point.x), y: UInt16(point.y + 60)), timestamp: 0.11 + Double(id) * 0.005)
        }
        XCTAssertFalse(actions.contains { if case .scroll = $0 { return true }; return false })
        XCTAssertFalse(actions.contains { if case .magnify = $0 { return true }; return false })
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
        return bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
    }
}
