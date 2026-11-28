import XCTest
@testable import TNTCore

final class TrackpadFrameTests: XCTestCase {
    private func sample(
        id: UInt8,
        x: UInt16,
        y: UInt16,
        tip: Bool = true,
        count: UInt8 = 1,
        scan: UInt16
    ) -> TrackpadContactSample {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = id << 4 | (tip ? 0x03 : 0x01)
        bytes[2] = UInt8(x & 0xFF)
        bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        bytes[4] = UInt8(y >> 4)
        bytes[5] = UInt8(scan & 0xFF)
        bytes[6] = UInt8(scan >> 8)
        bytes[7] = count
        let report = bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
        return TrackpadContactSample(report: report, timestamp: 0)
    }

    func testReportsSharingScanTimeLandInOneTick() {
        var builder = TrackpadFrameBuilder()
        let first = builder.append(sample(id: 0, x: 100, y: 100, count: 2, scan: 500).report, timestamp: 0)
        XCTAssertTrue(first.startsNewTick)
        XCTAssertNil(first.completedTick)
        XCTAssertEqual(first.tickIndex, 1)

        let second = builder.append(sample(id: 1, x: 300, y: 100, count: 2, scan: 500).report, timestamp: 0.001)
        XCTAssertFalse(second.startsNewTick)
        XCTAssertNil(second.completedTick)
        XCTAssertEqual(second.tickIndex, 1)
        XCTAssertEqual(builder.currentSamples.count, 2)
        XCTAssertEqual(builder.currentTick?.contactCount, 2)
    }

    func testNewScanTimeClosesPreviousTickAndExposesItsContacts() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(sample(id: 0, x: 100, y: 100, count: 2, scan: 500).report, timestamp: 0)
        _ = builder.append(sample(id: 1, x: 300, y: 100, count: 2, scan: 500).report, timestamp: 0.001)

        let third = builder.append(sample(id: 0, x: 110, y: 100, count: 2, scan: 501).report, timestamp: 0.01)
        XCTAssertTrue(third.startsNewTick)
        XCTAssertEqual(third.tickIndex, 2)
        XCTAssertEqual(third.completedTick?.scanTime, 500)
        XCTAssertEqual(third.completedTick?.contactCount, 2)
        XCTAssertEqual(builder.currentSamples.count, 1)
    }

    func testTickUsesLatestStatePerContactAndDropsLiftedFingers() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(sample(id: 0, x: 100, y: 100, scan: 700).report, timestamp: 0)
        _ = builder.append(sample(id: 1, x: 300, y: 100, tip: false, count: 1, scan: 700).report, timestamp: 0.001)
        _ = builder.append(sample(id: 0, x: 140, y: 120, scan: 700).report, timestamp: 0.002)

        let tick = builder.currentTick
        XCTAssertEqual(tick?.contactCount, 1)
        XCTAssertEqual(tick?.activeContacts.first?.contactID, 0)
        XCTAssertEqual(tick?.activeContacts.first?.point, InputPoint(x: 140, y: 120))
    }

    func testNonAdjacentScanTimesStartFreshTicksWithoutMerging() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(sample(id: 0, x: 10, y: 10, scan: 100).report, timestamp: 0)
        _ = builder.append(sample(id: 0, x: 20, y: 10, scan: 102).report, timestamp: 0.01)
        let third = builder.append(sample(id: 0, x: 30, y: 10, scan: 100).report, timestamp: 0.02)
        XCTAssertTrue(third.startsNewTick)
        XCTAssertEqual(third.completedTick?.scanTime, 102)
        XCTAssertEqual(third.completedTick?.contactCount, 1)
        XCTAssertEqual(third.tickIndex, 3)
    }

    func testScanTimeWraparoundStillProducesDistinctTicks() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(sample(id: 0, x: 10, y: 10, scan: 65535).report, timestamp: 0)
        let wrapped = builder.append(sample(id: 0, x: 12, y: 10, scan: 0).report, timestamp: 0.01)
        XCTAssertTrue(wrapped.startsNewTick)
        XCTAssertEqual(wrapped.completedTick?.scanTime, 65535)
        XCTAssertEqual(wrapped.tickIndex, 2)
    }

    func testTickGeometryUsesOnlyContactsStillDown() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(sample(id: 0, x: 100, y: 200, count: 2, scan: 900).report, timestamp: 0)
        _ = builder.append(sample(id: 1, x: 400, y: 200, count: 2, scan: 900).report, timestamp: 0.001)

        let tick = builder.currentTick
        XCTAssertEqual(tick?.centroid, InputPoint(x: 250, y: 200))
        XCTAssertEqual(tick?.firstTwoContactDistance, 300)
        XCTAssertEqual(tick?.firstTwoContactAngle, 0)

        _ = builder.append(sample(id: 2, x: 250, y: 500, count: 3, scan: 900).report, timestamp: 0.002)
        XCTAssertNil(builder.currentTick?.firstTwoContactDistance)
        XCTAssertNil(builder.currentTick?.firstTwoContactAngle)
        XCTAssertEqual(builder.currentTick?.contactCount, 3)
    }

    func testAngleTracksRotationAcrossTicks() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(sample(id: 0, x: 100, y: 100, count: 2, scan: 1).report, timestamp: 0)
        _ = builder.append(sample(id: 1, x: 100, y: 300, count: 2, scan: 1).report, timestamp: 0.001)
        let before = builder.currentTick?.firstTwoContactAngle
        XCTAssertNotNil(before)

        _ = builder.append(sample(id: 0, x: 200, y: 200, count: 2, scan: 2).report, timestamp: 0.01)
        _ = builder.append(sample(id: 1, x: 100, y: 100, count: 2, scan: 2).report, timestamp: 0.011)
        let after = builder.currentTick?.firstTwoContactAngle
        XCTAssertNotNil(after)
        XCTAssertNotEqual(before, after)
    }

    func testResetDropsTickAccounting() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(sample(id: 0, x: 1, y: 1, scan: 5).report, timestamp: 0)
        builder.reset()
        XCTAssertNil(builder.currentTick)
        XCTAssertEqual(builder.tickIndex, 0)
        let next = builder.append(sample(id: 0, x: 1, y: 1, scan: 5).report, timestamp: 1)
        XCTAssertTrue(next.startsNewTick)
        XCTAssertEqual(next.tickIndex, 1)
    }
}

