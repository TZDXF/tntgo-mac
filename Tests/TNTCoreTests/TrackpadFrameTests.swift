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

        // An open tick exposes neither completeness nor two-contact geometry:
        // more fingers of this same frame may still arrive.
        XCTAssertEqual(builder.currentTick?.centroid, InputPoint(x: 250, y: 200))
        XCTAssertNil(builder.currentTick?.firstTwoContactDistance)
        XCTAssertEqual(builder.currentTick?.isComplete, false)

        let tick = builder.diagnosticCaptureEndSnapshot()
        XCTAssertEqual(tick?.centroid, InputPoint(x: 250, y: 200))
        XCTAssertEqual(tick?.firstTwoContactDistance, 300)
        XCTAssertEqual(tick?.firstTwoContactAngle, 0)

        _ = builder.append(sample(id: 2, x: 250, y: 500, count: 3, scan: 900).report, timestamp: 0.002)
        XCTAssertNil(builder.currentTick?.firstTwoContactDistance)
        XCTAssertNil(builder.currentTick?.firstTwoContactAngle)
        XCTAssertEqual(builder.currentTick?.contactCount, 3)
        XCTAssertEqual(builder.diagnosticCaptureEndSnapshot()?.contactCount, 3)
        XCTAssertNil(builder.diagnosticCaptureEndSnapshot()?.firstTwoContactDistance)
    }

    func testAngleTracksRotationAcrossTicks() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(sample(id: 0, x: 100, y: 100, count: 2, scan: 1).report, timestamp: 0)
        _ = builder.append(sample(id: 1, x: 100, y: 300, count: 2, scan: 1).report, timestamp: 0.001)

        // Closing the tick is what publishes its geometry.
        let closedFirst = builder.append(sample(id: 0, x: 200, y: 200, count: 2, scan: 2).report, timestamp: 0.01)
        let before = closedFirst.completedTick?.firstTwoContactAngle
        XCTAssertNotNil(before)

        _ = builder.append(sample(id: 1, x: 100, y: 100, count: 2, scan: 2).report, timestamp: 0.011)
        let closedSecond = builder.append(sample(id: 0, x: 200, y: 200, count: 2, scan: 3).report, timestamp: 0.02)
        XCTAssertEqual(closedSecond.completedTick?.scanTime, 2)
        let after = closedSecond.completedTick?.firstTwoContactAngle
        XCTAssertNotNil(after)
        XCTAssertNotEqual(before, after)
    }

    func testAngleIsStableWhenReportOrderWithinATickIsReversed() {
        var builder = TrackpadFrameBuilder()
        // Same two physical fingers, first tick reports id 0 then id 1.
        _ = builder.append(pad(id: 0, x: 100, y: 200, count: 2, scan: 1), timestamp: 0)
        _ = builder.append(pad(id: 1, x: 400, y: 200, count: 2, scan: 1), timestamp: 0.001)
        // Closing the tick publishes its geometry.
        let closedFirst = builder.append(pad(id: 0, x: 100, y: 200, count: 2, scan: 2), timestamp: 0.01)
        let first = closedFirst.completedTick
        XCTAssertEqual(first?.contactCount, 2)
        let firstAngle = first?.firstTwoContactAngle
        XCTAssertNotNil(firstAngle)
        XCTAssertEqual(first?.firstTwoContactDistance ?? -1, 300, accuracy: 0.001)

        // Next tick reports the same pair in the opposite order.
        _ = builder.append(pad(id: 1, x: 400, y: 200, count: 2, scan: 2), timestamp: 0.011)
        let closedSecond = builder.append(pad(id: 1, x: 400, y: 200, count: 2, scan: 3), timestamp: 0.02)
        let second = closedSecond.completedTick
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

    /// The rollover carries the fingers that are still down into the new tick.
    /// Without that carry a stalled stream looks like every finger lifting and
    /// re-landing mid-gesture, which is exactly the multi-finger loss this
    /// builder must not introduce. Deleting the carry has to break this test.
    func testRolloverCarriesTheThreeFingersAndTheirGeometry() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 3))
        _ = builder.append(pad(id: 0, x: 100, y: 200, count: 3, scan: 40), timestamp: 0)
        _ = builder.append(pad(id: 1, x: 400, y: 200, count: 3, scan: 40), timestamp: 0.001)
        let third = builder.append(pad(id: 2, x: 700, y: 200, count: 3, scan: 40), timestamp: 0.002)
        XCTAssertEqual(third.tickIndex, 1)
        XCTAssertEqual(builder.currentActiveContacts.count, 3)

        // Fourth report exceeds maximumSamplesPerTick = 3: the tick rolls over.
        let rollover = builder.append(pad(id: 0, x: 110, y: 200, count: 3, scan: 40), timestamp: 0.003)
        XCTAssertTrue(rollover.isRollover)
        XCTAssertEqual(rollover.tickIndex, 2)
        XCTAssertEqual(rollover.completedTick?.contactCount, 3)
        XCTAssertEqual(rollover.completedTick?.isPartial, true,
                       "a limit-closed tick cannot be trusted as complete")

        // All three fingers survive into the new tick, with the fresh coordinate.
        XCTAssertEqual(builder.currentActiveContacts.count, 3)
        XCTAssertEqual(Set(builder.currentActiveContacts.map(\.contactID)), [0, 1, 2])
        XCTAssertEqual(builder.currentActiveContacts.first?.point, InputPoint(x: 110, y: 200))
        XCTAssertEqual(builder.currentTick?.contactCount, 3)
        // +1 for the carried copy of the three fingers, +1 for the new report.
        XCTAssertEqual(builder.currentSamples.count, 4)
    }

    func testRolloverCarriesTheTwoFingerPairAndItsSpan() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 2))
        _ = builder.append(pad(id: 0, x: 100, y: 100, count: 2, scan: 11), timestamp: 0)
        _ = builder.append(pad(id: 1, x: 400, y: 100, count: 2, scan: 11), timestamp: 0.001)
        XCTAssertEqual(builder.diagnosticCaptureEndSnapshot()?.firstTwoContactDistance, 300)

        let rollover = builder.append(pad(id: 0, x: 130, y: 100, count: 2, scan: 11), timestamp: 0.002)
        XCTAssertTrue(rollover.isRollover)
        XCTAssertEqual(builder.currentActiveContacts.count, 2)
        // The open successor tick still withholds geometry from consumers ...
        XCTAssertNil(builder.currentTick?.firstTwoContactDistance)
        XCTAssertEqual(builder.currentTick?.isComplete, false)
        // ... but the carried pair really is there, as the end-of-capture view shows.
        XCTAssertEqual(builder.diagnosticCaptureEndSnapshot()?.firstTwoContactDistance, 270,
                       "the carried pair must keep its geometry across the rollover")
        XCTAssertEqual(builder.diagnosticCaptureEndSnapshot()?.isComplete, true)
    }

    /// Carried samples belong to two ticks at once; the contract is documented,
    /// so pin it rather than let S2 discover the double count.
    func testRolloverSamplesAreSharedBetweenTheClosedAndTheOpenTick() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 2))
        _ = builder.append(pad(id: 0, x: 100, y: 100, count: 2, scan: 5), timestamp: 0)
        _ = builder.append(pad(id: 1, x: 200, y: 100, count: 2, scan: 5), timestamp: 0.001)
        let rollover = builder.append(pad(id: 0, x: 120, y: 100, count: 2, scan: 5), timestamp: 0.002)

        let closed = rollover.completedTick
        let overlapping = Set(closed?.samples.map(\.contactID) ?? [])
            .intersection(builder.currentSamples.map(\.contactID))
        XCTAssertEqual(overlapping, [0, 1], "carried contacts appear in both ticks by design")
        // Resolved contact sets stay distinct: the open tick holds the new point.
        XCTAssertEqual(builder.currentActiveContacts.first?.point, InputPoint(x: 120, y: 100))
    }

    /// Pins the two `Limits` defaults as literals: the sample cap and the
    /// duration cap decide when a tick is split, so a silent change of either
    /// must turn this red. (Comparing `Limits()` against `Limits()` proves
    /// nothing.)
    func testLimitsDefaultsArePinnedLiterals() {
        let limits = TrackpadFrameBuilder.Limits()
        XCTAssertEqual(limits.maximumSamplesPerTick, 64)
        XCTAssertEqual(limits.maximumTickDuration, 0.05)
    }

    func testPeakContactCountIgnoresAnEmptySlotOverwritingFingerZero() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(pad(id: 0, x: 100, y: 100, count: 1, scan: 60), timestamp: 0)
        _ = builder.append(pad(id: 1, x: 400, y: 100, count: 2, scan: 60), timestamp: 0.001)
        _ = builder.append(pad(id: 2, x: 700, y: 100, count: 3, scan: 60), timestamp: 0.002)
        // The device closes the frame with an empty slot that overwrites id 0.
        _ = builder.append(pad(id: 0, x: 0, y: 0, tip: false, count: 0, scan: 60), timestamp: 0.003)

        let tick = builder.currentTick
        XCTAssertEqual(tick?.contactCount, 2, "the resolved set loses finger 0 to the empty slot")
        XCTAssertEqual(tick?.peakContactCount, 3, "the report-level count still saw three fingers")
    }

    /// Reviewer's problem A: a slow per-contact cadence (here 16.7 ms between
    /// reports of the same frame) makes the duration cap split a normal
    /// four-finger frame. The closed tick then holds only some fingers yet still
    /// exposes two-finger geometry, so the truncation has to be visible on the
    /// tick itself — `isPartial` is that signal, and S2 must gate on it.
    func testSlowCadenceMarksTheTruncatedTickAsPartial() {
        var builder = TrackpadFrameBuilder()
        // Three fingers of one frame arrive 25 ms and 60 ms after the first:
        // the last one lands past `maximumTickDuration` (50 ms), so the frame is
        // split even though the device was sending one normal three-finger frame.
        let arrivals: [TimeInterval] = [0, 0.025, 0.060]
        var partials = 0
        var sawTwoFingerGeometryOnAPartialTick = false
        for (index, time) in arrivals.enumerated() {
            let update = builder.append(
                pad(id: UInt8(index), x: UInt16(100 + index * 300), y: 200, count: 3, scan: 77),
                timestamp: time
            )
            if let closed = update.completedTick, closed.isPartial {
                partials += 1
                if closed.firstTwoContactDistance != nil { sawTwoFingerGeometryOnAPartialTick = true }
            }
        }
        XCTAssertEqual(partials, 1, "the duration cap has to fire on this slow-cadence frame")
        XCTAssertTrue(sawTwoFingerGeometryOnAPartialTick,
                      "a partial tick holding two of three fingers still exposes geometry — this is exactly why the flag exists")
        // The fingers are carried, so no finger is lost across the split.
        XCTAssertEqual(builder.currentActiveContacts.count, 3)
        // The successor tick is still open: it carries all three fingers but a
        // recognizer must not read geometry from it until it closes.
        XCTAssertEqual(builder.currentTick?.isComplete, false)
        XCTAssertEqual(builder.currentTick?.isPartial, false)
        XCTAssertEqual(builder.diagnosticCaptureEndSnapshot()?.isComplete, true)
    }

    /// The probe's per-report counter must agree with the tick-level
    /// `peakContactCount`; it is the number S0 reports as "how many fingers can
    /// land at once", so a divergence would corrupt the S0 answer.
    func testCurrentPeakContactCountMatchesTickPeakAcrossAnEmptySlot() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(pad(id: 0, x: 100, y: 100, scan: 21), timestamp: 0)
        XCTAssertEqual(builder.currentPeakContactCount, 1)
        _ = builder.append(pad(id: 1, x: 400, y: 100, scan: 21), timestamp: 0.001)
        _ = builder.append(pad(id: 2, x: 700, y: 100, scan: 21), timestamp: 0.002)
        XCTAssertEqual(builder.currentPeakContactCount, 3)
        // Empty slot overwriting a real finger 0: resolved set shrinks, peak does not.
        _ = builder.append(pad(id: 0, x: 0, y: 0, tip: false, scan: 21), timestamp: 0.003)
        XCTAssertEqual(builder.currentActiveContacts.count, 2)
        XCTAssertEqual(builder.currentPeakContactCount, 3)
        XCTAssertEqual(builder.currentPeakContactCount, builder.currentTick?.peakContactCount)
    }

    // MARK: - S2 gate: what a recognizer outside the module can and cannot see

    /// The reviewer's visibility test, reproduced through public API only: a
    /// consumer that drives the **engine** must see closed partial ticks, and
    /// must never get two-contact geometry out of an open, half-reported frame.
    func testEngineExposesClosedPartialTicksAndNoGeometryFromAnOpenTick() {
        var engine = TrackpadGestureEngine()
        // Three fingers of one frame at 0 / 25 / 60 ms: the third lands past the
        // 50 ms duration cap, so the frame is split and the first tick is partial.
        _ = engine.process(report: pad(id: 0, x: 100, y: 200, count: 3, scan: 77), timestamp: 0)
        XCTAssertNil(engine.lastCompletedTick, "nothing closed yet")
        XCTAssertNil(engine.frames.currentTick?.firstTwoContactDistance,
                     "an open tick must not expose two-contact geometry")

        _ = engine.process(report: pad(id: 1, x: 400, y: 200, count: 3, scan: 77), timestamp: 0.025)
        // Two fingers of the same frame are down, but the tick is still open.
        XCTAssertEqual(engine.frames.currentTick?.contactCount, 2)
        XCTAssertNil(engine.frames.currentTick?.firstTwoContactDistance)
        XCTAssertEqual(engine.frames.currentTick?.isComplete, false)
        XCTAssertNil(engine.lastCompletedTick)

        // The third finger arrives late: the frame is truncated and the closed
        // tick is marked partial, which a consumer can now actually read.
        _ = engine.process(report: pad(id: 2, x: 700, y: 200, count: 3, scan: 77), timestamp: 0.060)
        let closed = engine.lastCompletedTick
        XCTAssertNotNil(closed, "the engine has to hand out the tick it closed")
        XCTAssertEqual(closed?.isPartial, true)
        XCTAssertEqual(closed?.isComplete, false)
        XCTAssertEqual(closed?.contactCount, 2, "the truncated half only saw two of the three fingers")
        // Even a partial tick exposes geometry — exactly why S2 has to gate.
        XCTAssertNotNil(closed?.firstTwoContactDistance)
        // And so a naive consumer that gated only on "geometry exists" would have
        // been fooled earlier by the open tick if the builder exposed it.
        XCTAssertEqual(engine.lastCompletedTick?.isComplete, false)
    }

    /// A slow-cadence frame split into two ticks must be recognisable as one
    /// physical contact, otherwise S2 would fire the same gesture twice.
    func testSplitFrameTicksShareScanTimeSoS2CanDeduplicate() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: pad(id: 0, x: 100, y: 200, count: 2, scan: 88), timestamp: 0)
        _ = engine.process(report: pad(id: 1, x: 400, y: 200, count: 2, scan: 88), timestamp: 0.03)
        _ = engine.process(report: pad(id: 0, x: 110, y: 200, count: 2, scan: 88), timestamp: 0.07)

        let first = engine.lastCompletedTick
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.isPartial, true)
        XCTAssertEqual(first?.scanTime, 88)

        _ = engine.process(report: pad(id: 1, x: 410, y: 200, count: 2, scan: 89), timestamp: 0.08)
        let second = engine.lastCompletedTick
        XCTAssertNotNil(second)
        XCTAssertEqual(second?.isComplete, true)
        XCTAssertTrue(second?.isContinuationOf(first) ?? false,
                      "both halves of the split frame share one scanTime")
    }

    func testContinuationCheckIsFalseAcrossRealFrames() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(pad(id: 0, x: 100, y: 100, scan: 1), timestamp: 0)
        let firstClose = builder.append(pad(id: 0, x: 110, y: 100, scan: 2), timestamp: 0.01)
        let first = firstClose.completedTick
        let secondClose = builder.append(pad(id: 0, x: 120, y: 100, scan: 3), timestamp: 0.02)
        let second = secondClose.completedTick
        XCTAssertEqual(second?.isContinuationOf(first), false)
        XCTAssertEqual(first?.isContinuationOf(nil), false, "no previous tick means not a continuation")
    }

    // MARK: - Continuation needs time, not just scanTime

    /// A stalled `scanTime` produces a long run of ticks sharing one value.
    /// Comparing only `scanTime` declared nearly all of them a continuation
    /// (reviewer measured 18 of 19), which would suppress rotation for a whole
    /// stall. Only the immediate successor of a truncated tick may be one.
    func testFrozenScanTimeRunHasExactlyOneContinuation() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 1, maximumTickDuration: 1))
        var track: [TrackpadTick] = []
        for index in 0..<19 {
            let update = builder.append(
                pad(id: 0, x: UInt16(100 + index), y: 200, scan: 4242),
                timestamp: Double(index) * 0.002
            )
            if let closed = update.completedTick { track.append(closed) }
        }
        XCTAssertGreaterThanOrEqual(track.count, 2)
        var continuations = 0
        for (previous, current) in zip(track, track.dropFirst()) {
            if current.isContinuationOf(previous) { continuations += 1 }
        }
        XCTAssertEqual(continuations, 1, "only the pair that Limits actually split is a continuation")
    }

    func testSameScanTimeHoursApartIsNotAContinuation() {
        var tickA: TrackpadTick?
        var tickB: TrackpadTick?
        var builder = TrackpadFrameBuilder()
        _ = builder.append(pad(id: 0, x: 100, y: 200, scan: 6), timestamp: 0)
        tickA = builder.append(pad(id: 0, x: 100, y: 200, scan: 7), timestamp: 0.01).completedTick
        // Long later, the device happens to reuse scanTime 6 again.
        _ = builder.append(pad(id: 0, x: 900, y: 900, scan: 6), timestamp: 4000)
        tickB = builder.append(pad(id: 0, x: 900, y: 900, scan: 7), timestamp: 4000.01).completedTick
        XCTAssertEqual(tickB?.scanTime, 6)
        XCTAssertEqual(tickB?.isContinuationOf(tickA), false,
                       "the same scanTime values 4000 s apart are not one contact")
    }

    /// The gap is a parameter, not a constant hidden in the comparison.
    func testContinuationGapIsInjectable() {
        let first = TrackpadTick(
            scanTime: 31, samples: [], isPartial: true,
            index: 1, startedAt: 0, endedAt: 0.1
        )
        let second = TrackpadTick(
            scanTime: 31, samples: [], isPartial: false,
            index: 2, startedAt: 0.3, endedAt: 0.4
        )
        XCTAssertEqual(second.isContinuationOf(first), false, "200 ms exceeds the default 50 ms gap")
        XCTAssertEqual(second.isContinuationOf(first, maximumGap: 0.5), true,
                       "the gap is injectable so callers can widen it")
    }

    /// Only the immediate successor of a truncated tick is a continuation, even
    /// when the scan value and the timing both line up: a tick three indices
    /// later is a different contact that happens to reuse the value.
    func testContinuationRequiresTheImmediateSuccessorIndex() {
        let truncated = TrackpadTick(
            scanTime: 12, samples: [], isPartial: true,
            index: 4, startedAt: 0, endedAt: 0.01
        )
        let successor = TrackpadTick(
            scanTime: 12, samples: [], index: 5, startedAt: 0.02, endedAt: 0.03
        )
        let later = TrackpadTick(
            scanTime: 12, samples: [], index: 7, startedAt: 0.02, endedAt: 0.03
        )
        XCTAssertTrue(successor.isContinuationOf(truncated))
        XCTAssertFalse(later.isContinuationOf(truncated), "index 7 is not the split half")
        XCTAssertFalse(truncated.isContinuationOf(truncated), "a tick is not its own continuation")
    }

    /// The engine's latch is not an event: the event must report one closure and
    /// then clear, or a poller replays the same frame (reviewer saw it 8 times).
    func testClosedTickEventFiresOnlyOnTheReportThatCloses() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: pad(id: 0, x: 100, y: 200, scan: 55), timestamp: 0)
        XCTAssertFalse(engine.closedTickThisReport)

        let closing = engine.process(report: pad(id: 0, x: 110, y: 200, scan: 56), timestamp: 0.01)
        _ = closing
        XCTAssertTrue(engine.closedTickThisReport)
        XCTAssertEqual(engine.lastClosedTickEvent?.scanTime, 55)
        XCTAssertEqual(engine.lastClosedTickEventIndex, 1)

        // Eight more reports on the same scanTime close nothing.
        for index in 0..<8 {
            _ = engine.process(
                report: pad(id: 0, x: UInt16(120 + index), y: 200, scan: 56),
                timestamp: 0.02 + Double(index) * 0.001
            )
            XCTAssertFalse(engine.closedTickThisReport, "report \(index) closed no tick")
            XCTAssertNil(engine.lastClosedTickEvent)
        }
        // The latch still holds the frame that was closed earlier.
        XCTAssertEqual(engine.lastCompletedTick?.scanTime, 55)
    }

    func testClosedTickEventReportsOneClosurePerRealFrame() {
        var engine = TrackpadGestureEngine()
        var closures = 0
        for index in 0..<5 {
            _ = engine.process(
                report: pad(id: 0, x: UInt16(100 + index), y: 200, scan: UInt16(200 + index)),
                timestamp: Double(index) * 0.01
            )
            if engine.closedTickThisReport { closures += 1 }
        }
        // Five frames: the first opens, the last four close their predecessor.
        XCTAssertEqual(closures, 4)
        XCTAssertEqual(engine.lastClosedTickEvent?.scanTime, 203)
    }

    func testResetClearsTheCompletedTickLatchAndTheEvent() {
        var engine = TrackpadGestureEngine()
        _ = engine.process(report: pad(id: 0, x: 100, y: 200, scan: 70), timestamp: 0)
        _ = engine.process(report: pad(id: 0, x: 110, y: 200, scan: 71), timestamp: 0.01)
        XCTAssertNotNil(engine.lastCompletedTick)
        XCTAssertTrue(engine.closedTickThisReport)

        engine.reset()
        XCTAssertNil(engine.lastCompletedTick, "reset has to drop the latched frame")
        XCTAssertNil(engine.lastClosedTickEvent)
        XCTAssertNil(engine.lastClosedTickEventIndex)
        XCTAssertFalse(engine.closedTickThisReport)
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

/// The probe's PAD line is the input contract of the external S0 analyzer
/// (`s0-analyze.py`), so its exact shape is pinned here. The regex below is a
/// copy of the analyzer's; a `true`/`false` regression must break this test.
final class TrackpadTickLineTests: XCTestCase {
    private func pad(id: UInt8, x: UInt16, y: UInt16, count: UInt8, scan: UInt16) -> TouchpadReport {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = id << 4 | 0x03
        bytes[2] = UInt8(x & 0xFF)
        bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        bytes[4] = UInt8(y >> 4)
        bytes[5] = UInt8(scan & 0xFF)
        bytes[6] = UInt8(scan >> 8)
        bytes[7] = count
        return bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
    }

    /// Same frame as `pad`, but with the tip bit under the caller's control.
    private func report(
        id: UInt8,
        x: UInt16,
        y: UInt16,
        tip: Bool,
        count: UInt8,
        scan: UInt16
    ) -> TouchpadReport {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = id << 4 | (tip ? 0x03 : 0x01)
        bytes[2] = UInt8(x & 0xFF)
        bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        bytes[4] = UInt8(y >> 4)
        bytes[5] = UInt8(scan & 0xFF)
        bytes[6] = UInt8(scan >> 8)
        bytes[7] = count
        return bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
    }

    private func tick(scan: UInt16, contacts: [(UInt8, UInt16, UInt16, Bool)]) -> TrackpadTick {
        var builder = TrackpadFrameBuilder()
        for (id, x, y, tip) in contacts {
            var bytes = [UInt8](repeating: 0, count: 8)
            bytes[0] = 2
            bytes[1] = id << 4 | (tip ? 0x03 : 0x01)
            bytes[2] = UInt8(x & 0xFF)
            bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
            bytes[4] = UInt8(y >> 4)
            bytes[5] = UInt8(scan & 0xFF)
            bytes[6] = UInt8(scan >> 8)
            bytes[7] = 1
            let report = bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
            _ = builder.append(report, timestamp: 0)
        }
        return builder.diagnosticCaptureEndSnapshot()!
    }

    /// `contacts` and `ids` must come from the same set; a trailing empty slot
    /// used to make the line read `contacts=4 ids=[1,2,3]`.
    func testContactsAndIDsAgreeEvenWithATrailingEmptySlot() {
        let line = TrackpadProbeLog.tickLine(
            index: 7,
            tick: tick(scan: 55, contacts: [
                (0, 100, 200, true), (1, 400, 200, true), (2, 700, 200, true), (3, 1000, 200, true),
                (0, 0, 0, false),
            ])
        )
        XCTAssertTrue(line.contains("contacts=4 ids=[0, 1, 2, 3]"), line)
        XCTAssertFalse(line.contains("partial=1"))
    }

    /// `firstTwoSpan` must come from the same report-level pair as the geometry.
    /// It used to read the resolved distance, so an empty-slot frame printed
    /// `contacts=2` next to `firstTwoSpan=-` — a contradictory line in a capture
    /// report that the user reads by hand.
    func testSpanOnTheTickLineComesFromTheReportLevelPair() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(pad(id: 0, x: 100, y: 200, count: 2, scan: 70), timestamp: 0)
        _ = builder.append(pad(id: 1, x: 400, y: 200, count: 2, scan: 70), timestamp: 0.001)
        _ = builder.append(report(id: 0, x: 0, y: 0, tip: false, count: 2, scan: 70), timestamp: 0.002)
        let tick = builder.append(pad(id: 0, x: 100, y: 200, count: 2, scan: 71), timestamp: 0.003).completedTick!
        XCTAssertNil(tick.firstTwoContactDistance, "the resolved set lost finger 0")
        let line = TrackpadProbeLog.tickLine(index: 1, tick: tick)
        XCTAssertTrue(line.contains("contacts=2"), line)
        XCTAssertTrue(line.contains("firstTwoSpan=300"), "the report-level span must be printed: \(line)")
        XCTAssertFalse(line.contains("firstTwoSpan=-"), "no contradiction between contacts and span: \(line)")
        XCTAssertFalse(line.contains("sequential=1"))
    }

    /// A serial hand-off has two ids but never two fingers at once, so the line
    /// must say so instead of printing a span that came from nowhere.
    func testTickLineMarksASequentialHandOff() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(pad(id: 1, x: 600, y: 300, count: 2, scan: 80), timestamp: 0)
        _ = builder.append(report(id: 1, x: 600, y: 300, tip: false, count: 2, scan: 80), timestamp: 0.008)
        _ = builder.append(pad(id: 2, x: 900, y: 600, count: 2, scan: 80), timestamp: 0.016)
        _ = builder.append(report(id: 2, x: 900, y: 600, tip: false, count: 2, scan: 80), timestamp: 0.024)
        let tick = builder.diagnosticCaptureEndSnapshot()!
        let line = TrackpadProbeLog.tickLine(index: 2, tick: tick)
        XCTAssertTrue(line.contains("contacts=2"), line)
        XCTAssertTrue(line.contains("firstTwoSpan=-"), line)
        XCTAssertTrue(line.contains("sequential=1"), "the reader must not have to guess: \(line)")
    }

    /// Three or four fingers are a different gesture, not a hand-off: they have
    /// no two-point pair either, so an over-broad `ids.count >= 2` predicate used
    /// to label every multi-finger frame `sequential=1`. Only a **two**-id frame
    /// with no simultaneous pair is a hand-off.
    func testSequentialLabelOnlyAppliesToTwoIDFrames() {
        let three = tick(scan: 90, contacts: [(0, 100, 200, true), (1, 400, 200, true), (2, 700, 200, true)])
        let threeLine = TrackpadProbeLog.tickLine(index: 3, tick: three)
        XCTAssertTrue(threeLine.contains("contacts=3"), threeLine)
        XCTAssertFalse(threeLine.contains("sequential=1"), "three fingers are not a hand-off: \(threeLine)")

        let four = tick(scan: 91, contacts: [
            (0, 100, 200, true), (1, 400, 200, true), (2, 700, 200, true), (3, 1000, 200, true),
        ])
        let fourLine = TrackpadProbeLog.tickLine(index: 4, tick: four)
        XCTAssertFalse(fourLine.contains("sequential=1"), "four fingers are not a hand-off: \(fourLine)")

        // A single finger has no pair either, and is also not a hand-off.
        let single = tick(scan: 92, contacts: [(0, 100, 200, true)])
        XCTAssertFalse(TrackpadProbeLog.tickLine(index: 5, tick: single).contains("sequential=1"))
    }

    func testPartialTickIsMarkedInTheLine() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 2))
        for id in UInt8(0)..<2 {
            _ = builder.append(
                pad(id: id, x: UInt16(100 + Int(id) * 300), y: 200, count: 3, scan: 60),
                timestamp: 0
            )
        }
        let update = builder.append(pad(id: 2, x: 700, y: 200, count: 3, scan: 60), timestamp: 0.001)
        let line = TrackpadProbeLog.tickLine(index: update.completedTickIndex ?? 0, tick: update.completedTick!)
        XCTAssertTrue(line.contains("contacts=2"), line)
        XCTAssertTrue(line.contains("partial=1"), line)
        XCTAssertTrue(line.contains("firstTwoSpan=300"), line)
    }

    func testStallLineCarriesScanValueAndRun() {
        let line = TrackpadProbeLog.stallLine(
            report: tick(scan: 777, contacts: [(0, 100, 100, true)]).samples[0].report,
            run: 32,
            reports: 100
        )
        XCTAssertTrue(line.hasPrefix("PADSTALL scan=777 run=32 reports=100"), line)
    }
}

