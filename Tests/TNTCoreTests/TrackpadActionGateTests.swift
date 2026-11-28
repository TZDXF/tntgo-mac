import XCTest
@testable import TNTCore

/// `EventPoster` lives in the `TNTGo` executable target, which has no test
/// target. Its two-finger switches are therefore expressed as
/// `TrackpadActionGate` in `TNTCore`, and this file pins every one of them:
/// deleting any single gate has to turn a test red.
final class TrackpadActionGateTests: XCTestCase {
    func testRotationNeedsBothSwitches() {
        let off = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: false)
        XCTAssertFalse(off.postsRotation, "rotation ships off")
        XCTAssertFalse(off.allows(.rotate(0.1, .changed)))

        let gesturesOff = TrackpadActionGate(gesturesEnabled: false, rotationEnabled: true)
        XCTAssertFalse(gesturesOff.postsRotation, "the global gestures switch still applies")

        let on = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: true)
        XCTAssertTrue(on.postsRotation)
        XCTAssertTrue(on.allows(.rotate(0.1, .changed)))
    }

    /// The ended phase carries value 0; a value-based filter would drop it and
    /// leave the target app in "rotating" state.
    func testEndedRotationPhaseIsAllowedEvenWithZeroValue() {
        let on = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: true)
        XCTAssertTrue(on.allows(.rotate(0, .ended)))
        XCTAssertTrue(on.allows(.rotate(0, .began)))
        let off = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: false)
        XCTAssertFalse(off.allows(.rotate(0, .ended)), "nothing may post while rotation is off")
    }

    /// Axis lock is enforced in the recognizer, so its marker never reaches the
    /// poster no matter what the switches say.
    func testAxisLockMarkerIsNeverPosted() {
        for gate in [
            TrackpadActionGate(gesturesEnabled: true, rotationEnabled: true),
            TrackpadActionGate(gesturesEnabled: false, rotationEnabled: false),
        ] {
            XCTAssertFalse(gate.allows(.scrollAxisLock(.vertical)))
            XCTAssertFalse(gate.allows(.scrollAxisLock(.horizontal)))
        }
    }

    func testOtherActionsPassThroughTheGate() {
        let gate = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: false)
        XCTAssertTrue(gate.allows(.leftClick))
        XCTAssertTrue(gate.allows(.scroll(.zero, .began)))
        XCTAssertTrue(gate.allows(.relativeMove(InputPoint(x: 1, y: 1))))
        XCTAssertTrue(gate.allows(.system(.missionControl)))
    }

    func testDefaultsKeepTwoFingerFeaturesOff() {
        let defaults = TrackpadActionGate()
        XCTAssertTrue(defaults.gesturesEnabled)
        XCTAssertFalse(defaults.rotationEnabled)
        XCTAssertFalse(defaults.postsRotation)
    }
}