final class TrackpadGestureMappingTests: XCTestCase {
    func testEveryGestureHasExactlyOneRuleInBothPresets() {
        for mapping in [TrackpadGestureMapping.currentBehavior, .macBookReference] {
            XCTAssertEqual(mapping.rules.count, TrackpadGesture.allCases.count)
            for gesture in TrackpadGesture.allCases {
                XCTAssertEqual(mapping.rules.filter { $0.gesture == gesture }.count, 1, "\(gesture)")
            }
            XCTAssertTrue(mapping.conflicts.isEmpty)
        }
    }

    func testCurrentBehaviorPresetMatchesShippedHardcodedMapping() {
        let mapping = TrackpadGestureMapping.currentBehavior
        XCTAssertEqual(mapping.binding(for: .threeFingerSwipeDown), .system(.showDesktop))
        XCTAssertEqual(mapping.binding(for: .threeFingerTap), .system(.spotlight))
        XCTAssertEqual(mapping.binding(for: .fourFingerTap), .system(.notificationCenter))
        XCTAssertEqual(mapping.binding(for: .fourFingerSwipeHorizontal), .system(.switchSpace(.right)))
        XCTAssertEqual(mapping.binding(for: .twoFingerTap), .secondaryClick)
        XCTAssertTrue(mapping.isEnabled(.threeFingerDrag) == false)
        XCTAssertTrue(mapping.isEnabled(.twoFingerRotate) == false)
    }

    func testMacBookReferenceMovestheAgreedBindings() {
        let mapping = TrackpadGestureMapping.macBookReference
        XCTAssertEqual(mapping.binding(for: .threeFingerSwipeDown), .system(.appExpose))
        XCTAssertEqual(mapping.binding(for: .fourFingerSpread), .system(.showDesktop))
        XCTAssertEqual(mapping.binding(for: .fourFingerPinch), .system(.launchpad))
        XCTAssertEqual(mapping.binding(for: .fourFingerSwipeUp), .system(.missionControl))
        XCTAssertTrue(mapping.isEnabled(.fourFingerPinch))
        XCTAssertTrue(mapping.isEnabled(.fourFingerSpread))
        XCTAssertFalse(mapping.isEnabled(.threeFingerDrag), "three-finger drag ships off by default")
        XCTAssertFalse(mapping.isEnabled(.twoFingerRotate), "rotation needs an unverified private field")
        XCTAssertFalse(mapping.isEnabled(.twoFingerSmartZoom))
        XCTAssertFalse(mapping.isEnabled(.twoFingerRightEdgeSwipe))
        XCTAssertFalse(mapping.isEnabled(.fourFingerTap))
        XCTAssertFalse(mapping.isEnabled(.threeFingerTap))
    }

    func testEnablingThreeFingerDragDisablesThreeFingerSwipe() {
        let mapping = TrackpadGestureMapping.macBookReference.withEnabled(true, for: .threeFingerDrag)
        XCTAssertTrue(mapping.isEnabled(.threeFingerDrag))
        XCTAssertFalse(mapping.isEnabled(.threeFingerSwipeHorizontal))
        XCTAssertTrue(mapping.conflicts.isEmpty)
    }

    func testEnablingThreeFingerSwipeDisablesThreeFingerDrag() {
        let mapping = TrackpadGestureMapping.macBookReference
            .withEnabled(true, for: .threeFingerDrag)
            .withEnabled(true, for: .threeFingerSwipeHorizontal)
        XCTAssertTrue(mapping.isEnabled(.threeFingerSwipeHorizontal))
        XCTAssertFalse(mapping.isEnabled(.threeFingerDrag))
        XCTAssertTrue(mapping.conflicts.isEmpty)
    }