final class TrackpadStallWatchdogTests: XCTestCase {
    private func pad(id: UInt8, x: UInt16, y: UInt16, scan: UInt16) -> TouchpadReport {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = id << 4 | 0x03
        bytes[2] = UInt8(x & 0xFF)
        bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        bytes[4] = UInt8(y >> 4)
        bytes[5] = UInt8(scan & 0xFF)
        bytes[6] = UInt8(scan >> 8)
        bytes[7] = 1
        return bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
    }

    func testWarningFiresOncePerStalledRun() {
        var watchdog = TrackpadStallWatchdog(warningRun: 3)
        XCTAssertFalse(watchdog.record(scanTime: 7))
        XCTAssertFalse(watchdog.record(scanTime: 7))
        XCTAssertFalse(watchdog.record(scanTime: 7))
        XCTAssertTrue(watchdog.record(scanTime: 7), "third repeat of the same scanTime has to warn")
        XCTAssertEqual(watchdog.currentRun, 3)
        XCTAssertEqual(watchdog.warnings, 1)
        XCTAssertFalse(watchdog.record(scanTime: 7), "the warning fires once per run")
        XCTAssertEqual(watchdog.maximumRun, 4)
        // A fresh scanTime ends the run.
        XCTAssertFalse(watchdog.record(scanTime: 8))
        XCTAssertEqual(watchdog.currentRun, 0)
    }

