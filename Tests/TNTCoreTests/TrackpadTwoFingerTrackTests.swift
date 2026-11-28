import XCTest
@testable import TNTCore

final class TrackpadTwoFingerTrackTests: XCTestCase {
    private func report(
        id: UInt8,
        x: UInt16,
        y: UInt16,
        tip: Bool = true,
        scan: UInt16,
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

    /// Builds a closed tick from a list of contacts in one `scanTime`.
    private func tick(
        scan: UInt16,
        _ contacts: [(UInt8, UInt16, UInt16)]
    ) -> TrackpadTick {
        var builder = TrackpadFrameBuilder()
        for (id, x, y) in contacts {
            _ = builder.append(report(id: id, x: x, y: y, scan: scan), timestamp: 0)
        }
        return builder.diagnosticCaptureEndSnapshot()!
    }

    private let options = TrackpadTwoFingerOptions(
        rotationEnabled: true,
        smartZoomEnabled: true,
        axisLockEnabled: true
    )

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

    func testThreeFingerTickIsRejected() {
        var track = TrackpadTwoFingerTrack()
        let three = tick(scan: 1, [(0, 100, 200), (1, 400, 200), (2, 700, 200)])
        XCTAssertEqual(track.consume(tick: three, options: options, timestamp: 0), [])
        XCTAssertNil(track.pairing)
    }

    // MARK: - Rotation

    func testRotationIsReportedForAContinuousPair() {
        var track = TrackpadTwoFingerTrack()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        // Same ids, rotated: second finger moves up.
        let signals = track.consume(
            tick: tick(scan: 2, [(0, 100, 200), (1, 300, 100)]),
            options: options,
            timestamp: 0.01
        )
        XCTAssertEqual(signals.count, 1)
        guard case .rotate(let delta) = signals[0] else { return XCTFail("expected rotate, got \(signals)") }
        XCTAssertLessThan(delta, 0, "the vector turned counter-clockwise in flipped pad coordinates")
        XCTAssertNotEqual(track.accumulatedRotation, 0)
    }

    func testRotationIsSilentWhileDisabled() {
        var track = TrackpadTwoFingerTrack()
        let off = TrackpadTwoFingerOptions()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: off, timestamp: 0)
        let signals = track.consume(
            tick: tick(scan: 2, [(0, 100, 200), (1, 300, 100)]),
            options: off,
            timestamp: 0.01
        )
        XCTAssertEqual(signals, [], "rotation must stay off by default")
        XCTAssertNotNil(track.angle, "but the angle is still measured for diagnostics")
    }

