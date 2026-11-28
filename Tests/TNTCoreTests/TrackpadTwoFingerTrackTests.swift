import XCTest
@testable import TNTCore

final class TrackpadTwoFingerTrackTests: XCTestCase {
    private func report(
        id: UInt8,
        x: UInt16,
        y: UInt16,
        tip: Bool = true,
        confidence: Bool = true,
        scan: UInt16
    ) -> TouchpadReport {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = 2
        bytes[1] = id << 4 | (tip ? 0x02 : 0) | (confidence ? 0x01 : 0)
        bytes[2] = UInt8(x & 0xFF)
        bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        bytes[4] = UInt8(y >> 4)
        bytes[5] = UInt8(scan & 0xFF)
        bytes[6] = UInt8(scan >> 8)
        bytes[7] = 1
        return bytes.withUnsafeBufferPointer { TouchpadReport(bytes: $0.baseAddress!, count: $0.count)! }
    }

    /// Builds a closed tick from contacts sharing one `scanTime`.
    private func tick(scan: UInt16, _ contacts: [(UInt8, UInt16, UInt16)]) -> TrackpadTick {
        var builder = TrackpadFrameBuilder()
        for (id, x, y) in contacts {
            _ = builder.append(report(id: id, x: x, y: y, scan: scan), timestamp: 0)
        }
        return builder.diagnosticCaptureEndSnapshot()!
    }

    /// Builds a tick directly, for cases the builder cannot express (split
    /// frames, deliberately odd indices).
    private func makeTick(
        scan: UInt16,
        index: UInt64,
        partial: Bool,
        from start: TimeInterval,
        to end: TimeInterval,
        contacts: [(UInt8, UInt16, UInt16)],
        depth: Int? = nil
    ) -> TrackpadTick {
        let samples = contacts.enumerated().map { offset, contact -> TrackpadContactSample in
            let (id, x, y) = contact
            return TrackpadContactSample(
                report: report(id: id, x: x, y: y, scan: scan),
                timestamp: offset == 0 ? start : end
            )
        }
        return TrackpadTick(
            scanTime: scan,
            samples: samples,
            isPartial: partial,
            index: index,
            startedAt: start,
            endedAt: end,
            continuationDepth: depth ?? (partial ? 0 : 1)
        )
    }

