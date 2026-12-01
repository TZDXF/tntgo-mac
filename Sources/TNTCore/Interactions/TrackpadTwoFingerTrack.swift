import Foundation

/// Options for the two-finger geometry track added in S2.
///
/// Both ship **off**: the pad's real geometry is still unmeasured (`ScanTime`'s
/// unit declaration is invalid in the descriptor and S0 has no capture yet), so
/// nothing here may change behavior until those numbers land.
public struct TrackpadTwoFingerOptions: Equatable, Sendable {
    /// Two-finger rotation. Needs a private Quartz field that has not been
    /// verified on this macOS yet; while disabled the track still measures the
    /// angle (diagnostics only) and emits nothing.
    public var rotationEnabled: Bool
    /// Lock scrolling to the dominant axis once the stroke is clearly one
    /// direction, so a diagonal drag does not leak into the other axis.
    public var axisLockEnabled: Bool

    public init(rotationEnabled: Bool = false, axisLockEnabled: Bool = false) {
        self.rotationEnabled = rotationEnabled
        self.axisLockEnabled = axisLockEnabled
    }

    public static let disabled = TrackpadTwoFingerOptions()
}

public enum TrackpadTwoFingerAxis: Equatable, Sendable {
    case horizontal
    case vertical
}

/// What the two-finger track can report. Deliberately separate from
/// `TrackpadAction`: only rotation reaches the event poster, and only when the
/// caller opted in.
public enum TrackpadTwoFingerSignal: Equatable, Sendable {
    /// Rotation started: a two-finger pair was established and the recognizer
    /// now owns a rotation session. Sent once per pair.
    case rotateBegan
    /// Accumulated rotation for this tick in radians, positive counter-clockwise
    /// in pad coordinates. Only emitted once the pending angle clears the dead
    /// zone, so static fingers never post.
    case rotateChanged(delta: Double)
    /// The rotating pair changed identity or left the pad. Sent once per session
    /// and **always**, with no value, so a target app never stays "rotating".
    case rotateEnded
    /// The dominant scroll axis changed.
    case axisLock(TrackpadTwoFingerAxis)
}

/// Consumes **closed** `TrackpadTick` and derives two-finger geometry.
///
/// Every gate lives here, in one place, so no caller can skip it:
///
/// 1. `isComplete` — a limit-truncated tick (`isPartial`) or the still-open
///    `currentTick` never counts.
/// 2. **Two fingers, measured at report level** (`peakContactCount == 2`).
///    The resolved `contactCount` under-counts whenever the device closes a
///    frame with an empty-slot report (`id=0 & tip=0`), and a real two-finger
///    frame would then be dropped, making the whole feature intermittent.
///    Three or more fingers are rejected outright. This gate is **redundant
///    protection**, not a load-bearing check: `firstTwoContactAngle` already
///    returns `nil` unless the resolved set has exactly two contacts. It is
///    kept so the rejection reason is explicit and so a three-finger frame can
///    never reach the axis/rotation accounting even if the geometry getter
///    changes.
/// 3. Dedupe by `scanTime`: `Limits` can split one physical contact into two
///    ticks sharing a `scanTime`, and the second half must not fire again.
///    `continuationDepth` caps the carry chain at one, so a stalled `scanTime`
///    split into three or more pieces looks like a new contact from the third
///    piece on; that is caught separately by `maximumRotationPerTick`.
/// 4. Pair continuity: the two contact ids must match the previous tick,
///    otherwise the rotation session ends. `id` reuse after a lift silently
///    pairs one finger with a different one, which measured ~0.245 rad of fake
///    rotation.
///
/// **Geometry must be read only through `consume(tick:options:timestamp:)`.**
/// Never take `engine.lastCompletedTick`, `TrackpadTick.firstTwoContactAngle`,
/// `centroid` or `TrackpadTwoFingerTrack.angle` straight from a caller: those
/// are the raw measurements, and skipping this type skips every gate above
/// (truncated frames, three-finger frames, split-frame duplication, and the
/// per-frame rotation clamp). The whole point of this type is that the gates
/// live in one place no caller can bypass.
public struct TrackpadTwoFingerTrack: Sendable {
    private struct Pair {
        let ids: Set<UInt8>
        let angle: Double
    }

    /// The two contact ids of the current pair, when one is active.
    public private(set) var pairing: Set<UInt8>?
    /// Angle of the current pair in the last accepted tick.
    public private(set) var angle: Double?
    /// Dominant axis over the recent window, or `nil` when it is not decisive.
    public private(set) var axis: TrackpadTwoFingerAxis?
    /// Total rotation reported since the pair was first seen.
    public private(set) var accumulatedRotation: Double = 0
    /// Whether a rotation session is open, i.e. `.rotateBegan` was sent and
    /// `.rotateEnded` has not been sent yet.
    public private(set) var rotationActive = false

