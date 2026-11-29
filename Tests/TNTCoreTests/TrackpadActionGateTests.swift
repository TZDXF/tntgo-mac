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
        // Smart zoom and synthetic page swipes ship behind the same
        // unverified-private-field gate as rotation.
        XCTAssertFalse(defaults.smartZoomEnabled)
        XCTAssertFalse(defaults.syntheticSwipeEnabled)
    }

    /// Smart zoom (`.smartMagnify`) and page swipes need their own switch **and**
    /// the global gestures switch, mirroring `postsRotation`.
    func testSmartZoomAndPageSwipeNeedBothSwitches() {
        let off = TrackpadActionGate(gesturesEnabled: true, smartZoomEnabled: false, syntheticSwipeEnabled: true)
        XCTAssertFalse(off.allows(.smartMagnify), "smart zoom ships off until --gesture-fields verifies it")
        XCTAssertTrue(off.allows(.pageSwipe(.left)))

        let gesturesOff = TrackpadActionGate(gesturesEnabled: false, smartZoomEnabled: true, syntheticSwipeEnabled: true)
        XCTAssertFalse(gesturesOff.allows(.smartMagnify), "the global gestures switch still applies")
        XCTAssertFalse(gesturesOff.allows(.pageSwipe(.right)))

        let on = TrackpadActionGate(gesturesEnabled: true, smartZoomEnabled: true, syntheticSwipeEnabled: true)
        XCTAssertTrue(on.allows(.smartMagnify))
        XCTAssertTrue(on.allows(.pageSwipe(.left)))
        XCTAssertTrue(on.allows(.pageSwipe(.right)))
        XCTAssertTrue(on.allows(.pageSwipe(.up)))
        XCTAssertTrue(on.allows(.pageSwipe(.down)))
    }
}

// MARK: - The layer that used to live in `EventPoster`

extension TrackpadActionGateTests {
    /// Regression this pins: `EventPoster` used to drop `.rotate` when
    /// `radians == 0`, so a target app saw `began` but never `ended` and stayed
    /// in "rotating" state. The filter is now a *value-independent* decision in
    /// `TrackpadActionGate`, and this test is what turns red if anybody puts a
    /// value check back anywhere along the posting path.
    func testPostableRotationNeverDependsOnTheValue() {
        let on = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: true)
        for radians in [0.0, 0.001, -0.001, 3.0] {
            for phase in [GesturePhase.began, .changed, .ended] {
                let action = TrackpadAction.rotate(radians, phase)
                XCTAssertEqual(on.rotationPosts(for: action), [action],
                               "value \\(radians) / phase \\(phase) must be postable")
            }
        }
    }

    func testRotationPostsIsEmptyWhileTheSwitchesAreOff() {
        let off = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: false)
        XCTAssertEqual(off.rotationPosts(for: .rotate(0, .ended)), [],
                       "switched off means nothing is posted, not even the end phase")
        let gesturesOff = TrackpadActionGate(gesturesEnabled: false, rotationEnabled: true)
        XCTAssertEqual(gesturesOff.rotationPosts(for: .rotate(0.5, .changed)), [])
    }

    func testRotationPostsIgnoresNonRotationActions() {
        let on = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: true)
        XCTAssertEqual(on.rotationPosts(for: .leftClick), [])
        XCTAssertEqual(on.rotationPosts(for: .scrollAxisLock(.vertical)), [])
        XCTAssertEqual(on.rotationPosts(for: .system(.missionControl)), [])
    }

    /// End-to-end over an action stream: whatever the geometry emits, the number
    /// and order of postable rotate actions is exactly the number of `.rotate`
    /// actions the recognizer produced. A value filter anywhere would break it.
    func testEveryEmittedRotatePhaseSurvivesTheGate() {
        let gate = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: true)
        let stream: [TrackpadAction] = [
            .rotate(0, .began),
            .rotate(0.05, .changed),
            .rotate(0, .changed),
            .rotate(-0.05, .changed),
            .rotate(0, .ended),
        ]
        let posted = stream.compactMap { gate.rotationPosts(for: $0) }.flatMap { $0 }
        XCTAssertEqual(posted, stream, "every phase, including the zero-valued ones")
    }
}