    func testHealthyCaptureNeverWarns() {
        var watchdog = TrackpadStallWatchdog()
        // A normal frame sends one report per finger with one scanTime each.
        for frame in 0..<200 {
            for _ in 0..<6 { _ = watchdog.record(scanTime: UInt16(frame)) }
        }
        XCTAssertEqual(watchdog.warnings, 0)
        XCTAssertEqual(watchdog.maximumRun, 5)
        XCTAssertEqual(TrackpadStallWatchdog.defaultWarningRun, 32)
    }

    /// The reviewer's blind spot: a frozen `scanTime` stream is split by `Limits`
    /// every ~31 reports at a 1.6 ms report period, so the old
    /// "reports since the last tick started" counter never reached the threshold.
    /// Counting repeats of the same `scanTime` makes the warning fire regardless
    /// of the report period.
    func testFrozenScanTimeWarnsEvenWhenLimitsKeepSplittingTicks() {
        var builder = TrackpadFrameBuilder()
        var watchdog = TrackpadStallWatchdog()
        var warnings = 0
        var rollovers = 0
        // 1.6 ms per report, 400 reports, all with the same frozen scanTime.
        for index in 0..<400 {
            let update = builder.append(
                pad(id: 0, x: UInt16(200 + index % 50), y: 400, scan: 777),
                timestamp: Double(index) * 0.0016
            )
            if update.isRollover { rollovers += 1 }
            if watchdog.record(scanTime: 777) { warnings += 1 }
        }
        XCTAssertGreaterThan(rollovers, 0, "the duration cap keeps rolling this stream over")
        XCTAssertGreaterThan(warnings, 0, "a frozen scanTime must still be reported")
        XCTAssertEqual(watchdog.maximumRun, 399, "the run is not reset by rollovers any more")
    }