    func testConflictDetectionReportsEnabledExclusivePair() {
        var rules = TrackpadGestureMapping.macBookReference.rules
        let dragIndex = rules.firstIndex { $0.gesture == .threeFingerDrag }!
        rules[dragIndex] = TrackpadGestureRule(gesture: .threeFingerDrag, enabled: true, binding: .drag)
        let conflicting = TrackpadGestureMapping(rules: rules)
        XCTAssertEqual(conflicting.conflicts.count, 1)
        // The pair is reported once; which side is named first follows rule order.
        let pair = conflicting.conflicts.first.map { Set([$0.gesture, $0.other]) }
        XCTAssertEqual(pair, Set([.threeFingerDrag, .threeFingerSwipeHorizontal]))
    }

    func testEnabledGesturesAreGroupedByContactCount() {
        let mapping = TrackpadGestureMapping.macBookReference
        XCTAssertEqual(mapping.enabledGestures(forContactCount: 1), [
            .singleFingerMove, .singleTap, .doubleTap, .tripleTap, .tapDrag,
        ])
        XCTAssertEqual(mapping.enabledGestures(forContactCount: 3), [
            .threeFingerSwipeUp, .threeFingerSwipeDown, .threeFingerSwipeHorizontal,
        ])
        XCTAssertEqual(mapping.enabledGestures(forContactCount: 4), [
            .fourFingerSwipeHorizontal, .fourFingerSwipeUp, .fourFingerPinch, .fourFingerSpread,
        ])
    }

    func testBindingCanBeReplacedWithoutChangingEnablement() {
        let mapping = TrackpadGestureMapping.macBookReference
            .withBinding(.system(.showDesktop), for: .threeFingerSwipeDown)
        XCTAssertEqual(mapping.binding(for: .threeFingerSwipeDown), .system(.showDesktop))
        XCTAssertTrue(mapping.isEnabled(.threeFingerSwipeDown))
    }

    func testEngineKeepsFramesInLockstepWithItsReportStream() {
        var engine = TrackpadGestureEngine()
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = 0x03
        bytes[2] = 0x10
        bytes[3] = 0x00
        bytes[4] = 0x00
        bytes[5] = 0x2A
        bytes[6] = 0x00
        bytes[7] = 1
        let report = bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
        _ = engine.process(report: report, timestamp: 0)
        XCTAssertEqual(engine.frames.tickIndex, 1)
        XCTAssertEqual(engine.frames.currentSamples.count, 1)

        var second = bytes
        second[1] = 0x13
        second[5] = 0x2B
        let next = second.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
        _ = engine.process(report: next, timestamp: 0.01)
        XCTAssertEqual(engine.frames.tickIndex, 2)
        XCTAssertEqual(engine.frames.currentSamples.count, 1)
        XCTAssertEqual(engine.frames.currentTick?.contactCount, 1)
    }

    func testEngineResetDropsFrameAccountingButKeepsConfiguration() {
        var engine = TrackpadGestureEngine(
            thresholds: TrackpadThresholds(swipeDistance: 150),
            mapping: .macBookReference
        )
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = 0x03
        bytes[2] = 0x10
        bytes[3] = 0x00
        bytes[4] = 0x00
        bytes[5] = 0x11
        bytes[6] = 0x00
        bytes[7] = 1
        let report = bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
        _ = engine.process(report: report, timestamp: 0)
        engine.reset()
        XCTAssertEqual(engine.frames.tickIndex, 0)
        XCTAssertNil(engine.frames.currentTick)
        XCTAssertEqual(engine.gestureThresholds.swipeDistance, 150)
        XCTAssertEqual(engine.gestureMapping, .macBookReference)
    }

    func testThresholdUpdateTakesEffectWithoutRecreatingEngine() {
        var engine = TrackpadGestureEngine()
        engine.updateThresholds(TrackpadThresholds(swipeDistance: 120))
        XCTAssertEqual(engine.gestureThresholds.swipeDistance, 120)
    }

    /// The thresholds are the digits the engine shipped with. Pinning them here
    /// means a later "tuning" change has to update this test on purpose.
    func testThresholdDefaultsMatchShippedEngineLiterals() {
        let thresholds = TrackpadThresholds.currentBehavior
        XCTAssertEqual(thresholds.contactStaleness, 0.08)
        XCTAssertEqual(thresholds.doubleTapInterval, 0.32)
        XCTAssertEqual(thresholds.doubleTapDistance, 80)
        XCTAssertEqual(thresholds.tapMaximumDuration, 0.25)
        XCTAssertEqual(thresholds.tapMaximumTravel, 35)
        XCTAssertEqual(thresholds.pinchDistanceChange, 30)
        XCTAssertEqual(thresholds.scrollTravel, 12)
        XCTAssertEqual(thresholds.swipeDistance, 200)
        XCTAssertEqual(thresholds.magnificationEpsilon, 0.0001)
        XCTAssertEqual(thresholds.rightClickZoneRatio, 0.72)
    }
}
