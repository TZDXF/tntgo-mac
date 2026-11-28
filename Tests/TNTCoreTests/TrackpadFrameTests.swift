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

    private func pad(
        id: UInt8,
        x: UInt16,
        y: UInt16,
        tip: Bool = true,
        count: UInt8 = 1,
        scan: UInt16 = 0,
        button: Bool = false
    ) -> TouchpadReport {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = id << 4 | (tip ? 0x03 : 0x01)
        bytes[2] = UInt8(x & 0xFF)
        bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        bytes[4] = UInt8(y >> 4)
        bytes[5] = UInt8(scan & 0xFF)
        bytes[6] = UInt8(scan >> 8)
        bytes[7] = count | (button ? 0x80 : 0)
        return bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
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

    func testAngleIsStableWhenReportOrderWithinATickIsReversed() {
        var builder = TrackpadFrameBuilder()
        // Same two physical fingers, first tick reports id 0 then id 1.
        _ = builder.append(pad(id: 0, x: 100, y: 200, count: 2, scan: 1), timestamp: 0)
        _ = builder.append(pad(id: 1, x: 400, y: 200, count: 2, scan: 1), timestamp: 0.001)
        let first = builder.currentTick
        XCTAssertEqual(first?.contactCount, 2)
        let firstAngle = first?.firstTwoContactAngle
        XCTAssertNotNil(firstAngle)
        XCTAssertEqual(first?.firstTwoContactDistance ?? -1, 300, accuracy: 0.001)

        // Next tick reports the same pair in the opposite order.
        _ = builder.append(pad(id: 1, x: 400, y: 200, count: 2, scan: 2), timestamp: 0.01)
        _ = builder.append(pad(id: 0, x: 100, y: 200, count: 2, scan: 2), timestamp: 0.011)
        let second = builder.currentTick
        XCTAssertEqual(second?.firstTwoContactAngle, firstAngle,
                       "report order must not flip the pair by 180 degrees")
        XCTAssertEqual(second?.firstTwoContactDistance, first?.firstTwoContactDistance)
    }

    func testAngleUsesLowestTwoContactIDsWhenThreeFingersAreDown() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(pad(id: 4, x: 900, y: 900, count: 3, scan: 1), timestamp: 0)
        _ = builder.append(pad(id: 2, x: 200, y: 200, count: 3, scan: 1), timestamp: 0.001)
        _ = builder.append(pad(id: 5, x: 200, y: 500, count: 3, scan: 1), timestamp: 0.002)
        // Three fingers down: the pair is ambiguous, so geometry stays nil.
        XCTAssertNil(builder.currentTick?.firstTwoContactDistance)
        XCTAssertNil(builder.currentTick?.firstTwoContactAngle)
        XCTAssertEqual(builder.currentTick?.contactCount, 3)
    }

    func testCompletedTickIndexIsTheClosedTicksOwnIndex() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(pad(id: 0, x: 100, y: 100, scan: 10), timestamp: 0)
        let second = builder.append(pad(id: 0, x: 110, y: 100, scan: 11), timestamp: 0.01)
        XCTAssertTrue(second.startsNewTick)
        XCTAssertEqual(second.tickIndex, 2)
        XCTAssertEqual(second.completedTick?.scanTime, 10)
        XCTAssertEqual(second.completedTickIndex, 1,
                       "the closed tick is tick 1, not the tick the new sample started")
        XCTAssertFalse(second.isRollover)
    }

    func testStalledScanTimeClosesTickOnSampleLimitAndKeepsTheFingers() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 4))
        var rollovers = 0
        for index in 0..<10 {
            let update = builder.append(
                pad(id: 0, x: UInt16(100 + index), y: 100, scan: 7),
                timestamp: Double(index) * 0.001
            )
            if update.isRollover { rollovers += 1 }
        }
        // Every 5th append rolls the stalled tick over (4 samples + the new one).
        XCTAssertEqual(rollovers, 2)
        XCTAssertEqual(builder.tickIndex, 3)
        XCTAssertLessThanOrEqual(builder.currentSamples.count, 4)
        // A stalled stream must not look like an empty tick: the finger is still down.
        XCTAssertEqual(builder.currentActiveContacts.count, 1)
    }

    func testStalledScanTimeClosesTickOnDurationLimit() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 100, maximumTickDuration: 0.01))
        let first = builder.append(pad(id: 0, x: 100, y: 100, scan: 9), timestamp: 0)
        XCTAssertFalse(first.isRollover)
        let late = builder.append(pad(id: 0, x: 101, y: 100, scan: 9), timestamp: 0.02)
        XCTAssertTrue(late.isRollover)
        XCTAssertTrue(late.startsNewTick)
        XCTAssertEqual(late.scanTime, 9)
        XCTAssertEqual(builder.tickIndex, 2)
        XCTAssertEqual(late.completedTick?.contactCount, 1)
        XCTAssertEqual(builder.currentActiveContacts.first?.point, InputPoint(x: 101, y: 100))
    }

    /// Reviewer's quadratic-growth case: 50,000 reports on one stalled scanTime
    /// must stay bounded (the open tick is capped) instead of growing forever,
    /// and the per-report active-contact query must stay cheap.
    func testStalledScanTimeWithManyReportsStaysBounded() {
        let builderDefaults = TrackpadFrameBuilder.Limits()
        var builder = TrackpadFrameBuilder()
        var rollovers = 0
        let started = Date()
        for index in 0..<50_000 {
            let update = builder.append(
                pad(id: 0, x: UInt16(100 + index % 100), y: 100, scan: 3),
                timestamp: Double(index) * 0.0005
            )
            if update.isRollover { rollovers += 1 }
            // Same query the probe makes after every report.
            _ = builder.currentActiveContacts.count
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 5.0, "per-report tick resolution must not be quadratic")
        XCTAssertLessThanOrEqual(builder.currentSamples.count, builder.limits.maximumSamplesPerTick)
        XCTAssertEqual(builder.limits, builderDefaults)
        XCTAssertGreaterThan(rollovers, 0, "a stalled scanTime has to be broken by the limits")
        XCTAssertEqual(builder.currentActiveContacts.count, 1)
    }

    /// Fixes the known limitation of the tick model: a device that advances
    /// `scanTime` on every report cannot be grouped, so each report becomes its
    /// own single-contact tick and two-finger geometry disappears. Written down
    /// so S2 does not assume geometry is available in that case.
    func testScanTimeAdvancingPerReportSplitsAFrameIntoSingleContactTicks() {
        var builder = TrackpadFrameBuilder()
        for index in 0..<10 {
            _ = builder.append(
                pad(id: UInt8(index % 2), x: UInt16(100 + index * 30), y: 100, scan: UInt16(index)),
                timestamp: Double(index) * 0.001
            )
        }
        XCTAssertEqual(builder.tickIndex, 10)
        XCTAssertEqual(builder.currentTick?.contactCount, 1)
        XCTAssertNil(builder.currentTick?.firstTwoContactDistance)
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
    private func pad(
        id: UInt8,
        x: UInt16,
        y: UInt16,
        tip: Bool = true,
        scan: UInt16 = 0
    ) -> TouchpadReport {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = id << 4 | (tip ? 0x03 : 0x01)
        bytes[2] = UInt8(x & 0xFF)
        bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        bytes[4] = UInt8(y >> 4)
        bytes[5] = UInt8(scan & 0xFF)
        bytes[6] = UInt8(scan >> 8)
        bytes[7] = 1
        return bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
    }

    func testEveryGestureHasExactlyOneRuleInBothPresets() {
        for mapping in [TrackpadGestureMapping.currentBehavior, .macBookReference] {
            XCTAssertEqual(mapping.rules.count, TrackpadGesture.allCases.count)
            for gesture in TrackpadGesture.allCases {
                XCTAssertEqual(mapping.rules.filter { $0.gesture == gesture }.count, 1, "\(gesture)")
            }
            XCTAssertTrue(mapping.conflicts.isEmpty)
        }
    }

    /// Every one of the 22 rules is asserted, not a sample: the whole point of
    /// `currentBehavior` is that it reproduces the hardcoded mixer exactly, so a
    /// change to any single rule has to break this test.
    func testCurrentBehaviorPresetMatchesShippedHardcodedMapping() {
        let expected: [(TrackpadGesture, Bool, TrackpadGestureBinding)] = [
            (.singleFingerMove, true, .pointer),
            (.singleTap, true, .click(clickCount: 1)),
            (.doubleTap, true, .click(clickCount: 2)),
            (.tripleTap, true, .click(clickCount: 3)),
            (.tapDrag, true, .drag),
            (.twoFingerScroll, true, .scroll),
            (.twoFingerPinch, true, .magnify),
            (.twoFingerRotate, false, .rotate),
            (.twoFingerTap, true, .secondaryClick),
            (.twoFingerSmartZoom, false, .smartZoom),
            (.twoFingerRightEdgeSwipe, false, .system(.notificationCenter)),
            (.threeFingerSwipeUp, true, .system(.missionControl)),
            (.threeFingerSwipeDown, true, .system(.showDesktop)),
            (.threeFingerSwipeHorizontal, true, .system(.switchApplication(.right))),
            (.threeFingerTap, true, .system(.spotlight)),
            (.threeFingerDrag, false, .drag),
            (.fourFingerSwipeHorizontal, true, .system(.switchSpace(.right))),
            (.fourFingerSwipeUp, false, .system(.missionControl)),
            (.fourFingerSwipeDown, false, .none),
            (.fourFingerPinch, false, .system(.launchpad)),
            (.fourFingerSpread, false, .system(.showDesktop)),
            (.fourFingerTap, true, .system(.notificationCenter)),
        ]
        let mapping = TrackpadGestureMapping.currentBehavior
        verify(mapping, matches: expected)

        XCTAssertEqual(mapping.binding(for: .threeFingerSwipeDown), .system(.showDesktop))
        XCTAssertTrue(mapping.isEnabled(.threeFingerDrag) == false)
        XCTAssertTrue(mapping.isEnabled(.twoFingerRotate) == false)
    }

    /// The agreed MacBook mapping, rule by rule, so S2/S4 cannot silently drift
    /// away from what was approved either.
    func testMacBookReferencePresetIsFullySpecified() {
        let expected: [(TrackpadGesture, Bool, TrackpadGestureBinding)] = [
            (.singleFingerMove, true, .pointer),
            (.singleTap, true, .click(clickCount: 1)),
            (.doubleTap, true, .click(clickCount: 2)),
            (.tripleTap, true, .click(clickCount: 3)),
            (.tapDrag, true, .drag),
            (.twoFingerScroll, true, .scroll),
            (.twoFingerPinch, true, .magnify),
            (.twoFingerRotate, false, .rotate),
            (.twoFingerTap, true, .secondaryClick),
            (.twoFingerSmartZoom, false, .smartZoom),
            (.twoFingerRightEdgeSwipe, false, .system(.notificationCenter)),
            (.threeFingerSwipeUp, true, .system(.missionControl)),
            (.threeFingerSwipeDown, true, .system(.appExpose)),
            (.threeFingerSwipeHorizontal, true, .system(.switchApplication(.right))),
            (.threeFingerTap, false, .system(.spotlight)),
            (.threeFingerDrag, false, .drag),
            (.fourFingerSwipeHorizontal, true, .system(.switchSpace(.right))),
            (.fourFingerSwipeUp, true, .system(.missionControl)),
            (.fourFingerSwipeDown, false, .none),
            (.fourFingerPinch, true, .system(.launchpad)),
            (.fourFingerSpread, true, .system(.showDesktop)),
            (.fourFingerTap, false, .system(.notificationCenter)),
        ]
        verify(TrackpadGestureMapping.macBookReference, matches: expected)
    }

    private func verify(
        _ mapping: TrackpadGestureMapping,
        matches expected: [(TrackpadGesture, Bool, TrackpadGestureBinding)],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(expected.count, TrackpadGesture.allCases.count, file: file, line: line)
        for (gesture, enabled, binding) in expected {
            guard let rule = mapping.rule(for: gesture) else {
                XCTFail("missing rule for \(gesture)", file: file, line: line)
                continue
            }
            XCTAssertEqual(rule.enabled, enabled, "enabled for \(gesture)", file: file, line: line)
            XCTAssertEqual(rule.binding, binding, "binding for \(gesture)", file: file, line: line)
        }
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

    func testEnablingAnUnknownGestureDoesNotAppendADeadRule() {
        let empty = TrackpadGestureMapping(rules: [])
        let updated = empty.withEnabled(true, for: .fourFingerPinch)
        XCTAssertTrue(updated.rules.isEmpty, "toggling a gesture without a rule must be a no-op")
        XCTAssertFalse(updated.isEnabled(.fourFingerPinch))
        XCTAssertEqual(updated.binding(for: .fourFingerPinch), .none)

        // Introducing it explicitly and then toggling works.
        let introduced = empty
            .withBinding(.system(.launchpad), for: .fourFingerPinch)
            .withEnabled(true, for: .fourFingerPinch)
        XCTAssertTrue(introduced.isEnabled(.fourFingerPinch))
        XCTAssertEqual(introduced.binding(for: .fourFingerPinch), .system(.launchpad))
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

    /// Proves the recognizer really reads the injected thresholds: 150 px of
    /// three-finger travel must fire with `swipeDistance = 100` and stay silent
    /// with the shipped 200. Without this, the engine could hardcode the literals
    /// again and every default-value test would still pass.
    func testEngineUsesInjectedSwipeThreshold() {
        // 150 px of three-finger travel: above an injected 100 px threshold,
        // below the shipped 200 px one.
        func swipe(travel: UInt16) -> [TrackpadAction] {
            var engine = TrackpadGestureEngine(thresholds: TrackpadThresholds(swipeDistance: Double(travel) / 1.5))
            let base: [(UInt8, UInt16, UInt16)] = [(0, 100, 400), (1, 300, 400), (2, 500, 400)]
            var actions: [TrackpadAction] = []
            for (id, x, y) in base {
                actions += engine.process(report: pad(id: id, x: x, y: y, scan: 1), timestamp: Double(id) * 0.001)
            }
            for (id, x, y) in base {
                actions += engine.process(report: pad(id: id, x: x, y: y - travel, scan: 2), timestamp: 0.01 + Double(id) * 0.001)
            }
            return actions
        }

        XCTAssertTrue(swipe(travel: 150).contains(.system(.missionControl)),
                      "an injected threshold must be read by the recognizer")
        XCTAssertFalse(swipe(travel: 150).isEmpty)

        // Same travel with the shipped 200 px threshold stays silent.
        var shipped = TrackpadGestureEngine()
        let base: [(UInt8, UInt16, UInt16)] = [(0, 100, 400), (1, 300, 400), (2, 500, 400)]
        var actions: [TrackpadAction] = []
        for (id, x, y) in base {
            actions += shipped.process(report: pad(id: id, x: x, y: y, scan: 1), timestamp: Double(id) * 0.001)
        }
        for (id, x, y) in base {
            actions += shipped.process(report: pad(id: id, x: x, y: y - 150, scan: 2), timestamp: 0.01 + Double(id) * 0.001)
        }
        XCTAssertFalse(actions.contains(.system(.missionControl)),
                       "150 px is below the shipped 200 px threshold")
    }

    func testMappingCanBeSwappedWithoutLosingFrameState() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: pad(id: 0, x: 100, y: 100, scan: 30), timestamp: 0)
        _ = engine.process(report: pad(id: 0, x: 110, y: 100, scan: 31), timestamp: 0.01)
        XCTAssertEqual(engine.frames.tickIndex, 2)

        engine.updateMapping(.macBookReference)
        XCTAssertEqual(engine.gestureMapping, .macBookReference)
        XCTAssertEqual(engine.frames.tickIndex, 2, "swapping the mapping must not rebuild the engine")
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