    func testRolloverDoesNotResetTheStallRun() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 2))
        var watchdog = TrackpadStallWatchdog(warningRun: 4)
        var update: TrackpadFrameUpdate!
        for index in 0..<5 {
            update = builder.append(pad(id: 0, x: 100, y: 100, scan: 5), timestamp: Double(index) * 0.001)
            _ = update
            _ = watchdog.record(scanTime: 5)
        }
        // Two rollovers happened, and the run still reached 4.
        XCTAssertTrue(builder.tickIndex > 1)
        XCTAssertGreaterThanOrEqual(watchdog.maximumRun, 4)
        XCTAssertEqual(watchdog.warnings, 1)
    }
}

final class TrackpadProbeLogTests: XCTestCase {
    private let analyzerPattern = #"^(\d+\.\d+)\s+page=0x1\s+usage=0x6.*?\bPAD id=(\d+) tip=(\d) confidence=(\d) x=(\d+) y=(\d+) count=(\d+) button=(\d) scan=(\d+)"#

    private func report(id: UInt8, x: UInt16, y: UInt16, tip: Bool, confidence: Bool, count: UInt8, button: Bool, scan: UInt16) -> TouchpadReport {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = id << 4 | (tip ? 0x02 : 0) | (confidence ? 0x01 : 0)
        bytes[2] = UInt8(x & 0xFF)
        bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        bytes[4] = UInt8(y >> 4)
        bytes[5] = UInt8(scan & 0xFF)
        bytes[6] = UInt8(scan >> 8)
        bytes[7] = count | (button ? 0x80 : 0)
        return bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
    }

    func testPadLineUsesSingleDigitFlagsSoTheS0AnalyzerCanParse() throws {
        let touching = report(id: 3, x: 1000, y: 900, tip: true, confidence: true, count: 1, button: false, scan: 1234)
        let line = TrackpadProbeLog.logLine(
            timestamp: "1764400000.123",
            usagePage: 0x1,
            usage: 0x6,
            reportID: 2,
            hex: "02 13 e8 03 84 00 d2 04",
            decoded: TrackpadProbeLog.padLine(touching)
        )
        XCTAssertTrue(line.contains(" PAD id=3 tip=1 confidence=1 "), line)
        XCTAssertFalse(line.contains("tip=true"), "Swift Bool interpolation would break the analyzer")

        let regex = try NSRegularExpression(pattern: analyzerPattern)
        let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
        XCTAssertNotNil(match, "the analyzer regex must match a real probe line: \(line)")

        let lifted = report(id: 0, x: 0, y: 0, tip: false, confidence: false, count: 0, button: true, scan: 9)
        let liftedLine = TrackpadProbeLog.logLine(
            timestamp: "1764400000.200",
            usagePage: 0x1,
            usage: 0x6,
            reportID: 2,
            hex: "02 00 00 00 00 09 00 80",
            decoded: TrackpadProbeLog.padLine(lifted)
        )
        XCTAssertTrue(liftedLine.contains(" tip=0 confidence=0 "), liftedLine)
        XCTAssertTrue(liftedLine.contains(" button=1 "), liftedLine)
        let liftedMatch = regex.firstMatch(in: liftedLine, range: NSRange(liftedLine.startIndex..., in: liftedLine))
        XCTAssertNotNil(liftedMatch)
    }
}

