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

    /// A two-contact pair centred on (900, 500), rotated by `angle` at radius
    /// `radius`. The pad reports integer counts, so a small angle needs a long
    /// lever arm to be representable at all (at radius 200 a 3° turn is less
    /// than one count of `y`).
    private func pair(
        angle: Double,
        radius: Double = 300,
        centre: (UInt16, UInt16) = (900, 500)
    ) -> [(UInt8, UInt16, UInt16)] {
        let dx = cos(angle) * radius
        let dy = sin(angle) * radius
        return [
            (0, UInt16(Double(centre.0) - dx), UInt16(Double(centre.1) - dy)),
            (1, UInt16(Double(centre.0) + dx), UInt16(Double(centre.1) + dy)),
        ]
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

    /// Reviewer's P1-甲: gating on the report-level count is not enough — the
    /// geometry used to come from the **resolved** set, which the empty-slot
    /// report empties, so the frame passed the gate and was then dropped anyway.
    /// This asserts the frame really produces geometry and drives the recognizer.
    func testEmptySlotFrameStillYieldsGeometryAndIsRecognised() {
        var builder = TrackpadFrameBuilder()
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001)
        let options = TrackpadTwoFingerOptions(rotationEnabled: true)
        let step = 4 * Double.pi / 180

        // Frame 1 (scan 20) is clean: a two-finger pair at angle 0.
        for (id, x, y) in pair(angle: 0) {
            _ = builder.append(report(id: id, x: x, y: y, scan: 20), timestamp: 0)
        }
        // Frame 2 (scan 21) rotates the pair, then closes with an empty-slot
        // report that overwrites finger 0.
        for (id, x, y) in pair(angle: step) {
            _ = builder.append(report(id: id, x: x, y: y, scan: 21), timestamp: 0.016)
        }
        _ = builder.append(report(id: 0, x: 0, y: 0, tip: false, confidence: false, scan: 21), timestamp: 0.018)
        // Frame 3 (scan 22) closes frame 2.
        let first = builder.append(report(id: 0, x: pair(angle: step)[0].1, y: pair(angle: step)[0].2, scan: 22), timestamp: 0.032).completedTick!
        let second = builder.append(report(id: 0, x: pair(angle: step)[0].1, y: pair(angle: step)[0].2, scan: 23), timestamp: 0.048).completedTick!

        XCTAssertEqual(first.contactCount, 1, "the resolved set lost finger 0")
        XCTAssertEqual(first.peakContactCount, 2, "but two fingers really were down")
        XCTAssertNil(first.firstTwoContactAngle, "the resolved set has no pair at all")

        // The report-level geometry is there, and it is what the recognizer uses.
        XCTAssertNotNil(first.peakPairAngle, "the report-level pair must still carry geometry")
        XCTAssertEqual(first.peakPairIDs?.0, 0)
        XCTAssertEqual(first.peakPairIDs?.1, 1)
        XCTAssertEqual(first.peakPairDistance ?? -1, 600, accuracy: 1)

        let beganSignals = track.consume(tick: first, options: options, timestamp: 0.032)
        XCTAssertEqual(beganSignals, [.rotateBegan], "the empty-slot frame still starts the session")
        XCTAssertEqual(track.pairing, [0, 1], "and its pair is the real two fingers")

        // The next frame repeats the same geometry: the track is alive and keeps
        // consuming frames that the resolved set cannot describe.
        XCTAssertEqual(track.consume(tick: second, options: options, timestamp: 0.048), [])
        XCTAssertEqual(track.pairing, [0, 1])
    }

    /// Reviewer's reproduction: finger 1 lands and lifts, finger 2 lands later in
    /// the **same** `scanTime`. One finger at a time is not a two-finger gesture,
    /// but `peakContactIDs` counted two ids and the "pair" spanned 90°, so the next
    /// real frame measured −0.348 rad (−20°) of rotation that never happened.
    func testSerialHandoffFrameIsRejectedAndStartsNoRotation() {
        var builder = TrackpadFrameBuilder()
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001)
        let options = TrackpadTwoFingerOptions(rotationEnabled: true)

        // scan 30: finger 1 down, then lifted; finger 2 down afterwards.
        _ = builder.append(report(id: 1, x: 600, y: 300, scan: 30), timestamp: 0)
        _ = builder.append(report(id: 1, x: 600, y: 300, tip: false, scan: 30), timestamp: 0.008)
        _ = builder.append(report(id: 2, x: 900, y: 600, scan: 30), timestamp: 0.016)
        let handoff = builder.append(report(id: 2, x: 900, y: 600, tip: false, scan: 30), timestamp: 0.024).completedTick
            ?? builder.diagnosticCaptureEndSnapshot()!

        XCTAssertEqual(handoff.peakContactCount, 2, "two ids were down somewhere in this tick")
        XCTAssertNil(handoff.peakPairIDs, "but never at the same time")
        XCTAssertNil(handoff.peakPairAngle)
        XCTAssertNil(handoff.peakPairDistance)
        XCTAssertNil(handoff.peakPairCentre)
        XCTAssertFalse(TrackpadTwoFingerTrack.isTwoFingerFrame(handoff),
                       "the gate must reject a serial hand-off")

        // And it must not seed a pair that the next real frame can rotate against.
        XCTAssertEqual(track.consume(tick: handoff, options: options, timestamp: 0.024), [])
        XCTAssertNil(track.pairing)
        XCTAssertFalse(track.rotationActive)
    }

    /// The fake rotation the reviewer measured, end to end: hand-off frame, then a
    /// genuine two-finger frame. The genuine frame must start the session rather
    /// than report −0.348 rad against a pair that never existed.
    func testHandoffFrameCannotProduceTheMeasuredFakeRotation() {
        var builder = TrackpadFrameBuilder()
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001)
        let options = TrackpadTwoFingerOptions(rotationEnabled: true)

        _ = builder.append(report(id: 1, x: 600, y: 300, scan: 40), timestamp: 0)
        _ = builder.append(report(id: 1, x: 600, y: 300, tip: false, scan: 40), timestamp: 0.008)
        _ = builder.append(report(id: 2, x: 900, y: 600, scan: 40), timestamp: 0.016)
        _ = builder.append(report(id: 2, x: 900, y: 600, tip: false, scan: 41), timestamp: 0.024)
        let handoff = builder.diagnosticCaptureEndSnapshot()!

        _ = track.consume(tick: handoff, options: options, timestamp: 0.024)

        // A genuine pair, at a completely different place and angle.
        _ = builder.append(report(id: 0, x: 100, y: 200, scan: 42), timestamp: 0.032)
        _ = builder.append(report(id: 1, x: 500, y: 200, scan: 42), timestamp: 0.033)
        let real = builder.append(report(id: 0, x: 100, y: 200, scan: 43), timestamp: 0.048).completedTick!
        let signals = track.consume(tick: real, options: options, timestamp: 0.048)

        XCTAssertEqual(signals, [.rotateBegan],
                       "the real frame starts the session; no rotation may be derived: \(signals)")
        XCTAssertEqual(track.pairing, [0, 1])
        XCTAssertEqual(track.accumulatedRotation, 0)
    }

    /// A lift followed by a new touch of the same id **within one tick** is not one
    /// presence either: the second down must not be paired with a finger that was
    /// already gone.
    func testReusedIDWithinOneTickOnlyCountsItsSecondTouch() {
        var builder = TrackpadFrameBuilder()
        _ = builder.append(report(id: 0, x: 100, y: 100, scan: 50), timestamp: 0)
        _ = builder.append(report(id: 0, x: 100, y: 100, tip: false, scan: 50), timestamp: 0.004)
        _ = builder.append(report(id: 0, x: 700, y: 400, scan: 50), timestamp: 0.008)
        _ = builder.append(report(id: 1, x: 800, y: 400, scan: 50), timestamp: 0.012)
        let tick = builder.diagnosticCaptureEndSnapshot()!
        XCTAssertNotNil(tick.peakPairIDs, "these two really were down together at the end")
        // The pair must be (id 0 at its **second** position, id 1).
        XCTAssertEqual(tick.peakPairDistance ?? -1, 100, accuracy: 0.001,
                       "the reused id's first position is 700 counts away and must not be used")
        XCTAssertEqual(tick.peakPairCentre, InputPoint(x: 750, y: 400))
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

    // MARK: - Centroid / axis on an empty-slot frame

    /// Reviewer's P1-2: `centroid` went through `resolve()`, so on a frame closed
    /// by an empty-slot report the two-finger midpoint jumped onto the surviving
    /// finger. That was enough to flip `axis` from vertical to horizontal and
    /// back, with a `(0, 0)` frame in between.
    func testEmptySlotFrameDoesNotFlipTheScrollAxis() {
        // The clean pair: two fingers stacked vertically, so the centroid moves
        // straight down and the axis is vertical.
        var track = TrackpadTwoFingerTrack(axisWindowFrames: 3)
        let options = TrackpadTwoFingerOptions(axisLockEnabled: true)

        var builder = TrackpadFrameBuilder()
        var y: UInt16 = 200
        _ = builder.append(report(id: 0, x: 100, y: y, scan: 1), timestamp: 0)
        _ = builder.append(report(id: 1, x: 200, y: y, scan: 1), timestamp: 0.001)
        _ = builder.append(report(id: 0, x: 100, y: y, scan: 2), timestamp: 0.016)
        _ = builder.append(report(id: 1, x: 200, y: y, scan: 2), timestamp: 0.017)
        let first = builder.append(report(id: 0, x: 100, y: y + 40, scan: 3), timestamp: 0.032).completedTick!
        _ = track.consume(tick: first, options: options, timestamp: 0.032)

        for step in 0..<4 {
            y = UInt16(UInt16(200) + UInt16((step + 2) * 40))
            _ = builder.append(report(id: 0, x: 100, y: y, scan: UInt16(4 + step)), timestamp: 0.032 + Double(step) * 0.016)
            _ = builder.append(report(id: 1, x: 200, y: y, scan: UInt16(4 + step)), timestamp: 0.033 + Double(step) * 0.016)
            // Every second frame is closed by an empty-slot report over finger 0.
            if step.isMultiple(of: 2) {
                _ = builder.append(report(id: 0, x: 0, y: 0, tip: false, confidence: false, scan: UInt16(4 + step)), timestamp: 0.034 + Double(step) * 0.016)
            }
            let next = builder.append(
                report(id: 0, x: 100, y: y, scan: UInt16(5 + step)),
                timestamp: 0.048 + Double(step) * 0.016
            ).completedTick!
            if next.contactCount != next.peakContactCount {
                // The empty-slot frame: its centroid must still be the pair
                // midpoint (150, y), not finger 1's position (200, y).
                XCTAssertEqual(next.centroid, InputPoint(x: 150, y: Double(y)),
                               "the centroid must follow the report-level pair")
            }
            _ = track.consume(tick: next, options: options, timestamp: 0.048 + Double(step) * 0.016)
        }

        XCTAssertEqual(track.axis, .vertical,
                       "a straight vertical stroke must not flip axis on empty-slot frames")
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

    /// The angular-rate bound is an **anomaly guard**, and its default is pinned by
    /// an exact literal: raising or lowering it has to break a test, because a value
    /// too low silences a genuine fast rotation and a value too high never fires.
    func testAngularRateBoundDefaultIsPinned() {
        XCTAssertEqual(TrackpadTwoFingerTrack.defaultMaximumRotationPerSecond, 400,
                       "400 rad/s ≈ 22918°/s: an anomaly guard, not a physical limit")
        let track = TrackpadTwoFingerTrack()
        XCTAssertEqual(track.maximumRotationPerSecond, 400)
        XCTAssertEqual(track.maximumRotationPerSecondInDegrees, 400 * 180 / Double.pi, accuracy: 1e-9)
        // A physically impossible hand speed still passes; only a broken timestamp fails.
        XCTAssertTrue(
            TrackpadTwoFingerTrack.isPlausibleStep(
                .pi / 2,
                isSplitFrame: false,
                elapsed: 1.0 / 120,
                maximumPerTick: 0.001,
                maximumPerSecond: TrackpadTwoFingerTrack.defaultMaximumRotationPerSecond
            ),
            "90° in 8 ms (≈6750°/s) is far-fetched but must not be dropped as an anomaly"
        )
        XCTAssertFalse(
            TrackpadTwoFingerTrack.isPlausibleStep(
                .pi / 2, isSplitFrame: false, elapsed: 0.00001,
                maximumPerTick: 0.001, maximumPerSecond: TrackpadTwoFingerTrack.defaultMaximumRotationPerSecond
            ),
            "a 10 µs delta is a broken timestamp, not a rotation"
        )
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


    /// P1-乙: turning both switches off mid-rotation used to reset the track
    /// silently, so the action stream stopped after `began` and a target app
    /// stayed in "rotating" state forever.
    func testTurningBothSwitchesOffMidRotationStillEndsTheSession() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(TrackpadTwoFingerOptions(rotationEnabled: true))
        let step = 8 * Double.pi / 180

        var actions: [TrackpadAction] = []
        for index in 0..<8 {
            for (id, x, y) in pair(angle: Double(index) * step) {
                _ = engine.process(
                    report: report(id: id, x: x, y: y, scan: UInt16(index * 2)),
                    timestamp: Double(index) * 0.016
                )
            }
            for (id, x, y) in pair(angle: Double(index) * step) {
                actions += engine.process(
                    report: report(id: id, x: x, y: y, scan: UInt16(index * 2 + 1)),
                    timestamp: Double(index) * 0.016 + 0.001
                )
            }
        }
        let phasesBefore = actions.compactMap { action -> GesturePhase? in
            if case .rotate(_, let phase) = action { return phase }
            return nil
        }
        XCTAssertTrue(phasesBefore.contains(.began), "\(actions)")

        // Both switches off, mid-session.
        let ended = engine.updateTwoFingerOptions(.disabled)
        let phases = ended.compactMap { action -> GesturePhase? in
            if case .rotate(_, let phase) = action { return phase }
            return nil
        }
        XCTAssertEqual(phases, [.ended],
                       "switching off mid-rotation must end the session exactly once: \(ended)")
        let gate = TrackpadActionGate(gesturesEnabled: true, rotationEnabled: true)
        let postable: [[TrackpadAction]] = ended.compactMap { gate.rotationPosts(for: $0) }
        XCTAssertEqual(postable.flatMap { $0 }.count, 1,
                       "and the ended action must actually reach the poster: \(ended)")
    }

    /// The full reset path has to close the session for the same reason.
    func testResetMidRotationStillEndsTheSession() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(TrackpadTwoFingerOptions(rotationEnabled: true))
        for scan in UInt16(1)...7 {
            for (id, x, y) in pair(angle: 0) {
                _ = engine.process(report: report(id: id, x: x, y: y, scan: scan), timestamp: Double(scan - 1) * 0.017)
            }
        }
        let ended = engine.reset()
        XCTAssertEqual(ended, [.rotate(0, .ended)], "\(ended)")
        XCTAssertEqual(engine.twoFingerTrackingOptions, TrackpadTwoFingerOptions(rotationEnabled: true))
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

    func testFourFingerLandingAndLiftCannotProduceTwoFingerRotation() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(TrackpadTwoFingerOptions(rotationEnabled: true))
        var actions: [TrackpadAction] = []
        var gestures: [TrackpadGesture] = []
        func send(_ contacts: [(UInt8, UInt16, UInt16)], scan: UInt16, at time: TimeInterval, tip: Bool = true) {
            for (id, x, y) in contacts {
                actions += engine.process(report: report(id: id, x: x, y: y, tip: tip, scan: scan), timestamp: time)
                if let gesture = engine.recognizedGestureThisReport { gestures.append(gesture) }
            }
        }

        send(pair(angle: 0), scan: 1, at: 0)
        send(pair(angle: 0.12), scan: 2, at: 0.016)
        send(pair(angle: 0.24), scan: 3, at: 0.032)
        let extra: [(UInt8, UInt16, UInt16)] = [(2, 700, 800), (3, 1100, 800)]
        send(extra, scan: 3, at: 0.034)
        send(pair(angle: 0.24) + extra, scan: 4, at: 0.048)
        send(extra, scan: 4, at: 0.050, tip: false)
        let actionsBeforeTail = actions.count
        for scan in UInt16(5)...12 {
            send(pair(angle: 0.24 + Double(scan - 5) * 0.12), scan: scan, at: Double(scan - 1) * 0.016)
        }
        send(pair(angle: 1.08), scan: 13, at: 0.192, tip: false)

        XCTAssertFalse(gestures.contains(.twoFingerRotate), "\(gestures)")
        XCTAssertFalse(actions.contains { if case .rotate = $0 { return true }; return false }, "\(actions)")
        XCTAssertEqual(actions.count, actionsBeforeTail, "lifting back to two fingers must not restart recognition")
    }

    func testAddingAThirdFingerEndsAnActiveRotation() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(TrackpadTwoFingerOptions(rotationEnabled: true))
        func sendPair(scan: UInt16, at time: TimeInterval, tip: Bool = true) -> [TrackpadAction] {
            pair(angle: 0).flatMap { id, x, y in
                engine.process(report: report(id: id, x: x, y: y, tip: tip, scan: scan), timestamp: time)
            }
        }

        let initial = (UInt16(1)...7).flatMap { sendPair(scan: $0, at: Double($0 - 1) * 0.017) }
        XCTAssertEqual(initial, [.rotate(0, .began)])
        let thirdDown = engine.process(report: report(id: 2, x: 900, y: 800, scan: 8), timestamp: 0.110)
        XCTAssertEqual(thirdDown, [.rotate(0, .ended)])
        _ = engine.process(report: report(id: 2, x: 900, y: 800, tip: false, scan: 8), timestamp: 0.112)
        let remaining = (UInt16(9)...15).flatMap { sendPair(scan: $0, at: 0.12 + Double($0 - 9) * 0.017) }
        XCTAssertEqual(remaining, [])
        _ = sendPair(scan: 16, at: 0.23, tip: false)

        let next = (UInt16(17)...23).flatMap { sendPair(scan: $0, at: 0.25 + Double($0 - 17) * 0.017) }
        XCTAssertEqual(next, [.rotate(0, .began)])
    }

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
        // The first closed frame seeds the angle while the pair settles.
        actions += engine.process(report: report(id: 0, x: 100, y: 200, scan: 2), timestamp: 0.01)
        XCTAssertNil(engine.recognizedGestureThisReport)
        actions += engine.process(report: report(id: 1, x: 100, y: 100, scan: 2), timestamp: 0.011)
        XCTAssertEqual(actions, [])
        for scan in UInt16(3)...5 {
            let timestamp = Double(scan - 1) * 0.021
            actions += engine.process(report: report(id: 0, x: 100, y: 200, scan: scan), timestamp: timestamp)
            actions += engine.process(report: report(id: 1, x: 100, y: 100, scan: scan), timestamp: timestamp + 0.001)
        }
        // The settled pair rotates in frame 6. Closing it produces changed.
        actions += engine.process(report: report(id: 0, x: 100, y: 200, scan: 6), timestamp: 0.09)
        actions += engine.process(report: report(id: 1, x: 104, y: 100, scan: 6), timestamp: 0.091)
        actions += engine.process(report: report(id: 0, x: 100, y: 200, scan: 7), timestamp: 0.10)
        XCTAssertEqual(engine.recognizedGestureThisReport, .twoFingerRotate)
        // Lifting a finger ends the contact: that has to produce ended.
        actions += engine.process(report: report(id: 0, x: 100, y: 200, tip: false, scan: 7), timestamp: 0.11)
        actions += engine.process(report: report(id: 1, x: 104, y: 100, tip: false, scan: 7), timestamp: 0.111)

        let phases = actions.compactMap { action -> GesturePhase? in
            if case .rotate(_, let phase) = action { return phase }
            return nil
        }
        XCTAssertTrue(phases.contains(.began), "no began phase: \(actions)")
        XCTAssertTrue(phases.contains(.changed), "no changed phase: \(actions)")
        XCTAssertTrue(phases.contains(.ended), "the ended phase must never be dropped: \(actions)")
        XCTAssertEqual(phases.filter { $0 == .ended }.count, 1, "exactly one session end: \(actions)")
    }

    /// With every option off the recognizer still consumes frames, so enabling a
    /// switch at runtime does not start from a stale pair and report a jump that
    /// never happened.
    ///
    /// The discriminating case: the pair stays at one angle while disabled, and
    /// the first enabled frame is at that **same** angle. A warm baseline means
    /// zero delta, so the only thing that may appear is `.rotateBegan`. If the
    /// pair had not been warmed, the first enabled frame would jump from a
    /// non-existent/older angle and the dead zone would let a `.changed` through.
    func testDisabledFramesStillWarmThePairSoRuntimeEnableDoesNotJump() {
        var engine = TrackpadGestureEngine()
        var actions: [TrackpadAction] = []
        for index in 0..<6 {
            for (id, x, y) in pair(angle: 0) {
                actions += engine.process(
                    report: report(id: id, x: x, y: y, scan: UInt16(index * 2)),
                    timestamp: Double(index) * 0.016
                )
            }
            for (id, x, y) in pair(angle: 0) {
                actions += engine.process(
                    report: report(id: id, x: x, y: y, scan: UInt16(index * 2 + 1)),
                    timestamp: Double(index) * 0.016 + 0.001
                )
            }
        }
        XCTAssertFalse(actions.contains { if case .rotate = $0 { return true }; return false },
                       "nothing may be emitted while the switches are off: \(actions)")

        engine.updateTwoFingerOptions(TrackpadTwoFingerOptions(rotationEnabled: true))
        defer { engine.updateTwoFingerOptions(.disabled) }
        var after: [TrackpadAction] = []
        for index in 6..<8 {
            for (id, x, y) in pair(angle: 0) {
                after += engine.process(
                    report: report(id: id, x: x, y: y, scan: UInt16(index * 2)),
                    timestamp: Double(index) * 0.016
                )
            }
            for (id, x, y) in pair(angle: 0) {
                after += engine.process(
                    report: report(id: id, x: x, y: y, scan: UInt16(index * 2 + 1)),
                    timestamp: Double(index) * 0.016 + 0.001
                )
            }
        }
        let phases = after.compactMap { action -> GesturePhase? in
            if case .rotate(_, let phase) = action { return phase }
            return nil
        }
        XCTAssertEqual(phases, [.began],
                       "the baseline was warm and the angle never changed: \(after)")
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

    /// The per-frame magnitude clamp is **conditional**: only a split frame is
    /// bounded by magnitude, because only its baseline can be older than one
    /// frame period. A normal frame with the same injected clamp must go through.
    func testPerFrameRotationClampAppliesOnlyToSplitFrames() {
        XCTAssertEqual(TrackpadTwoFingerTrack.defaultMaximumRotationPerTick, 2.9 * Double.pi / 180, accuracy: 1e-12)
        let options = TrackpadTwoFingerOptions(rotationEnabled: true)
        let step = 8 * Double.pi / 180

        // A normal frame: an injected 0.001 rad clamp must not silence it.
        var track = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001, maximumRotationPerTick: 0.001)
        _ = track.consume(tick: tick(scan: 1, pair(angle: 0)), options: options, timestamp: 0)
        let normal = track.consume(tick: tick(scan: 2, pair(angle: step)), options: options, timestamp: 0.016)
        XCTAssertTrue(normal.contains { if case .rotateChanged = $0 { return true }; return false },
                      "a normal frame is never clamped by magnitude: \(normal)")

        // The same step on a split frame is dropped and rebased.
        var split = TrackpadTwoFingerTrack(rotationDeadZone: 0.0001, maximumRotationPerTick: 0.001)
        _ = split.consume(
            tick: makeTick(scan: 10, index: 1, partial: false, from: 0, to: 0.001, contacts: pair(angle: 0)),
            options: options,
            timestamp: 0.001
        )
        let splitTick = makeTick(scan: 10, index: 2, partial: false, from: 0.002, to: 0.003,
                                 contacts: pair(angle: step), depth: 1)
        XCTAssertEqual(split.consume(tick: splitTick, options: options, timestamp: 0.003), [],
                       "a split frame's oversized jump is a discontinuity")
    }

    func testFastRealRotationIsNotSilencedByTheConditionalClamp() {
        let options = TrackpadTwoFingerOptions(rotationEnabled: true)
        for degreesPerFrame in [3.0, 3.5, 5.0, 8.0] {
            var track = TrackpadTwoFingerTrack()
            var reported = 0.0
            let steps = 12
            let step = degreesPerFrame * Double.pi / 180
            for index in 0..<steps {
                let signals = track.consume(
                    tick: tick(scan: UInt16(100 + index), pair(angle: Double(index) * step)),
                    options: options,
                    timestamp: Double(index) * 0.0166
                )
                for signal in signals {
                    if case .rotateChanged(let delta) = signal { reported += abs(delta) }
                }
            }
            let expected = Double(steps - 1) * step
            XCTAssertGreaterThan(reported, expected * 0.85,
                                 "\(degreesPerFrame)°/frame must not be silenced: reported \(reported) of \(expected)")
            XCTAssertEqual(track.accumulatedRotation, reported, accuracy: 1e-9)
        }
    }

    /// P1-丁: a stroke hovering right at `axisLockRatio` used to flip the axis
    /// every frame, which flashed the cross axis on and off (measured 4 drop-outs
    /// in 10 frames). With hysteresis the lock has to survive.
    func testAxisLockDoesNotFlickerAtTheRatioBoundary() {
        var track = TrackpadTwoFingerTrack(axisWindowFrames: 2)
        let options = TrackpadTwoFingerOptions(axisLockEnabled: true)
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)

        var flips = 0
        var previous = track.axis
        var x: UInt16 = 100
        var y: UInt16 = 200
        for index in 0..<10 {
            // dx = 6 every frame, dy alternating 1/2/1/2 … sits exactly on the 4× boundary.
            x = UInt16(Int(x) + 6)
            y = UInt16(Int(y) + (index.isMultiple(of: 2) ? 1 : 2))
            _ = track.consume(
                tick: tick(scan: UInt16(2 + index), [(0, x, y), (1, UInt16(Int(x) + 300), y)]),
                options: options,
                timestamp: Double(index + 1) * 0.01
            )
            if track.axis != previous { flips += 1 }
            previous = track.axis
        }
        XCTAssertEqual(track.axis, .horizontal, "a 6:1…2 stroke is decisively horizontal")
        XCTAssertLessThanOrEqual(flips, 1, "the axis must not flip frame to frame, saw \(flips)")
    }

    func testAxisReleaseRatioIsClampedBelowTheLockRatio() {
        XCTAssertEqual(TrackpadTwoFingerTrack.defaultAxisReleaseRatio, 3)
        XCTAssertEqual(TrackpadTwoFingerTrack(axisLockRatio: 2, axisReleaseRatio: 5).axisReleaseRatio, 2,
                       "a release ratio above the lock ratio would make the lock unloseable")
    }
}