    private let options = TrackpadTwoFingerOptions(rotationEnabled: true, axisLockEnabled: true)
    /// A tiny dead zone so the geometry assertions below can see 0.1 rad steps.
    private let fine = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001)

    // MARK: - Gates

    func testOpenTickIsNeverConsumed() {
        var builder = TrackpadFrameBuilder()
        var track = TrackpadTwoFingerTrack()
        _ = builder.append(report(id: 0, x: 100, y: 200, scan: 1), timestamp: 0)
        _ = builder.append(report(id: 1, x: 400, y: 200, scan: 1), timestamp: 0.001)
        let open = builder.currentTick!
        XCTAssertEqual(open.contactCount, 2)
        XCTAssertNil(open.firstTwoContactDistance, "open ticks expose no geometry at all")
        XCTAssertEqual(track.consume(tick: open, options: options, timestamp: 0.002), [])
        XCTAssertNil(track.pairing)
    }

    func testPartialTickIsRejectedEvenWithTwoFingerGeometry() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 2))
        var track = TrackpadTwoFingerTrack()
        _ = builder.append(report(id: 0, x: 100, y: 200, scan: 9), timestamp: 0)
        _ = builder.append(report(id: 1, x: 400, y: 200, scan: 9), timestamp: 0.001)
        let closed = builder.append(report(id: 2, x: 700, y: 200, scan: 9), timestamp: 0.002).completedTick!
        XCTAssertTrue(closed.isPartial)
        XCTAssertNotNil(closed.firstTwoContactDistance, "a partial tick does carry geometry")
        XCTAssertEqual(track.consume(tick: closed, options: options, timestamp: 0.003), [],
                       "but the track must not consume it")
        XCTAssertNil(track.pairing)
    }

    /// Three fingers are a different gesture; the report-level gate rejects them.
    func testThreeFingerTickIsRejected() {
        var track = TrackpadTwoFingerTrack()
        let three = tick(scan: 1, [(0, 100, 200), (1, 400, 200), (2, 700, 200)])
        XCTAssertEqual(three.peakContactCount, 3)
        XCTAssertEqual(track.consume(tick: three, options: options, timestamp: 0), [])
        XCTAssertNil(track.pairing, "no session may start from a three-finger frame")
    }

    /// The gate uses the **report-level** count. An empty-slot report that lands
    /// after a real finger 0 hides it from `contactCount`, and gating on that
    /// would drop a genuine two-finger frame, making the feature intermittent.
    func testGateUsesPeakCountSoAnEmptySlotCannotDropARealTwoFingerFrame() {
        var builder = TrackpadFrameBuilder()
        var track = TrackpadTwoFingerTrack()
        _ = builder.append(report(id: 0, x: 100, y: 200, scan: 3), timestamp: 0)
        _ = builder.append(report(id: 1, x: 400, y: 200, scan: 3), timestamp: 0.001)
        // Empty slot overwrites finger 0 as the frame closes.
        _ = builder.append(report(id: 0, x: 0, y: 0, tip: false, confidence: false, scan: 3), timestamp: 0.002)
        let closed = builder.append(report(id: 0, x: 100, y: 200, scan: 4), timestamp: 0.003).completedTick!

        XCTAssertEqual(closed.contactCount, 1, "the resolved set lost finger 0")
        XCTAssertEqual(closed.peakContactCount, 2, "but two fingers really were down")
        XCTAssertNil(closed.firstTwoContactDistance, "geometry is unavailable for the resolved set")
        // The frame is still rejected (no usable pair), but it must be rejected
        // because of geometry, not because the gate saw "one finger".
        XCTAssertTrue(TrackpadTwoFingerTrack.isTwoFingerFrame(closed))
    }

    func testTwoContactGateNeedsExactlyTwoReportLevelContacts() {
        XCTAssertTrue(TrackpadTwoFingerTrack.isTwoFingerFrame(tick(scan: 1, [(0, 10, 10), (1, 400, 10)])))
        XCTAssertFalse(TrackpadTwoFingerTrack.isTwoFingerFrame(tick(scan: 1, [(0, 10, 10)])))
        XCTAssertFalse(
            TrackpadTwoFingerTrack.isTwoFingerFrame(
                tick(scan: 1, [(0, 10, 10), (1, 400, 10), (2, 700, 10)])
            )
        )
    }

    // MARK: - Rotation phase (began / changed / ended)

    /// The whole point of the three-state signal: a target app must see the
    /// rotation start and, crucially, must see it end.
    func testRotationSessionIsPhasedAndEnds() {
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001, maximumRotationPerTick: 1)
        // Frame 1 establishes the pair.
        let began = track.consume(
            tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]),
            options: options,
            timestamp: 0
        )
        XCTAssertEqual(began, [.rotateBegan])

        // Frame 2 rotates: that is a changed event, not a bare number.
        let changed = track.consume(
            tick: tick(scan: 2, [(0, 100, 200), (1, 300, 100)]),
            options: options,
            timestamp: 0.01
        )
        XCTAssertEqual(changed.count, 1)
        guard case .rotateChanged(let delta) = changed[0] else {
            return XCTFail("expected rotateChanged, got \(changed)")
        }
        XCTAssertLessThan(delta, 0, "the vector turned counter-clockwise in flipped pad coordinates")
        XCTAssertTrue(track.rotationActive)

        // Lifting the fingers has to end the session.
        let ended = track.endContact(options: options)
        XCTAssertEqual(ended, [.rotateEnded])
        XCTAssertFalse(track.rotationActive)
        // Ending again emits nothing (a session ends once).
        XCTAssertEqual(track.endContact(options: options), [])
    }

    func testPairIdentityChangeEndsTheRotationAndRestarts() {
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001, maximumRotationPerTick: 1)
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (3, 500, 200)]), options: options, timestamp: 0)
        XCTAssertTrue(track.rotationActive)
        // Finger 0 lifts; another finger takes id 1 while id 3 stays.
        let signals = track.consume(
            tick: tick(scan: 2, [(1, 100, 300), (3, 500, 200)]),
            options: options,
            timestamp: 0.01
        )
        XCTAssertTrue(signals.contains(.rotateEnded), "the old session has to end: \(signals)")
        XCTAssertTrue(signals.contains(.rotateBegan), "and a new one starts: \(signals)")
        XCTAssertFalse(signals.contains { if case .rotateChanged = $0 { return true }; return false },
                       "no rotation may be derived across a pair identity change")
        XCTAssertEqual(track.pairing, [1, 3])
        XCTAssertEqual(track.accumulatedRotation, 0)
    }

    func testRotationIsSilentWhileDisabled() {
        var track = TrackpadTwoFingerTrack()
        let off = TrackpadTwoFingerOptions()
        XCTAssertEqual(track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: off, timestamp: 0), [])
        let signals = track.consume(
            tick: tick(scan: 2, [(0, 100, 200), (1, 300, 100)]),
            options: off,
            timestamp: 0.01
        )
        XCTAssertEqual(signals, [], "rotation must stay off by default")
        XCTAssertFalse(track.rotationActive)
        XCTAssertNotNil(track.angle, "but the angle is still measured for diagnostics")
    }

    func testRotationWrappedAcrossPiIsNotAFullTurn() {
        XCTAssertEqual(TrackpadTwoFingerTrack.normalized(3.13), 3.13, accuracy: 1e-9)
        let small = TrackpadTwoFingerTrack.normalized(-3.13 - 3.14)
        XCTAssertLessThan(abs(small), 0.05, "a wrap across ±π is a small step, not a whole turn")
    }

    // MARK: - Rotation dead zone

    /// Reviewer's reproduction: two static fingers plus ±1 count of noise used to
    /// produce ~10 rotation events of 0.005–0.010 rad each.
    func testStaticFingersWithOneCountJitterProduceNoRotationEvents() {
        var track = TrackpadTwoFingerTrack()
        var rotations = 0
        var changes: [Double] = []
        // Frame 0 establishes the pair.
        _ = track.consume(tick: tick(scan: 0, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        // Ten frames, each jittering one contact by one count.
        for index in 1...10 {
            let jitter: UInt16 = index.isMultiple(of: 2) ? 1 : 0
            let signals = track.consume(
                tick: tick(scan: UInt16(index), [(0, 100, 200 + jitter), (1, 400, 200)]),
                options: options,
                timestamp: Double(index) * 0.01
            )
            for signal in signals {
                if case .rotateChanged(let delta) = signal {
                    rotations += 1
                    changes.append(delta)
                }
            }
        }
        XCTAssertEqual(rotations, 0, "the 2° dead zone has to swallow one-count jitter: \(changes)")
        XCTAssertEqual(track.accumulatedRotation, 0)
    }

    /// Small steps must accumulate instead of posting one micro-event each.
    /// Two counts of lateral movement rotate this pair by ~0.02 rad.
    func testRotationAccumulatesUntilTheDeadZoneIsCleared() {
        // Four steps of ~0.02 rad stay below 0.09; the fifth clears it.
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.09, maximumRotationPerTick: 1)
        let options = TrackpadTwoFingerOptions(rotationEnabled: true)
        _ = track.consume(tick: tick(scan: 0, [(0, 100, 200), (1, 100, 100)]), options: options, timestamp: 0)

        var emitted = 0
        for index in 1...4 {
            let signals = track.consume(
                tick: tick(scan: UInt16(index), [(0, 100, 200), (1, UInt16(100 + index * 2), 100)]),
                options: options,
                timestamp: Double(index) * 0.01
            )
            emitted += signals.filter { if case .rotateChanged = $0 { return true }; return false }.count
        }
        XCTAssertEqual(emitted, 0, "0.02 rad steps stay inside the 0.09 rad dead zone and accumulate")

        let signals = track.consume(
            tick: tick(scan: 5, [(0, 100, 200), (1, 110, 100)]),
            options: options,
            timestamp: 0.05
        )
        let changed = signals.compactMap { signal -> Double? in
            if case .rotateChanged(let delta) = signal { return delta }
            return nil
        }
        XCTAssertEqual(changed.count, 1, "\(signals)")
        XCTAssertGreaterThan(abs(changed[0]), 0.09, "one event carries the accumulated angle")
    }

    func testDeadZoneIsInjectable() {
        XCTAssertEqual(TrackpadTwoFingerTrack.defaultRotationDeadZone, 2 * Double.pi / 180)
        let track = TrackpadTwoFingerTrack(rotationDeadZone: 0.5)
        XCTAssertEqual(track.rotationDeadZone, 0.5)
    }

    // MARK: - Dedupe

    /// One physical contact that `Limits` splits: the tail tick is `isComplete`
    /// **and** carries a rotated pair, so only the continuation check stops a
    /// second rotation.
    func testSplitFrameTailDoesNotFireASecondRotation() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 2, maximumTickDuration: 10))
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001, maximumRotationPerTick: 1)

        _ = builder.append(report(id: 0, x: 100, y: 200, scan: 40), timestamp: 0)
        _ = builder.append(report(id: 1, x: 400, y: 200, scan: 40), timestamp: 0.001)
        let baseline = builder.append(report(id: 0, x: 100, y: 200, scan: 41), timestamp: 0.002).completedTick!
        XCTAssertTrue(baseline.isComplete)
        _ = track.consume(tick: baseline, options: options, timestamp: 0.002)
        XCTAssertEqual(track.pairing, [0, 1])

        _ = builder.append(report(id: 1, x: 300, y: 100, scan: 41), timestamp: 0.003)
        let head = builder.append(report(id: 0, x: 100, y: 200, scan: 41), timestamp: 0.004).completedTick!
        XCTAssertTrue(head.isPartial)
        _ = track.consume(tick: head, options: options, timestamp: 0.004)

        let tail = builder.append(report(id: 1, x: 300, y: 100, scan: 42), timestamp: 0.005).completedTick!
        XCTAssertTrue(tail.isComplete)
        XCTAssertTrue(tail.isContinuationOf(head))
        let signals = track.consume(tick: tail, options: options, timestamp: 0.005)
        XCTAssertEqual(signals.filter { if case .rotateChanged = $0 { return true }; return false }, [],
                       "the tail of one physical contact must not report rotation: \(signals)")
        XCTAssertEqual(track.pairing, [0, 1])
    }

    /// A continuation whose contacts are **not** the same pair must not be
    /// swallowed: the pair change has to surface as `rotateEnded`.
    func testContinuationWithADifferentPairStillEndsTheOldRotation() {
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001, maximumRotationPerTick: 1)
        _ = track.consume(
            tick: makeTick(scan: 60, index: 1, partial: false, from: 0, to: 0.001,
                           contacts: [(0, 100, 200), (3, 400, 200)]) ,
            options: options,
            timestamp: 0.001
        )
        XCTAssertEqual(track.pairing, [0, 3])

        _ = track.consume(
            tick: makeTick(scan: 61, index: 2, partial: true, from: 0.002, to: 0.003,
                           contacts: [(0, 100, 200), (3, 400, 200)]),
            options: options,
            timestamp: 0.003
        )
        let tail = makeTick(scan: 61, index: 3, partial: false, from: 0.004, to: 0.004,
                            contacts: [(3, 400, 200), (5, 700, 200)])
        XCTAssertTrue(tail.isComplete)
        let signals = track.consume(tick: tail, options: options, timestamp: 0.004)
        XCTAssertTrue(signals.contains(.rotateEnded),
                      "a continuation with new contacts still ends the old rotation: \(signals)")
        XCTAssertEqual(track.pairing, [3, 5])
    }

    func testContinuationCheckIsFalseAcrossRealFrames() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(report(id: 0, x: 100, y: 100, scan: 1), timestamp: 0)
        let first = builder.append(report(id: 0, x: 110, y: 100, scan: 2), timestamp: 0.01).completedTick
        let second = builder.append(report(id: 0, x: 120, y: 100, scan: 3), timestamp: 0.02).completedTick
        XCTAssertEqual(second?.isContinuationOf(first), false)
        XCTAssertEqual(first?.isContinuationOf(nil), false, "no previous tick means not a continuation")
    }

    // MARK: - Axis lock

    func testAxisLockEmitsOnlyWhenDecisive() {
        var track = TrackpadTwoFingerTrack()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        let signals = track.consume(
            tick: tick(scan: 2, [(0, 100, 260), (1, 400, 260)]),
            options: options,
            timestamp: 0.01
        )
        XCTAssertTrue(signals.contains(.axisLock(.vertical)), "\(signals)")
        XCTAssertEqual(track.axis, .vertical)
    }

    func testAxisLockStaysSilentWhileDisabled() {
        var track = TrackpadTwoFingerTrack()
        let off = TrackpadTwoFingerOptions()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: off, timestamp: 0)
        let signals = track.consume(
            tick: tick(scan: 2, [(0, 100, 260), (1, 400, 260)]),
            options: off,
            timestamp: 0.01
        )
        XCTAssertEqual(signals, [])
        XCTAssertNil(track.axis, "no axis is inferred while axis lock is off")
    }

    func testDiagonalTravelKeepsAxisAmbiguous() {
        var track = TrackpadTwoFingerTrack()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        let signals = track.consume(
            tick: tick(scan: 2, [(0, 160, 260), (1, 460, 260)]),
            options: options,
            timestamp: 0.01
        )
        XCTAssertFalse(signals.contains { if case .axisLock = $0 { return true }; return false })
        XCTAssertNil(track.axis)
    }

    // MARK: - Engine wiring

    /// The engine's default configuration must be identical to before: no
    /// rotate / axis-lock action may appear while both options are off.
    func testEngineEmitsNoS2ActionsWhileTheOptionsAreOff() {
        var engine = TrackpadGestureEngine()
        var actions: [TrackpadAction] = []
        for step in 0..<6 {
            let y = UInt16(200 + step * 30)
            actions += engine.process(report: report(id: 0, x: 100, y: y, scan: UInt16(step)), timestamp: Double(step) * 0.01)
            actions += engine.process(report: report(id: 1, x: 400, y: y, scan: UInt16(step)), timestamp: Double(step) * 0.01 + 0.001)
        }
        _ = engine.process(report: report(id: 0, x: 100, y: 200, scan: 90), timestamp: 0.1)
        XCTAssertFalse(actions.contains { if case .rotate = $0 { return true }; return false })
        XCTAssertFalse(actions.contains { if case .scrollAxisLock = $0 { return true }; return false })
        XCTAssertTrue(actions.contains { if case .scroll = $0 { return true }; return false })
    }

    /// With rotation enabled the **action stream** must be the three phases, and
    /// the ended phase must survive even though its value is 0.
    func testEngineEmitsPhasedRotationAndKeepsTheEndedPhase() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(TrackpadTwoFingerOptions(rotationEnabled: true))
        defer { engine.updateTwoFingerOptions(.disabled) }

        var actions: [TrackpadAction] = []
        actions += engine.process(report: report(id: 0, x: 100, y: 200, scan: 1), timestamp: 0)
        actions += engine.process(report: report(id: 1, x: 100, y: 100, scan: 1), timestamp: 0.001)
        // Closing frame 1 is what hands its geometry to the track: that is began.
        actions += engine.process(report: report(id: 0, x: 100, y: 200, scan: 2), timestamp: 0.01)
        // Frame 2 rotates the pair, then closes into frame 3: that is changed.
        actions += engine.process(report: report(id: 1, x: 104, y: 100, scan: 2), timestamp: 0.011)
        actions += engine.process(report: report(id: 0, x: 100, y: 200, scan: 3), timestamp: 0.02)
        // Lifting a finger ends the contact: that has to produce ended.
        actions += engine.process(report: report(id: 0, x: 100, y: 200, tip: false, scan: 3), timestamp: 0.03)
        actions += engine.process(report: report(id: 1, x: 104, y: 100, tip: false, scan: 3), timestamp: 0.031)

        let phases = actions.compactMap { action -> GesturePhase? in
            if case .rotate(_, let phase) = action { return phase }
            return nil
        }
        XCTAssertTrue(phases.contains(.began), "no began phase: \(actions)")
        XCTAssertTrue(phases.contains(.changed), "no changed phase: \(actions)")
        XCTAssertTrue(phases.contains(.ended), "the ended phase must never be dropped: \(actions)")
        XCTAssertEqual(phases.filter { $0 == .ended }.count, 1, "exactly one session end: \(actions)")
    }

    func testEngineResetKeepsTwoFingerOptions() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(options)
        engine.reset()
        XCTAssertEqual(engine.twoFingerTrackingOptions, options)
    }

    func testEngineAxisLockFiltersTheMinorAxis() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(TrackpadTwoFingerOptions(axisLockEnabled: true))
        defer { engine.updateTwoFingerOptions(.disabled) }

        var actions: [TrackpadAction] = []
        for step in 0..<5 {
            let y = UInt16(200 + step * 40)
            actions += engine.process(report: report(id: 0, x: 100, y: y, scan: UInt16(step)), timestamp: Double(step) * 0.01)
            actions += engine.process(report: report(id: 1, x: 400, y: y, scan: UInt16(step)), timestamp: Double(step) * 0.01 + 0.001)
        }
        let scrolls = actions.compactMap { action -> InputPoint? in
            if case .scroll(let delta, _) = action { return delta }
            return nil
        }
        XCTAssertFalse(scrolls.isEmpty)
        XCTAssertTrue(scrolls.allSatisfy { $0.x == 0 }, "axis lock must drop the horizontal leak: \(scrolls)")
    }
}