    /// Reviewer's measured trap: after a lift, a new finger takes over the same
    /// id, so a naive "compare angles" recognizer reports ~0.245 rad of rotation
    /// that never happened.
    func testPairIdentityChangeResetsTheRotationBaseline() {
        var track = TrackpadTwoFingerTrack()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (3, 500, 200)]), options: options, timestamp: 0)
        // Finger 0 lifts; another finger takes id 1 while id 3 stays.
        let signals = track.consume(
            tick: tick(scan: 2, [(1, 100, 300), (3, 500, 200)]),
            options: options,
            timestamp: 0.01
        )
        XCTAssertTrue(signals.contains(.rotateEnded), "a new pair ends the old rotation, no fake delta")
        XCTAssertFalse(signals.contains { if case .rotate = $0 { return true }; return false },
                       "no rotation may be derived across a pair identity change")
        XCTAssertEqual(track.pairing, [1, 3])
        XCTAssertEqual(track.accumulatedRotation, 0)
    }

    func testRotationWrappedAcrossPiIsNotAFullTurn() {
        XCTAssertEqual(TrackpadTwoFingerTrack.normalized(3.14), 3.14, accuracy: 1e-9)
        // Just under +π to just over -π is a small step, not a full circle.
        let small = TrackpadTwoFingerTrack.normalized(-3.13 - 3.14)
        XCTAssertEqual(small, 2 * Double.pi - 6.27, accuracy: 1e-9)
        XCTAssertLessThan(abs(small), 0.05)
    }

    // MARK: - Dedupe

    /// Same physical frame split by `Limits`: the second half is `isComplete`
    /// but must not fire a second time, and `isContinuationOf` now also needs the
    /// time and index conditions that a real rollover satisfies.
    /// Same physical frame split by `Limits`: the tail tick is `isComplete` but
    /// must not fire a second time, and `isContinuationOf` now also needs the
    /// time and index conditions that a real rollover satisfies.
    /// One physical contact that `Limits` splits: the tail tick is `isComplete`
    /// **and** carries a rotated pair, so only the continuation check stops it
    /// from firing a second rotation.
    func testSplitFrameTailDoesNotFireASecondRotation() {
        var builder = TrackpadFrameBuilder(limits: .init(maximumSamplesPerTick: 2, maximumTickDuration: 10))
        var track = TrackpadTwoFingerTrack()

        // Frame 40 closes into a complete baseline tick.
        _ = builder.append(report(id: 0, x: 100, y: 200, scan: 40), timestamp: 0)
        _ = builder.append(report(id: 1, x: 400, y: 200, scan: 40), timestamp: 0.001)
        let baseline = builder.append(report(id: 0, x: 100, y: 200, scan: 41), timestamp: 0.002).completedTick!
        XCTAssertTrue(baseline.isComplete)
        XCTAssertEqual(track.consume(tick: baseline, options: options, timestamp: 0.002), [])
        XCTAssertEqual(track.pairing, [0, 1])

        // Frame 41 holds the rotated pair; its third report exceeds the sample
        // cap, so Limits truncates it and hands the contacts over.
        _ = builder.append(report(id: 1, x: 300, y: 100, scan: 41), timestamp: 0.003)
        let head = builder.append(report(id: 0, x: 100, y: 200, scan: 41), timestamp: 0.004).completedTick!
        XCTAssertTrue(head.isPartial)
        XCTAssertFalse(head.isComplete)
        XCTAssertEqual(track.consume(tick: head, options: options, timestamp: 0.004), [])

        // The carried tail is complete and holds a rotated pair: gating only on
        // `isComplete` would fire a second rotation here.
        let tail = builder.append(report(id: 1, x: 300, y: 100, scan: 42), timestamp: 0.005).completedTick!
        XCTAssertTrue(tail.isComplete)
        XCTAssertEqual(tail.scanTime, 41)
        XCTAssertEqual(tail.activeContactIDs, [0, 1])
        XCTAssertTrue(tail.isContinuationOf(head),
                      "same scanTime, immediate successor, truncated predecessor, small gap")
        XCTAssertEqual(track.consume(tick: tail, options: options, timestamp: 0.005), [],
                       "the tail of one physical contact must not fire a rotation")
        XCTAssertEqual(track.pairing, [0, 1])
    }

    /// A continuation whose contacts are **not** the same pair must not be
    /// swallowed: the pair change has to surface as `rotateEnded`, otherwise a
    /// carried-over frame would silently inherit the old rotation baseline.
    /// A continuation whose contacts are **not** the same pair must not be
    /// swallowed: the pair change has to surface as `rotateEnded`, otherwise a
    /// carried-over frame would silently inherit the old rotation baseline.
    func testContinuationWithADifferentPairStillEndsTheOldRotation() {
        var track = TrackpadTwoFingerTrack()
        // Establish a pair [0, 3].
        _ = track.consume(
            tick: makeTick(scan: 60, index: 1, partial: false, from: 0, to: 0.001,
                           contacts: [(0, 100, 200), (3, 400, 200)]),
            options: options,
            timestamp: 0.001
        )
        XCTAssertEqual(track.pairing, [0, 3])

        // A truncated head of the same contact, then the carried tail whose pair
        // has changed (id 0 lifted, id 5 down).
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

    /// Builds a tick directly so a test can describe a split frame without
    /// driving the builder through a sequence of rollovers.
    private func makeTick(
        scan: UInt16,
        index: UInt64,
        partial: Bool,
        from start: TimeInterval,
        to end: TimeInterval,
        contacts: [(UInt8, UInt16, UInt16)]
    ) -> TrackpadTick {
        let samples = contacts.enumerated().map { offset, contact -> TrackpadContactSample in
            let (id, x, y) = contact
            var bytes = [UInt8](repeating: 0, count: 8)
            bytes[0] = 2
            bytes[1] = id << 4 | 0x03
            bytes[2] = UInt8(x & 0xFF)
            bytes[3] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
            bytes[4] = UInt8(y >> 4)
            bytes[5] = UInt8(scan & 0xFF)
            bytes[6] = UInt8(scan >> 8)
            bytes[7] = 2
            let report = bytes.withUnsafeBufferPointer {
                TouchpadReport(bytes: $0.baseAddress!, count: $0.count)!
            }
            return TrackpadContactSample(
                report: report,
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
            continuationDepth: partial ? 0 : 1
        )
    }

    // MARK: - Axis lock

    func testAxisLockEmitsOnlyWhenDecisive() {
        var track = TrackpadTwoFingerTrack()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        // Purely vertical movement: the vertical axis wins immediately.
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

    // MARK: - Pinch centre

    func testPinchCenterIsThePairMidpoint() {
        var track = TrackpadTwoFingerTrack()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 600)]), options: options, timestamp: 0)
        XCTAssertEqual(track.pinchCenter, InputPoint(x: 250, y: 400))
        _ = track.consume(tick: tick(scan: 2, [(0, 200, 300), (1, 500, 700)]), options: options, timestamp: 0.01)
        XCTAssertEqual(track.pinchCenter, InputPoint(x: 350, y: 500))
    }

    // MARK: - Smart Zoom

    func testSmartZoomRequiresTwoTapstaysOffByDefaultAndFiresWhenEnabled() {
        // Off by default: two two-finger taps must produce nothing.
        var offTrack = TrackpadTwoFingerTrack()
        let off = TrackpadTwoFingerOptions()
        _ = offTrack.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: off, timestamp: 0)
        XCTAssertEqual(offTrack.endContact(timestamp: 0.1, options: off), [])
        _ = offTrack.consume(tick: tick(scan: 2, [(0, 100, 200), (1, 400, 200)]), options: off, timestamp: 0.2)
        XCTAssertEqual(offTrack.endContact(timestamp: 0.25, options: off), [])

        // Enabled: the second short tap within the interval is a Smart Zoom.
        var track = TrackpadTwoFingerTrack()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        XCTAssertEqual(track.endContact(timestamp: 0.1, options: options), [.rotateEnded])
        _ = track.consume(tick: tick(scan: 2, [(0, 102, 200), (1, 402, 200)]), options: options, timestamp: 0.2)
        let signals = track.endContact(timestamp: 0.25, options: options)
        XCTAssertTrue(signals.contains(.smartZoom), "\(signals)")
    }

    func testSlowSecondTapDoesNotSmartZoom() {
        var track = TrackpadTwoFingerTrack()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        _ = track.endContact(timestamp: 0.1, options: options)
        _ = track.consume(tick: tick(scan: 2, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 1.0)
        let signals = track.endContact(timestamp: 1.05, options: options)
        XCTAssertFalse(signals.contains(.smartZoom), "\(signals)")
    }

    func testDraggedTwoFingerContactIsNotATap() {
        var track = TrackpadTwoFingerTrack()
        _ = track.consume(tick: tick(scan: 1, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0)
        // Move far: this contact is a drag, not the first tap of a Smart Zoom.
        _ = track.consume(tick: tick(scan: 2, [(0, 100, 900), (1, 400, 900)]), options: options, timestamp: 0.02)
        _ = track.endContact(timestamp: 0.1, options: options)
        _ = track.consume(tick: tick(scan: 3, [(0, 100, 200), (1, 400, 200)]), options: options, timestamp: 0.2)
        let signals = track.endContact(timestamp: 0.25, options: options)
        XCTAssertFalse(signals.contains(.smartZoom), "\(signals)")
    }

    // MARK: - Engine wiring

    /// The engine's default configuration must be byte-identical to before: no
    /// rotate / smartZoom / axis-lock action may appear while the options are off.
    func testEngineEmitsNoS2ActionsWhileTheOptionsAreOff() {
        var engine = TrackpadGestureEngine()
        var actions: [TrackpadAction] = []
        // Two fingers scrolling, then rotating: with S2 disabled this is the
        // shipped scroll stream and nothing else.
        for step in 0..<6 {
            let y = UInt16(200 + step * 30)
            actions += engine.process(report: report(id: 0, x: 100, y: y, scan: UInt16(step)), timestamp: Double(step) * 0.01)
            actions += engine.process(report: report(id: 1, x: 400, y: y, scan: UInt16(step)), timestamp: Double(step) * 0.01 + 0.001)
        }
        // A new frame closes the last tick.
        _ = engine.process(report: report(id: 0, x: 100, y: 200, scan: 90), timestamp: 0.1)
        XCTAssertFalse(actions.contains { if case .rotate = $0 { return true }; return false })
        XCTAssertFalse(actions.contains { if case .smartZoom = $0 { return true }; return false })
        XCTAssertFalse(actions.contains { if case .scrollAxisLock = $0 { return true }; return false })
        XCTAssertTrue(actions.contains { if case .scroll = $0 { return true }; return false })
    }

    func testEngineReportsRotationWhenEnabled() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(options)
        defer { engine.updateTwoFingerOptions(.disabled) }

        _ = engine.process(report: report(id: 0, x: 100, y: 200, scan: 1), timestamp: 0)
        _ = engine.process(report: report(id: 1, x: 400, y: 200, scan: 1), timestamp: 0.001)
        // Close tick 1 and open tick 2 in one report.
        let closing = engine.process(report: report(id: 0, x: 100, y: 200, scan: 2), timestamp: 0.01)
        XCTAssertEqual(closing.filter { if case .rotate = $0 { return true }; return false }, [],
                       "the first tick only establishes the baseline")

        // tick 2: same pair, rotated.
        _ = engine.process(report: report(id: 1, x: 300, y: 100, scan: 2), timestamp: 0.011)
        let rotating = engine.process(report: report(id: 0, x: 100, y: 200, scan: 3), timestamp: 0.02)
        let rotates = rotating.compactMap { action -> Double? in
            if case .rotate(let delta) = action { return delta }
            return nil
        }
        XCTAssertEqual(rotates.count, 1, "\(rotating)")
        XCTAssertNotEqual(rotates.first, 0)
    }

    func testEngineSmartZoomFiresOnTheSecondTwoFingerTapWhenEnabled() {
        var engine = TrackpadGestureEngine()
        engine.updateTwoFingerOptions(TrackpadTwoFingerOptions(smartZoomEnabled: true))
        defer { engine.updateTwoFingerOptions(.disabled) }

        func tap(scan: UInt16, at time: Double) -> [TrackpadAction] {
            var actions: [TrackpadAction] = []
            actions += engine.process(report: report(id: 0, x: 100, y: 200, scan: scan), timestamp: time)
            actions += engine.process(report: report(id: 1, x: 400, y: 200, scan: scan), timestamp: time + 0.001)
            actions += engine.process(report: report(id: 0, x: 100, y: 200, tip: false, scan: scan), timestamp: time + 0.002)
            actions += engine.process(report: report(id: 1, x: 400, y: 200, tip: false, scan: scan), timestamp: time + 0.003)
            return actions
        }

        XCTAssertFalse(tap(scan: 1, at: 0).contains(.smartZoom), "one tap is not a Smart Zoom")
        XCTAssertTrue(tap(scan: 2, at: 0.2).contains(.smartZoom), "the second tap within the window is")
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