final class TrackpadGestureMappingTests: XCTestCase {
    private func pad(
        id: UInt8,
        x: UInt16,
        y: UInt16,
        tip: Bool = true,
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
        bytes[7] = 1 | (button ? 0x80 : 0)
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

    /// Every one of the rules is asserted, not a sample: the whole point of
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
            (.twoFingerRightEdgeSwipe, false, .system(.notificationCenter)),
            (.twoFingerHorizontalSwipe, false, .none),
            (.smartZoom, false, .none),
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
        XCTAssertTrue(mapping.isEnabled(.smartZoom) == false)
        XCTAssertTrue(mapping.isEnabled(.twoFingerHorizontalSwipe) == false)
    }

    /// The shipped MacBook mapping, rule by rule, so a later change cannot
    /// silently drift away from what was approved either.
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
            (.twoFingerRightEdgeSwipe, true, .system(.notificationCenter)),
            (.twoFingerHorizontalSwipe, true, .system(.switchSpace(.right))),
            (.smartZoom, false, .smartMagnify),
            (.threeFingerSwipeUp, true, .system(.missionControl)),
            (.threeFingerSwipeDown, true, .system(.appExpose)),
            (.threeFingerSwipeHorizontal, true, .system(.switchSpace(.right))),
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
        XCTAssertEqual(mapping.binding(for: .threeFingerSwipeHorizontal), .system(.switchSpace(.right)),
                       "three-finger horizontal switching spaces replaces the Windows-style Cmd+Tab")
        XCTAssertEqual(mapping.binding(for: .fourFingerSpread), .system(.showDesktop))
        XCTAssertEqual(mapping.binding(for: .fourFingerPinch), .system(.launchpad))
        XCTAssertEqual(mapping.binding(for: .fourFingerSwipeUp), .system(.missionControl))
        XCTAssertEqual(mapping.binding(for: .twoFingerHorizontalSwipe), .system(.switchSpace(.right)))
        XCTAssertTrue(mapping.isEnabled(.fourFingerPinch))
        XCTAssertTrue(mapping.isEnabled(.fourFingerSpread))
        XCTAssertTrue(mapping.isEnabled(.twoFingerHorizontalSwipe))
        XCTAssertTrue(mapping.isEnabled(.twoFingerRightEdgeSwipe))
        XCTAssertFalse(mapping.isEnabled(.threeFingerDrag), "three-finger drag ships off by default")
        XCTAssertFalse(mapping.isEnabled(.twoFingerRotate), "rotation needs an unverified private field")
        XCTAssertFalse(mapping.isEnabled(.smartZoom), "smart zoom needs an unverified private field")
        XCTAssertFalse(mapping.isEnabled(.fourFingerTap))
        XCTAssertFalse(mapping.isEnabled(.threeFingerTap))
    }

    func testEnablingThreeFingerDragDisablesThreeFingerSwipe() {
        let mapping = TrackpadGestureMapping.macBookReference.withEnabled(true, for: .threeFingerDrag)
        XCTAssertTrue(mapping.isEnabled(.threeFingerDrag))
        // The drag commits on the first movement, so the whole three-finger
        // swipe family yields — exactly like macOS's Accessibility toggle.
        XCTAssertFalse(mapping.isEnabled(.threeFingerSwipeHorizontal))
        XCTAssertFalse(mapping.isEnabled(.threeFingerSwipeUp))
        XCTAssertFalse(mapping.isEnabled(.threeFingerSwipeDown))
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
        // Drag fights all three three-finger swipes, one pair each.
        XCTAssertEqual(conflicting.conflicts.count, 3)
        let pairs = conflicting.conflicts.map { Set([$0.gesture, $0.other]) }
        XCTAssertTrue(pairs.contains(Set([.threeFingerDrag, .threeFingerSwipeHorizontal])))
        XCTAssertTrue(pairs.contains(Set([.threeFingerDrag, .threeFingerSwipeUp])))
        XCTAssertTrue(pairs.contains(Set([.threeFingerDrag, .threeFingerSwipeDown])))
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
            let base: [(UInt8, UInt16, UInt16)] = [(0, 100, 400), (1, 300, 400), (2, 500, 400)]
            let steps = multiFingerSteps(
                base: base,
                moves: base.map { ($0.0, $0.1, UInt16($0.2 - travel)) }
            )
            var actions: [TrackpadAction] = []
            var engine = TrackpadGestureEngine(thresholds: TrackpadThresholds(swipeDistance: Double(travel) / 1.5))
            for item in steps {
                actions += engine.process(
                    report: pad(id: item.id, x: item.x, y: item.y, tip: item.tip,
                                scan: UInt16(truncatingIfNeeded: Int(item.time * 1000)), button: item.button),
                    timestamp: item.time
                )
            }
            return actions
        }

        XCTAssertTrue(swipe(travel: 150).contains(.system(.missionControl)),
                      "an injected threshold must be read by the recognizer")
        XCTAssertFalse(swipe(travel: 150).isEmpty)

        // Same travel with the shipped 200 px threshold stays silent.
        let shippedSteps = multiFingerSteps(
            base: [(0, 100, 400), (1, 300, 400), (2, 500, 400)],
            moves: [(0, 100, 250), (1, 300, 250), (2, 500, 250)]
        )
        var actions: [TrackpadAction] = []
        var shipped = TrackpadGestureEngine()
        for item in shippedSteps {
            actions += shipped.process(
                report: pad(id: item.id, x: item.x, y: item.y, tip: item.tip,
                            scan: UInt16(truncatingIfNeeded: Int(item.time * 1000)), button: item.button),
                timestamp: item.time
            )
        }
        XCTAssertFalse(actions.contains(.system(.missionControl)),
                       "150 px is below the shipped 200 px threshold")
    }

    // MARK: - Every threshold is really read by the recognizer

    private typealias PadStep = (id: UInt8, x: UInt16, y: UInt16, tip: Bool, button: Bool, time: TimeInterval)

    private func step(
        _ id: UInt8,
        _ x: UInt16,
        _ y: UInt16,
        tip: Bool = true,
        button: Bool = false,
        at time: TimeInterval
    ) -> PadStep {
        (id: id, x: x, y: y, tip: tip, button: button, time: time)
    }

    /// Builds a realistic multi-finger stream: fingers land one by one, then
    /// **every finger reports at ~100 Hz** while the group settles (the real
    /// device streams held contacts continuously — a silent gap would trip
    /// `contactStaleness` and drop the fingers), and the move phase starts
    /// after the arm delay has elapsed.
    private func multiFingerSteps(
        base: [(UInt8, UInt16, UInt16)],
        moves: [(UInt8, UInt16, UInt16)],
        holdUntil: TimeInterval = 0.09,
        moveAt: TimeInterval = 0.10
    ) -> [PadStep] {
        var steps: [PadStep] = []
        for (index, finger) in base.enumerated() {
            steps.append(step(finger.0, finger.1, finger.2, at: Double(index) * 0.001))
        }
        var time = 0.01
        while time < holdUntil {
            for finger in base { steps.append(step(finger.0, finger.1, finger.2, at: time)) }
            time += 0.01
        }
        for (index, finger) in moves.enumerated() {
            steps.append(step(finger.0, finger.1, finger.2, at: moveAt + Double(index) * 0.001))
        }
        return steps
    }

    private func run(
        _ steps: [PadStep],
        thresholds: TrackpadThresholds,
        mapping: TrackpadGestureMapping = .currentBehavior
    ) -> [TrackpadAction] {
        var engine = TrackpadGestureEngine(thresholds: thresholds, mapping: mapping)
        var actions: [TrackpadAction] = []
        for item in steps {
            actions += engine.process(
                report: pad(
                    id: item.id,
                    x: item.x,
                    y: item.y,
                    tip: item.tip,
                    scan: UInt16(truncatingIfNeeded: Int(item.time * 1000)),
                    button: item.button
                ),
                timestamp: item.time
            )
        }
        return actions
    }

    func testEngineNamesThreeAndFourFingerSwipesThatShareAnAction() {
        let base: [(UInt8, UInt16, UInt16)] = [
            (0, 500, 900), (1, 800, 900), (2, 1100, 900), (3, 1400, 900),
        ]
        let swipes: [(Int, TrackpadGesture)] = [(3, .threeFingerSwipeUp), (4, .fourFingerSwipeUp)]
        for (count, expected) in swipes {
            let fingers = Array(base.prefix(count))
            let steps = multiFingerSteps(base: fingers, moves: fingers.map { ($0.0, $0.1, $0.2 - 250) })
            var engine = TrackpadGestureEngine(mapping: .macBookReference)
            var recognized: [TrackpadGesture] = []
            var actions: [TrackpadAction] = []
            for item in steps {
                actions += engine.process(report: pad(id: item.id, x: item.x, y: item.y), timestamp: item.time)
                if let gesture = engine.recognizedGestureThisReport { recognized.append(gesture) }
            }
            XCTAssertEqual(actions, [.system(.missionControl)])
            XCTAssertEqual(recognized, [expected])
        }
    }

    func testHorizontalSwipesUseTouchscreenDirectionForThreeAndFourFingers() {
        let base: [(UInt8, UInt16, UInt16)] = [
            (0, 500, 400), (1, 800, 400), (2, 1100, 400), (3, 1400, 400),
        ]

        for count in [3, 4] {
            let fingers = Array(base.prefix(count))
            for (physicalDirection, expectedActionDirection) in [(SwipeDirection.left, SwipeDirection.right), (.right, .left)] {
                let steps = multiFingerSteps(
                    base: fingers,
                    moves: fingers.map {
                        ($0.0, physicalDirection == .left ? $0.1 - 250 : $0.1 + 250, $0.2)
                    }
                )
                XCTAssertEqual(
                    run(steps, thresholds: .currentBehavior, mapping: .macBookReference),
                    [.system(.switchDesktop(expectedActionDirection))],
                    "\(count) fingers moving \(physicalDirection)"
                )
            }
        }
    }

    func testFourFingerDownSwipeUsesAllContactsBeforeClassifying() {
        let base: [(UInt8, UInt16, UInt16)] = [
            (0, 500, 400), (1, 700, 500), (2, 900, 550), (3, 1100, 950),
        ]
        let moves: [(UInt8, UInt16, UInt16)] = [
            (0, 580, 780), (1, 735, 810), (2, 870, 805), (3, 1020, 1185),
        ]
        let steps = multiFingerSteps(base: base, moves: moves) + moves.map {
            step($0.0, $0.1, $0.2, tip: false, at: 0.12)
        }
        let unbound = TrackpadGestureMapping.macBookReference
        let bound = unbound.withBinding(.system(.appExpose), for: .fourFingerSwipeDown)
            .withEnabled(true, for: .fourFingerSwipeDown)

        let cases: [(TrackpadGestureMapping, [TrackpadAction])] = [(unbound, []), (bound, [.system(.appExpose)])]
        for (mapping, expectedActions) in cases {
            for scanAdvances in [false, true] {
                var engine = TrackpadGestureEngine(mapping: mapping)
                var actions: [TrackpadAction] = []
                var gestures: [TrackpadGesture] = []
                for (index, item) in steps.enumerated() {
                    let report = pad(id: item.id, x: item.x, y: item.y, tip: item.tip,
                                     scan: scanAdvances ? UInt16(index) : 0)
                    actions += engine.process(report: report, timestamp: item.time)
                    if let gesture = engine.recognizedGestureThisReport { gestures.append(gesture) }
                }
                XCTAssertEqual(gestures, [.fourFingerSwipeDown])
                XCTAssertEqual(actions, expectedActions)
            }
        }
    }

    func testOneFingerMovingWithinFourDoesNotTriggerPinchOrSpread() {
        let base: [(UInt8, UInt16, UInt16)] = [
            (0, 500, 900), (1, 1000, 900), (2, 1500, 900), (3, 2000, 900),
        ]
        for x: UInt16 in [280, 720] {
            let steps = multiFingerSteps(base: base, moves: [(0, x, 900)] + base.dropFirst())
            XCTAssertEqual(run(steps, thresholds: .currentBehavior, mapping: .macBookReference), [])
        }
    }

    /// One scenario per threshold, each run twice: with the field injected far
    /// from its default and with the shipped default. The two action sequences
    /// must disagree — that is only possible if the recognizer actually reads the
    /// field. The reviewer measured 9 of these 10 fields could be hardcoded back
    /// into the engine with every test still green; this table closes that hole.
    /// Edge/flick scenarios run under `macBookReference`, the only preset where
    /// their gestures are bound.
    func testEveryThresholdFieldChangesRecognizerBehaviourWhenInjected() {
        let defaults = TrackpadThresholds.currentBehavior

        // Name, thresholds with one field moved, report stream, and the mapping
        // to run the recognizer with. Every scenario was checked to really
        // diverge (see the pairs printed in the failure message).
        let cases: [(String, TrackpadThresholds, [PadStep], TrackpadGestureMapping)] = [
            // A second finger that stops reporting while still down only keeps
            // the stroke alive when the staleness window is wide enough.
            ("contactStaleness", TrackpadThresholds(contactStaleness: 0.9), [
                step(0, 100, 100, at: 0),
                step(1, 500, 100, at: 0.001),
                step(1, 500, 140, at: 0.5),
            ], .currentBehavior),
            // The second tap 0.45 s later only counts as a double click when the
            // interval limit covers that gap.
            ("doubleTapInterval", TrackpadThresholds(doubleTapInterval: 0.6), [
                step(0, 100, 100, at: 0),
                step(0, 100, 100, tip: false, at: 0.05),
                step(0, 100, 100, at: 0.5),
                step(0, 100, 100, tip: false, at: 0.55),
            ], .currentBehavior),
            // The same pair is a double click, not two clicks, only when the
            // tap distance limit is raised past the 200-count move.
            ("doubleTapDistance", TrackpadThresholds(doubleTapDistance: 400), [
                step(0, 100, 100, at: 0),
                step(0, 100, 100, tip: false, at: 0.05),
                step(0, 300, 100, at: 0.2),
                step(0, 300, 100, tip: false, at: 0.25),
            ], .currentBehavior),
            // A 0.4 s stationary hold only resolves to a tap when the duration
            // cap covers it.
            ("tapMaximumDuration", TrackpadThresholds(tapMaximumDuration: 0.6), [
                step(0, 100, 100, at: 0),
                step(0, 100, 100, tip: false, at: 0.4),
            ], .currentBehavior),
            // 40 counts of travel still ends in a click only when the travel cap
            // is raised above it.
            ("tapMaximumTravel", TrackpadThresholds(tapMaximumTravel: 60), [
                step(0, 100, 100, at: 0),
                step(0, 140, 100, at: 0.05),
                step(0, 140, 100, tip: false, at: 0.1),
            ], .currentBehavior),
            // Fingers spreading symmetrically stay a scroll unless the distance
            // change needed to enter pinch is lowered below the actual spread.
            ("pinchDistanceChange", TrackpadThresholds(pinchDistanceChange: 100), [
                step(0, 100, 200, at: 0),
                step(1, 400, 200, at: 0.001),
                step(0, 80, 200, at: 0.02),
                step(1, 420, 200, at: 0.021),
                step(0, 70, 200, at: 0.03),
                step(1, 430, 200, at: 0.031),
            ], .currentBehavior),
            // Two fingers sliding only emit the early scroll phases when the
            // travel needed to enter scrolling is raised.
            ("scrollTravel", TrackpadThresholds(scrollTravel: 60), [
                step(0, 100, 100, at: 0),
                step(1, 400, 100, at: 0.001),
                step(0, 100, 120, at: 0.02),
                step(1, 400, 120, at: 0.021),
                step(0, 100, 150, at: 0.03),
                step(1, 400, 150, at: 0.031),
                step(0, 100, 200, at: 0.04),
                step(1, 400, 200, at: 0.041),
            ], .currentBehavior),
            // A wide pinch followed by one-count steps only reports the small
            // magnifications when the epsilon is small enough.
            ("magnificationEpsilon", TrackpadThresholds(magnificationEpsilon: 0.01), [
                step(0, 100, 200, at: 0),
                step(1, 400, 200, at: 0.001),
                step(0, 80, 200, at: 0.02),
                step(1, 420, 200, at: 0.021),
                step(0, 79, 200, at: 0.03),
                step(1, 421, 200, at: 0.031),
                step(0, 78, 200, at: 0.04),
                step(1, 422, 200, at: 0.041),
            ], .currentBehavior),
            // A press in the middle of the pad is a right click only when the
            // "lower right" zone starts earlier.
            ("rightClickZoneRatio", TrackpadThresholds(rightClickZoneRatio: 0.5), [
                step(0, 1500, 1300, button: true, at: 0),
                step(0, 1500, 1300, tip: false, button: true, at: 0.05),
            ], .currentBehavior),
            // 150 counts of three-finger travel is a swipe only when the distance
            // required is lowered below it. The move starts after the arm delay.
            ("swipeDistance", TrackpadThresholds(swipeDistance: 100), multiFingerSteps(
                base: [(0, 100, 400), (1, 300, 400), (2, 500, 400)],
                moves: [(0, 100, 250), (1, 300, 250), (2, 500, 250)]
            ), .currentBehavior),
            // A two-finger stroke starting at x=2400 (87% of the span) starts in
            // the right-edge band only when the zone ratio is at its shipped 0.85;
            // the raised 0.9 keeps the same stroke a plain scroll.
            ("rightEdgeZoneRatio", TrackpadThresholds(rightEdgeZoneRatio: 0.9), [
                // Vertical pair so the two-finger distance never changes, and a
                // continuous ~50 Hz cadence (real hardware) so the windowed
                // velocity stays a slow 1000/s, below the flick threshold: the
                // edge band is the only discriminator here.
                step(0, 2400, 800, at: 0),
                step(1, 2400, 1000, at: 0.001),
                step(0, 2360, 800, at: 0.02),
                step(1, 2360, 1000, at: 0.04),
                step(0, 2320, 800, at: 0.06),
                step(1, 2320, 1000, at: 0.08),
                step(0, 2280, 800, at: 0.10),
                step(1, 2280, 1000, at: 0.12),
                step(0, 2240, 800, at: 0.14),
                step(1, 2240, 1000, at: 0.16),
                step(0, 2200, 800, at: 0.18),
                step(1, 2200, 1000, at: 0.20),
                step(0, 2160, 800, at: 0.22),
                step(1, 2160, 1000, at: 0.24),
                step(0, 2120, 800, at: 0.26),
                step(1, 2120, 1000, at: 0.28),
            ], .macBookReference),
            // 120 counts of leftward travel from the right edge opens
            // Notification Center only when the edge travel threshold is lowered
            // below it; the shipped 150 keeps it a scroll.
            ("edgeSwipeDistance", TrackpadThresholds(edgeSwipeDistance: 100), [
                step(0, 2500, 800, at: 0),
                step(1, 2500, 1000, at: 0.001),
                step(0, 2460, 800, at: 0.02),
                step(1, 2460, 1000, at: 0.04),
                step(0, 2420, 800, at: 0.06),
                step(1, 2420, 1000, at: 0.08),
                step(0, 2380, 800, at: 0.10),
                step(1, 2380, 1000, at: 0.12),
                step(0, 2340, 800, at: 0.14),
                step(1, 2340, 1000, at: 0.16),
                step(0, 2300, 800, at: 0.18),
                step(1, 2300, 1000, at: 0.20),
            ], .macBookReference),
            // 100 counts per 20 ms (5000 units/s) is a space-switching flick at
            // the shipped 1500 speed limit and stays a scroll above 12000.
            ("spaceSwitchFlickSpeed", TrackpadThresholds(spaceSwitchFlickSpeed: 12000), [
                step(0, 1000, 800, at: 0),
                step(1, 1000, 1100, at: 0.001),
                step(0, 1100, 800, at: 0.02),
                step(1, 1100, 1100, at: 0.021),
                step(0, 1200, 800, at: 0.04),
                step(1, 1200, 1100, at: 0.041),
                step(0, 1300, 800, at: 0.06),
                step(1, 1300, 1100, at: 0.061),
            ], .macBookReference),
            // A 200-count four-finger convergence opens Launchpad only when the
            // distance threshold sits below it; raised to 400 the same stroke
            // stays silent with a stationary centroid.
            ("fourFingerSpanChange", TrackpadThresholds(fourFingerSpanChange: 400), multiFingerSteps(
                base: [(0, 500, 900), (1, 1000, 900), (2, 1500, 900), (3, 2000, 900)],
                moves: [(0, 600, 900), (1, 1100, 900), (2, 1400, 900), (3, 1900, 900)]
            ), .macBookReference),
            // A three-finger swipe only fires after the finger count has been
            // stable for the arm delay: the shipped 0.08 s arms in time, an
            // injected 0.5 s keeps the whole short stroke disarmed.
            ("swipeArmDelay", TrackpadThresholds(swipeArmDelay: 0.5), multiFingerSteps(
                base: [(0, 500, 400), (1, 800, 400), (2, 1100, 400)],
                moves: [(0, 500, 650), (1, 800, 650), (2, 1100, 650)]
            ), .macBookReference),
        ]

        XCTAssertEqual(cases.count, 15)
        for (name, injected, steps, mapping) in cases {
            let injectedActions = run(steps, thresholds: injected, mapping: mapping)
            let defaultActions = run(steps, thresholds: defaults, mapping: mapping)
            XCTAssertNotEqual(
                injectedActions,
                defaultActions,
                "threshold '\(name)' has no effect: injected=\(injectedActions) default=\(defaultActions)"
            )
            XCTAssertFalse(injectedActions.isEmpty && defaultActions.isEmpty,
                           "threshold '\(name)' scenario produced no action at all")
        }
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
        XCTAssertEqual(thresholds.fourFingerSpanChange, 150)
        XCTAssertEqual(thresholds.swipeArmDelay, 0.08)
        XCTAssertEqual(thresholds.rightEdgeZoneRatio, 0.85)
        XCTAssertEqual(thresholds.edgeSwipeDistance, 150)
        XCTAssertEqual(thresholds.spaceSwitchFlickSpeed, 1500)
    }

    // MARK: - The MacBook mapping drives the recognizers

    /// The system gestures no longer hardcode their actions: whatever
    /// `macBookReference` binds is what fires, and `currentBehavior` keeps the
    /// shipped bindings through the very same code path.
    func testMacBookMappingDrivesSystemSwipes() {
        // Three fingers moving down 250: App Exposé, not Show Desktop.
        let down = multiFingerSteps(
            base: [(0, 500, 400), (1, 800, 400), (2, 1100, 400)],
            moves: [(0, 500, 650), (1, 800, 650), (2, 1100, 650)]
        )
        XCTAssertTrue(run(down, thresholds: .currentBehavior, mapping: .macBookReference).contains(.system(.appExpose)))
        XCTAssertTrue(run(down, thresholds: .currentBehavior).contains(.system(.showDesktop)))

        // Three fingers moving right 250 pull content right: switch left.
        let right = multiFingerSteps(
            base: [(0, 500, 400), (1, 800, 400), (2, 1100, 400)],
            moves: [(0, 750, 400), (1, 1050, 400), (2, 1350, 400)]
        )
        XCTAssertTrue(run(right, thresholds: .currentBehavior, mapping: .macBookReference).contains(.system(.switchDesktop(.left))))
        XCTAssertTrue(run(right, thresholds: .currentBehavior).contains(.system(.switchApplication(.left))))

        // Four fingers moving up 250: Mission Control (previously ignored).
        let up = multiFingerSteps(
            base: [(0, 500, 900), (1, 800, 900), (2, 1100, 900), (3, 1400, 900)],
            moves: [(0, 500, 650), (1, 800, 650), (2, 1100, 650), (3, 1400, 650)]
        )
        XCTAssertTrue(run(up, thresholds: .currentBehavior, mapping: .macBookReference).contains(.system(.missionControl)))

        // Four fingers converging open Launchpad. Diverging shows the desktop.
        let pinch = multiFingerSteps(
            base: [(0, 500, 900), (1, 1000, 900), (2, 1500, 900), (3, 2000, 900)],
            moves: [(0, 600, 900), (1, 1100, 900), (2, 1400, 900), (3, 1900, 900)]
        )
        XCTAssertTrue(run(pinch, thresholds: .currentBehavior, mapping: .macBookReference).contains(.system(.launchpad)))
        XCTAssertFalse(run(pinch, thresholds: .currentBehavior).contains(.system(.launchpad)))

        let spread = multiFingerSteps(
            base: [(0, 600, 900), (1, 1100, 900), (2, 1400, 900), (3, 1900, 900)],
            moves: [(0, 500, 900), (1, 1000, 900), (2, 1500, 900), (3, 2000, 900)]
        )
        XCTAssertTrue(run(spread, thresholds: .currentBehavior, mapping: .macBookReference).contains(.system(.showDesktop)))
    }

    /// Once four contacts were seen in a group, three-finger gestures yield —
    /// otherwise every four-finger operation would also (or instead) fire the
    /// three-finger binding.
    func testThreeFingerGesturesYieldOnceFourContactsWereSeen() {
        let base = [(UInt8(0), UInt16(500), UInt16(900)),
                    (UInt8(1), UInt16(800), UInt16(900)),
                    (UInt8(2), UInt16(1100), UInt16(900)),
                    (UInt8(3), UInt16(1400), UInt16(900))]
        var steps: [PadStep] = []
        for (index, finger) in base.enumerated() {
            steps.append(step(finger.0, finger.1, finger.2, at: Double(index) * 0.001))
        }
        var time = 0.01
        while time < 0.09 {
            for finger in base { steps.append(step(finger.0, finger.1, finger.2, at: time)) }
            time += 0.01
        }
        // The fourth finger lifts; the remaining three then travel 250 down.
        steps.append(step(3, 1400, 900, tip: false, at: 0.09))
        for finger in base.dropLast() {
            steps.append(step(finger.0, finger.1, finger.2 + 250, at: 0.10))
        }
        let actions = run(steps, thresholds: .currentBehavior, mapping: .macBookReference)
        XCTAssertFalse(actions.contains(.system(.appExpose)))
        XCTAssertFalse(actions.contains(.system(.missionControl)))
        XCTAssertFalse(actions.contains(.system(.switchDesktop(.left))))

        // With only ever three contacts the same stroke fires normally.
        let three = Array(base.dropLast())
        var threeSteps: [PadStep] = []
        for (index, finger) in three.enumerated() {
            threeSteps.append(step(finger.0, finger.1, finger.2, at: Double(index) * 0.001))
        }
        time = 0.01
        while time < 0.09 {
            for finger in three { threeSteps.append(step(finger.0, finger.1, finger.2, at: time)) }
            time += 0.01
        }
        for finger in three {
            threeSteps.append(step(finger.0, finger.1, finger.2 + 250, at: 0.10))
        }
        XCTAssertTrue(run(threeSteps, thresholds: .currentBehavior, mapping: .macBookReference)
            .contains(.system(.appExpose)))
    }

    func testMacBookMappingDisablesLookupAndFourFingerTap() {
        let threeFingerTap: [PadStep] = [
            step(0, 500, 400, at: 0), step(1, 800, 400, at: 0.001), step(2, 1100, 400, at: 0.002),
            step(0, 500, 400, tip: false, at: 0.05),
            step(1, 800, 400, tip: false, at: 0.051),
            step(2, 1100, 400, tip: false, at: 0.052),
        ]
        XCTAssertFalse(
            run(threeFingerTap, thresholds: .currentBehavior, mapping: .macBookReference).contains(.system(.spotlight)),
            "Look Up has no public trigger, so the tap ships off under the MacBook mapping"
        )
        XCTAssertTrue(run(threeFingerTap, thresholds: .currentBehavior).contains(.system(.spotlight)))

        let fourFingerTap: [PadStep] = [
            step(0, 500, 400, at: 0), step(1, 800, 400, at: 0.001), step(2, 1100, 400, at: 0.002), step(3, 1400, 400, at: 0.003),
            step(0, 500, 400, tip: false, at: 0.05),
            step(1, 800, 400, tip: false, at: 0.051),
            step(2, 1100, 400, tip: false, at: 0.052),
            step(3, 1400, 400, tip: false, at: 0.053),
        ]
        XCTAssertFalse(
            run(fourFingerTap, thresholds: .currentBehavior, mapping: .macBookReference).contains(.system(.notificationCenter))
        )
        XCTAssertTrue(run(fourFingerTap, thresholds: .currentBehavior).contains(.system(.notificationCenter)))
    }

    /// macOS's Accessibility three-finger drag: button down when the third
    /// finger lands, pointer follows the centroid, release on lift — and the
    /// horizontal travel never becomes a swipe.
    func testThreeFingerDragFollowsTheMacOSAccessibilityModel() {
        let mapping = TrackpadGestureMapping.macBookReference.withEnabled(true, for: .threeFingerDrag)
        var steps: [PadStep] = multiFingerSteps(
            base: [(0, 500, 900), (1, 800, 900), (2, 1100, 900)],
            moves: [(0, 560, 900), (1, 860, 900), (2, 1160, 900)],
            holdUntil: 0.09, moveAt: 0.10
        )
        // Second drag step and the lifts: gaps stay under contactStaleness.
        steps.append(contentsOf: [
            step(0, 620, 900, at: 0.13), step(1, 920, 900, at: 0.131), step(2, 1220, 900, at: 0.132),
            step(0, 620, 900, tip: false, at: 0.20),
            step(1, 920, 900, tip: false, at: 0.201),
            step(2, 1220, 900, tip: false, at: 0.202),
        ])
        let actions = run(steps, thresholds: .currentBehavior, mapping: mapping)
        XCTAssertTrue(actions.contains(.leftDown), "the drag commits when the third finger lands")
        // Each moved finger shifts the centroid by 20 (60 split across reports).
        XCTAssertTrue(actions.contains(.relativeMove(InputPoint(x: 20, y: 0))))
        XCTAssertTrue(actions.contains(.leftUp), "lifting releases the button")
        XCTAssertFalse(actions.contains(.system(.switchDesktop(.left))))
        XCTAssertFalse(actions.contains(.system(.switchApplication(.left))))
    }

    /// A two-finger double tap is the macOS smart zoom; with the gesture off the
    /// same stroke is two plain secondary clicks.
    func testTwoFingerDoubleTapTriggersSmartZoomOnlyWhenEnabled() {
        func doubleTap(mapping: TrackpadGestureMapping) -> [TrackpadAction] {
            let steps: [PadStep] = [
                step(0, 500, 400, at: 0), step(1, 800, 400, at: 0.001),
                step(0, 500, 400, tip: false, at: 0.04), step(1, 800, 400, tip: false, at: 0.041),
                step(0, 520, 410, at: 0.15), step(1, 820, 410, at: 0.151),
                step(0, 520, 410, tip: false, at: 0.19), step(1, 820, 410, tip: false, at: 0.191),
            ]
            return run(steps, thresholds: .currentBehavior, mapping: mapping)
        }

        let enabled = doubleTap(mapping: TrackpadGestureMapping.macBookReference.withEnabled(true, for: .smartZoom))
        XCTAssertTrue(enabled.contains(.smartMagnify), "the second two-finger tap is smart zoom")
        XCTAssertEqual(enabled.filter { $0 == .rightClick }.count, 1, "the first tap stays a secondary click")

        let disabled = doubleTap(mapping: .macBookReference)
        XCTAssertFalse(disabled.contains(.smartMagnify))
        XCTAssertEqual(disabled.filter { $0 == .rightClick }.count, 2)
    }

    /// The Notification Center edge swipe fires once per group and closes the
    /// scroll session with a proper ended phase.
    func testRightEdgeSwipeOpensNotificationCenterAndEndsScrolling() {
        // Vertical pair: the two-finger distance never changes, so the stroke
        // stays in scroll mode and the edge band decides.
        let steps: [PadStep] = [
            step(0, 2500, 800, at: 0),
            step(1, 2500, 1000, at: 0.001),
            step(0, 2460, 800, at: 0.02),
            step(1, 2460, 1000, at: 0.04),
            step(0, 2420, 800, at: 0.06),
            step(1, 2420, 1000, at: 0.08),
            step(0, 2380, 800, at: 0.10),
            step(1, 2380, 1000, at: 0.12),
            step(0, 2340, 800, at: 0.14),
            step(1, 2340, 1000, at: 0.16),
            step(0, 2300, 800, at: 0.18),
            step(1, 2300, 1000, at: 0.20),
        ]
        let actions = run(steps, thresholds: .currentBehavior, mapping: .macBookReference)
        XCTAssertTrue(actions.contains(.system(.notificationCenter)))
        // The scroll began before the travel threshold was reached, so its ended
        // phase must arrive with the gesture switch.
        XCTAssertTrue(actions.contains(.scroll(.zero, .ended)))
        // Starting outside the right-edge band is never an edge swipe.
        let outside: [PadStep] = [
            step(0, 2000, 800, at: 0),
            step(1, 2000, 1000, at: 0.001),
            step(0, 1960, 800, at: 0.02),
            step(1, 1960, 1000, at: 0.04),
            step(0, 1920, 800, at: 0.06),
            step(1, 1920, 1000, at: 0.08),
            step(0, 1880, 800, at: 0.10),
            step(1, 1880, 1000, at: 0.12),
            step(0, 1840, 800, at: 0.14),
            step(1, 1840, 1000, at: 0.16),
            step(0, 1800, 800, at: 0.18),
            step(1, 1800, 1000, at: 0.20),
        ]
        XCTAssertFalse(run(outside, thresholds: .currentBehavior, mapping: .macBookReference).contains(.system(.notificationCenter)))
    }

    /// A fast horizontal two-finger flick switches spaces; a slow deliberate
    /// drag stays a scroll.
    func testTwoFingerHorizontalFlickSwitchesSpaces() {
        let flick: [PadStep] = [
            step(0, 1000, 800, at: 0),
            step(1, 1000, 1100, at: 0.001),
            step(0, 1100, 800, at: 0.02),
            step(1, 1100, 1100, at: 0.021),
            step(0, 1200, 800, at: 0.04),
            step(1, 1200, 1100, at: 0.041),
            step(0, 1300, 800, at: 0.06),
            step(1, 1300, 1100, at: 0.061),
        ]
        let actions = run(flick, thresholds: .currentBehavior, mapping: .macBookReference)
        XCTAssertTrue(actions.contains(.system(.switchDesktop(.left))))
        XCTAssertTrue(actions.contains(.scroll(.zero, .ended)))
        // The shipped behavior has no two-finger swipe at all.
        XCTAssertFalse(run(flick, thresholds: .currentBehavior).contains(.system(.switchDesktop(.left))))

        let pageMapping = TrackpadGestureMapping.macBookReference
            .withBinding(.swipePages, for: .twoFingerHorizontalSwipe)
        XCTAssertTrue(run(flick, thresholds: .currentBehavior, mapping: pageMapping).contains(.pageSwipe(.left)))
    }
}