// MARK: - Axis stickiness (same contact, horizontal then vertical)

extension TrackpadTwoFingerTrackTests {
    /// Reviewer's reproduction: a horizontal stroke followed by a vertical one
    /// inside the same contact. The whole-contact total kept answering
    /// "horizontal", so every vertical frame was filtered to `(0, 0)` and
    /// nothing scrolled until the fingers were lifted.
    func testAxisFollowsADirectionChangeInsideOneContact() {
        var track = TrackpadTwoFingerTrack(axisWindowFrames: 3)
        let options = TrackpadTwoFingerOptions(axisLockEnabled: true)

        var y: UInt16 = 200
        _ = track.consume(tick: tick(scan: 1, [(0, 100, y), (1, 400, y)]), options: options, timestamp: 0)
        // Horizontal stroke: 20 frames, 30 counts right each — long enough that a
        // whole-contact total would be permanently decisive on "horizontal".
        for index in 0..<20 {
            let x = UInt16(100 + (index + 1) * 30)
            _ = track.consume(
                tick: tick(scan: UInt16(2 + index), [(0, x, y), (1, UInt16(400 + (index + 1) * 30), y)]),
                options: options,
                timestamp: Double(index) * 0.01
            )
        }
        XCTAssertEqual(track.axis, .horizontal)

        // Vertical stroke in the same contact: the axis has to follow.
        for index in 0..<8 {
            y = UInt16(200 + (index + 1) * 30)
            _ = track.consume(
                tick: tick(scan: UInt16(40 + index), [(0, 700, y), (1, 1000, y)]),
                options: options,
                timestamp: 0.1 + Double(index) * 0.01
            )
        }
        XCTAssertEqual(track.axis, .vertical, "the axis must not stay latched on the first direction")
    }