    /// One axis must carry this many times the other's travel to lock.
    public let axisLockRatio: Double
    /// Once locked, the other axis must beat this **lower** ratio to break the
    /// lock.
    ///
    /// Without hysteresis a stroke that sits right on `axisLockRatio` flips the
    /// axis every frame: `dx = 6, dy = 1…2` alternates between "6 > 4·1" (lock)
    /// and "6 < 4·2" (unlock), and the reviewer measured four drop-outs of the
    /// cross axis in ten frames — a visible diagonal jitter on hardware.
    public let axisReleaseRatio: Double
    /// Angle the pending rotation has to reach before an event is emitted.
    ///
    /// Apple's trackpads dead-zone rotation at roughly 2–3°; without this a
    /// single-count jitter produces a 0.005 rad event and the gesture shakes.
    public let rotationDeadZone: Double

    private var lastClosedTick: TrackpadTick?
    /// Arrival time of the last tick handed to `consume`, used for the angular
    /// rate sanity bound.
    private var lastTimestamp: TimeInterval?
    private var pair: Pair?
    private var pairStartedAt: TimeInterval = 0
    private var pendingRotation: Double = 0
    private var previousCentroid: InputPoint?
    /// Recent per-frame centroid deltas, oldest first, capped at
    /// `axisWindowFrames`. Replacing the whole-contact total is what stops the
    /// axis from latching on the first direction of a contact.
    private var recentDeltas: [InputPoint] = []

    /// Number of recent frames the axis decision looks at.
    ///
    /// A whole-contact total would stay stuck on the first direction: a
    /// horizontal stroke followed by a vertical one kept reporting the
    /// horizontal axis and swallowed the vertical scroll as `(0, 0)`. A short
    /// window forgets the old direction, and a reversal cancels the sums so the
    /// axis goes back to "ambiguous" instead of latching.
    public let axisWindowFrames: Int
    /// Largest rotation a **split** frame may contribute.
    ///
    /// `continuationDepth` caps the carried chain at one, so a stalled `scanTime`
    /// split into three or more pieces makes the third piece look like a new
    /// contact; the reviewer measured 0.291 rad (~17°) of fake rotation across
    /// such a contact. A split frame's jump that large is not a rotation, it is
    /// a discontinuity, so it rebases instead of being reported. Normal frames
    /// are exempt, otherwise a fast rotation would go silent.
    public let maximumRotationPerTick: Double
    /// Angular-rate sanity bound in radians per second, applied to every frame.
    ///
    /// Conditional magnitude clamping alone cannot catch a bogus timestamp, and
    /// the rate is the honest physical quantity anyway.
    public let maximumRotationPerSecond: Double

    public init(
        axisLockRatio: Double = 4,
        axisReleaseRatio: Double = TrackpadTwoFingerTrack.defaultAxisReleaseRatio,
        rotationDeadZone: Double = TrackpadTwoFingerTrack.defaultRotationDeadZone,
        axisWindowFrames: Int = TrackpadTwoFingerTrack.defaultAxisWindowFrames,
        maximumRotationPerTick: Double = TrackpadTwoFingerTrack.defaultMaximumRotationPerTick,
        maximumRotationPerSecond: Double = TrackpadTwoFingerTrack.defaultMaximumRotationPerSecond
    ) {
        self.axisLockRatio = axisLockRatio
        // A release ratio above the lock ratio would make the lock unloseable,
        // so it is clamped below it rather than trusted.
        self.axisReleaseRatio = min(axisReleaseRatio, axisLockRatio)
        self.rotationDeadZone = rotationDeadZone
        self.axisWindowFrames = max(1, axisWindowFrames)
        self.maximumRotationPerTick = maximumRotationPerTick
        self.maximumRotationPerSecond = maximumRotationPerSecond
    }

    /// Whether one frame-to-frame rotation step may reach the accumulator.
    ///
    /// - A **split** frame is bounded by magnitude: its baseline is older than
    ///   one frame period, so its step can span several frames' worth of turn
    ///   and a big one is a split artefact (`SPLIT7`: 0.291 rad of fake rotation).
    /// - **Every** frame is bounded by angular rate, which is the physical
    ///   quantity and the only bound that can catch a bogus timestamp.
    ///
    /// A normal frame is deliberately **not** bounded by magnitude: a fast real
    /// rotation reports 3.5–10° per frame, and clamping that to 2.9° made the
    /// whole gesture go silent on hardware.
    static func isPlausibleStep(
        _ step: Double,
        isSplitFrame: Bool,
        elapsed: TimeInterval,
        maximumPerTick: Double,
        maximumPerSecond: Double
    ) -> Bool {
        if isSplitFrame, abs(step) > maximumPerTick { return false }
        if elapsed > 0, abs(step) / elapsed > maximumPerSecond { return false }
        return true
    }