    /// The reviewer's end-to-end symptom: the second stroke must reach the
    /// action stream instead of being swallowed as `scr(0,0)`. The horizontal
    /// run is 25 frames to a 6-frame vertical tail, so a whole-contact total
    /// would still call the contact "horizontal" and filter the tail to zero.
    func testEngineScrollsVerticallyAfterAHorizontalStrokeInOneContact() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(TrackpadTwoFingerOptions(axisLockEnabled: true))
        defer { engine.updateTwoFingerOptions(.disabled) }

        var actions: [TrackpadAction] = []
        var y: UInt16 = 200
        for step in 0..<25 {
            let x = UInt16(100 + step * 30)
            actions += engine.process(report: report(id: 0, x: x, y: y, scan: UInt16(step)), timestamp: Double(step) * 0.01)
            actions += engine.process(report: report(id: 1, x: UInt16(400 + step * 30), y: y, scan: UInt16(step)), timestamp: Double(step) * 0.01 + 0.001)
        }
        for step in 1...6 {
            y = UInt16(200 + step * 30)
            actions += engine.process(report: report(id: 0, x: UInt16(100 + 24 * 30), y: y, scan: UInt16(50 + step)), timestamp: 0.3 + Double(step) * 0.01)
            actions += engine.process(report: report(id: 1, x: UInt16(400 + 24 * 30), y: y, scan: UInt16(50 + step)), timestamp: 0.3 + Double(step) * 0.01 + 0.001)
        }

        let vertical = actions.compactMap { action -> InputPoint? in
            if case .scroll(let delta, _) = action, delta.y != 0 { return delta }
            return nil
        }
        XCTAssertFalse(vertical.isEmpty, "the vertical stroke must scroll, not be swallowed: \(actions)")
        XCTAssertTrue(vertical.allSatisfy { $0.x == 0 }, "axis lock still drops the cross axis: \(vertical)")
    }

    /// A straight diagonal is never decisive, so the axis stays nil and nothing
    /// is filtered.
    func testAxisWindowCanGoBackToAmbiguous() {
        var track = TrackpadTwoFingerTrack(axisWindowFrames: 2)
        let options = TrackpadTwoFingerOptions(axisLockEnabled: true)
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        _ = track.consume(tick: tick(scan: 2, [(0, 130, 200), (1, 430, 200)]), options: options, timestamp: 0.01)
        XCTAssertEqual(track.axis, .horizontal)
        // A diagonal step pulls the window back to undecided.
        _ = track.consume(tick: tick(scan: 3, [(0, 130, 230), (1, 430, 230)]), options: options, timestamp: 0.02)
        _ = track.consume(tick: tick(scan: 4, [(0, 160, 260), (1, 460, 260)]), options: options, timestamp: 0.03)
        XCTAssertNil(track.axis, "a diagonal window must unlock instead of staying latched")
    }

    func testAxisWindowDefaultsAndIsInjectable() {
        XCTAssertEqual(TrackpadTwoFingerTrack.defaultAxisWindowFrames, 6)
        XCTAssertEqual(TrackpadTwoFingerTrack(axisWindowFrames: 1).axisWindowFrames, 1)
        XCTAssertEqual(TrackpadTwoFingerTrack(axisWindowFrames: 0).axisWindowFrames, 1,
                       "a window of zero frames is clamped, not a crash")
    }
}