    /// 2°, the lowest value Apple's trackpad behaviour is observed to use.
    public static let defaultRotationDeadZone: Double = 2 * .pi / 180

    /// Six frames is roughly 0.1–0.2 s of a slow two-finger stroke: long enough
    /// to decide an axis, short enough to follow a deliberate change of
    /// direction inside one contact.
    public static let defaultAxisWindowFrames = 6

    /// ≈3: lock needs 4× dominance, release needs only 3×, so the band between
    /// them is the hysteresis that stops frame-to-frame axis flicker.
    public static let defaultAxisReleaseRatio: Double = 3

    /// ≈2.9° per frame. Applied **only** to split frames (`continuationDepth > 0`
    /// or a `Limits` continuation): their baseline can be several frame periods
    /// old, so a big jump there is a frame-splitting artefact. A normal frame is
    /// never clamped by magnitude — a fast real rotation reports far more than
    /// 3°/frame and must still reach the target app.
    public static let defaultMaximumRotationPerTick: Double = 2.9 * .pi / 180

    /// **400 rad/s ≈ 22918°/s — a pure timestamp-anomaly guard, not a physical
    /// limit.**
    ///
    /// A deliberate fast rotation is 200–500°/s and an extreme one stays under
    /// ~1500°/s, so this bound is an order of magnitude clear of anything a hand
    /// can do. It is set that high on purpose: at 3438°/s a 2 ms report period
    /// with an 8°/frame step (≈4000°/s) would be misjudged as "too fast", and a
    /// false positive silences a real gesture. The main defence against split
    /// frames is `maximumRotationPerTick`; this bound only catches a broken
    /// timestamp delta, which is what makes `timestamp` a real parameter instead
    /// of a dead one.
    public static let defaultMaximumRotationPerSecond: Double = 400

    /// Degrees per second, for readers and log lines. The stored value is rad/s.
    public var maximumRotationPerSecondInDegrees: Double {
        maximumRotationPerSecond * 180 / .pi
    }

    /// The report-level gate: exactly two distinct contacts were down in this
    /// frame **and they were down at the same time**.
    ///
    /// Three or more fingers are a different gesture entirely. The simultaneity
    /// half of this gate matters because `peakContactIDs` alone also accepts a
    /// serial hand-off — finger 1 lifts, finger 2 lands, all inside one
    /// `scanTime` — which is one finger at a time, not a two-finger gesture. Left
    /// through, such a frame produced a "pair" 90° apart and the next real frame
    /// measured −0.348 rad of rotation that never happened.
    public static func isTwoFingerFrame(_ tick: TrackpadTick) -> Bool {
        tick.peakContactCount == 2 && tick.peakPairIDs != nil
    }

    public mutating func reset() {
        let settings = (
            axisLockRatio, axisReleaseRatio, rotationDeadZone, axisWindowFrames,
            maximumRotationPerTick, maximumRotationPerSecond
        )
        self = Self(
            axisLockRatio: settings.0,
            axisReleaseRatio: settings.1,
            rotationDeadZone: settings.2,
            axisWindowFrames: settings.3,
            maximumRotationPerTick: settings.4,
            maximumRotationPerSecond: settings.5
        )
    }

    /// Feeds one closed tick. Rejected ticks return nothing and leave the
    /// dedupe and pairing baselines untouched: a truncated frame is a missing
    /// sample, not a new pair.
    public mutating func consume(
        tick: TrackpadTick,
        options: TrackpadTwoFingerOptions,
        timestamp: TimeInterval,
        rotationArmDelay: TimeInterval = 0
    ) -> [TrackpadTwoFingerSignal] {
        // Recorded before the gates: the tail of a `Limits`-split frame is only
        // detectable by comparing it to its truncated predecessor, and the
        // predecessor itself was rejected here.
        let previousClosed = lastClosedTick
        lastClosedTick = tick

        guard tick.isComplete, Self.isTwoFingerFrame(tick),
              let tickAngle = tick.peakPairAngle, let ids = tick.peakPairIDs.map({ Set([$0.0, $0.1]) }) else {
            return []
        }

        // A tick the builder had to split, or the half that follows one: its
        // angle baseline can be older than one frame period, so a single frame
        // may legitimately jump. Those are the only frames that get clamped.
        let isSplitFrame = tick.continuationDepth > 0 || tick.isContinuationOf(previousClosed)
        defer { lastTimestamp = timestamp }
        var signals: [TrackpadTwoFingerSignal] = []

        if tick.isContinuationOf(previousClosed), pair?.ids == ids {
            // Second half of one physical contact: refresh the baseline, never
            // report a second gesture.
            pair = Pair(ids: ids, angle: tickAngle)
            return []
        }

        if pair?.ids != ids {
            // Pair ended or changed: close the session before starting the new one.
            if rotationActive {
                signals.append(.rotateEnded)
                rotationActive = false
            }
            accumulatedRotation = 0
            pendingRotation = 0
            pairStartedAt = tick.endedAt
        }

        // The pair object still holds the previous tick's angle, which is what
        // a rotation delta is measured against.
        let continuesSamePair = pair?.ids == ids
        // Keep the angle and scroll-axis baselines current while the fingers
        // settle, so transient landing motion does not start a rotation.
        if options.rotationEnabled, tick.endedAt - pairStartedAt >= rotationArmDelay {
            if !rotationActive {
                rotationActive = true
                signals.append(.rotateBegan)
            }
            let step: Double? = continuesSamePair
                ? pair.map { Self.normalized(tickAngle - $0.angle) }
                : nil
            if let step, Self.isPlausibleStep(
                step,
                isSplitFrame: isSplitFrame,
                elapsed: lastTimestamp.map { timestamp - $0 } ?? 0,
                maximumPerTick: maximumRotationPerTick,
                maximumPerSecond: maximumRotationPerSecond
            ) {
                pendingRotation += step
                // Accumulate until the dead zone is cleared: one-count jitter
                // (~0.005 rad) must never reach a target app.
                if abs(pendingRotation) >= rotationDeadZone {
                    accumulatedRotation += pendingRotation
                    signals.append(.rotateChanged(delta: pendingRotation))
                    pendingRotation = 0
                }
            } else {
                // A split frame's baseline is older than one frame period and a
                // too-fast step is a discontinuity, not a rotation: drop it and
                // rebase on this frame's angle.
                pendingRotation = 0
            }
        } else {
            pendingRotation = 0
        }

        pair = Pair(ids: ids, angle: tickAngle)
        pairing = ids
        angle = tickAngle

        if let centroid = tick.centroid {
            if let previous = previousCentroid {
                recentDeltas.append(centroid - previous)
                if recentDeltas.count > axisWindowFrames {
                    recentDeltas.removeFirst(recentDeltas.count - axisWindowFrames)
                }
                if options.axisLockEnabled {
                    let locked = lockedAxis()
                    if locked != axis {
                        axis = locked
                        if let locked { signals.append(.axisLock(locked)) }
                    }
                }
            }
            previousCentroid = centroid
        }

        return signals
    }

    /// Called when every finger left the pad. Closes a rotation session so the
    /// target app never stays in "rotating" state.
    public mutating func endContact(options: TrackpadTwoFingerOptions) -> [TrackpadTwoFingerSignal] {
        var signals: [TrackpadTwoFingerSignal] = []
        if rotationActive {
            signals.append(.rotateEnded)
            rotationActive = false
        }
        pair = nil
        pairing = nil
        angle = nil
        axis = nil
        pendingRotation = 0
        recentDeltas.removeAll()
        previousCentroid = nil
        lastTimestamp = nil
        return signals
    }

    /// Dominant axis over the **recent window**, or `nil` when it is not decisive.
    ///
    /// Recomputing per frame (instead of accumulating for the whole contact) is
    /// what keeps a deliberate change of direction working: the old direction
    /// rolls out of the window, the sums flip, and the axis follows. A reversal
    /// inside the window cancels the totals, so the axis goes back to ambiguous
    /// and the recognizer passes the full delta through instead of emitting
    /// `(0, 0)`.
    private func lockedAxis() -> TrackpadTwoFingerAxis? {
        var horizontal = 0.0
        var vertical = 0.0
        for delta in recentDeltas {
            horizontal += abs(delta.x)
            vertical += abs(delta.y)
        }
        guard horizontal > 0 || vertical > 0 else { return nil }

        // Hysteresis: an existing lock survives at the lower release ratio, so a
        // stroke hovering around `axisLockRatio` cannot flicker. Only once the
        // current axis has lost that looser test does a full-ratio lock apply.
        switch axis {
        case .horizontal where horizontal >= vertical * axisReleaseRatio:
            return .horizontal
        case .vertical where vertical >= horizontal * axisReleaseRatio:
            return .vertical
        default:
            break
        }

        if horizontal > vertical * axisLockRatio { return .horizontal }
        if vertical > horizontal * axisLockRatio { return .vertical }
        return nil
    }

    /// Normalizes an angle difference into `(-π, π]` so a wrap across the ±π
    /// boundary is not reported as a full turn.
    static func normalized(_ angle: Double) -> Double {
        var value = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if value > .pi { value -= 2 * .pi }
        if value <= -.pi { value += 2 * .pi }
        return value
    }
}