// MARK: - Per-frame rotation clamp (stalled scanTime split into 4 pieces)

extension TrackpadTwoFingerTrackTests {
    /// Reviewer's `SPLIT7` scenario: one contact at a stalled `scanTime`, split
    /// into four segments. `continuationDepth` caps the carry chain, so every
    /// segment after the first looks like a fresh closed frame while the pair
    /// ids stay identical — the angle of the last segment is then measured
    /// against a baseline from the very start of the contact, which is how the
    /// reviewer got 0.291 rad (~17°) of rotation that the fingers never made.
    func testStalledScanTimeSplitIntoFourSegmentsCannotFakeARotation() {
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001)
        let options = TrackpadTwoFingerOptions(rotationEnabled: true)
        var total = 0.0
        var changes: [Double] = []

        // Segment 1: accepted, this is the rotation baseline (angle 0).
        _ = track.consume(
            tick: makeTick(scan: 11, index: 1, partial: false, from: 0, to: 0.001,
                           contacts: [(0, 100, 200), (1, 500, 200)]),
            options: options,
            timestamp: 0.001
        )
        XCTAssertEqual(track.pairing, [0, 1])

        // Segments 2–4 are the split halves of the same physical contact. The
        // first is still a depth-0 continuation; from the second on, the caller
        // sees a "new" frame whose angle is 0.29 rad away from the baseline.
        let segments: [(UInt64, Bool, Double, Double)] = [
            (2, true, 0.000, 0.0973),
            (3, true, 0.0973, 0.1946),
            (4, false, 0.1946, 0.2919),
        ]
        for (index, partial, from, angle) in segments {
            let tick = makeTick(
                scan: 11,
                index: index,
                partial: partial,
                from: from,
                to: from + 0.001,
                contacts: [
                    (0, 100, 200),
                    (1, UInt16(500 + Int(cos(angle) * 200 - 200)), UInt16(200 + Int(sin(angle) * 200))),
                ],
                depth: index == 2 ? 0 : 1
            )
            if index != 4 {
                // Rejected before the geometry: only the baseline is recorded.
                XCTAssertEqual(track.consume(tick: tick, options: options, timestamp: tick.endedAt), [])
                continue
            }
            for signal in track.consume(tick: tick, options: options, timestamp: tick.endedAt) {
                if case .rotateChanged(let delta) = signal {
                    total += abs(delta)
                    changes.append(delta)
                }
            }
        }

        XCTAssertTrue(changes.isEmpty,
                      "a 0.29 rad jump across split segments is a discontinuity, not a rotation: \(changes)")
        XCTAssertEqual(total, 0)
        XCTAssertEqual(track.accumulatedRotation, 0)
    }

    func testPerFrameRotationClampIsInjectable() {
        XCTAssertEqual(TrackpadTwoFingerTrack.defaultMaximumRotationPerTick, 2.9 * Double.pi / 180, accuracy: 1e-12)
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001, maximumRotationPerTick: 0.001)
        let options = TrackpadTwoFingerOptions(rotationEnabled: true)
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        // A 0.1 rad step is far above the injected clamp: it must be dropped.
        let signals = track.consume(
            tick: tick(scan: 2, [(0, 100, 200), (1, UInt16(300 + Int(cos(0.1) * 200)), UInt16(200 + Int(sin(0.1) * 200)))]),
            options: options,
            timestamp: 0.01
        )
        XCTAssertEqual(signals.filter { if case .rotateChanged = $0 { return true }; return false }, [],
                       "a step above the clamp is a discontinuity, not a rotation: \(signals)")
    }
}
