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
///    Three or more fingers are rejected outright.
/// 3. Dedupe by `scanTime`: `Limits` can split one physical contact into two
///    ticks sharing a `scanTime`, and the second half must not fire again.
/// 4. Pair continuity: the two contact ids must match the previous tick,
///    otherwise the rotation session ends. `id` reuse after a lift silently
///    pairs one finger with a different one, which measured ~0.245 rad of fake
///    rotation.
public struct TrackpadTwoFingerTrack: Sendable {
    private struct Pair {
        let ids: Set<UInt8>
        let angle: Double
    }

    /// The two contact ids of the current pair, when one is active.
    public private(set) var pairing: Set<UInt8>?
    /// Angle of the current pair in the last accepted tick.
    public private(set) var angle: Double?
    /// Dominant axis of this contact, once the travel ratio is decisive.
    public private(set) var axis: TrackpadTwoFingerAxis?
    /// Total rotation reported since the pair was first seen.
    public private(set) var accumulatedRotation: Double = 0
    /// Whether a rotation session is open, i.e. `.rotateBegan` was sent and
    /// `.rotateEnded` has not been sent yet.
    public private(set) var rotationActive = false

    /// One axis must carry this many times the other's travel to lock.
    public let axisLockRatio: Double
    /// Angle the pending rotation has to reach before an event is emitted.
    ///
    /// Apple's trackpads dead-zone rotation at roughly 2–3°; without this a
    /// single-count jitter produces a 0.005 rad event and the gesture shakes.
    public let rotationDeadZone: Double

    private var lastClosedTick: TrackpadTick?
    private var pair: Pair?
    private var pendingRotation: Double = 0
    private var previousCentroid: InputPoint?
    private var horizontalTravel: Double = 0
    private var verticalTravel: Double = 0

    public init(
        axisLockRatio: Double = 4,
        rotationDeadZone: Double = TrackpadTwoFingerTrack.defaultRotationDeadZone
    ) {
        self.axisLockRatio = axisLockRatio
        self.rotationDeadZone = rotationDeadZone
    }

    /// 2°, the lowest value Apple's trackpad behaviour is observed to use.
    public static let defaultRotationDeadZone: Double = 2 * .pi / 180

    /// The report-level gate: exactly two distinct contacts were down in this
    /// frame. Three or more fingers are a different gesture entirely.
    public static func isTwoFingerFrame(_ tick: TrackpadTick) -> Bool {
        tick.peakContactCount == 2
    }

    public mutating func reset() {
        let settings = (axisLockRatio, rotationDeadZone)
        self = Self(axisLockRatio: settings.0, rotationDeadZone: settings.1)
    }

    /// Feeds one closed tick. Rejected ticks return nothing and leave the
    /// dedupe and pairing baselines untouched: a truncated frame is a missing
    /// sample, not a new pair.
    public mutating func consume(
        tick: TrackpadTick,
        options: TrackpadTwoFingerOptions,
        timestamp: TimeInterval
    ) -> [TrackpadTwoFingerSignal] {
        _ = timestamp
        // Recorded before the gates: the tail of a `Limits`-split frame is only
        // detectable by comparing it to its truncated predecessor, and the
        // predecessor itself was rejected here.
        let previousClosed = lastClosedTick
        lastClosedTick = tick

        guard tick.isComplete, Self.isTwoFingerFrame(tick),
              let tickAngle = tick.firstTwoContactAngle else {
            return []
        }

        let ids = tick.activeContactIDs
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
        }

        // The pair object still holds the previous tick's angle, which is what
        // a rotation delta is measured against.
        let continuesSamePair = pair?.ids == ids
        if options.rotationEnabled {
            if !rotationActive {
                rotationActive = true
                signals.append(.rotateBegan)
            }
            if continuesSamePair, let previousAngle = pair?.angle {
                let step = Self.normalized(tickAngle - previousAngle)
                pendingRotation += step
                // Accumulate until the dead zone is cleared: one-count jitter
                // (~0.005 rad) must never reach a target app.
                if abs(pendingRotation) >= rotationDeadZone {
                    accumulatedRotation += pendingRotation
                    signals.append(.rotateChanged(delta: pendingRotation))
                    pendingRotation = 0
                }
            }
        } else {
            pendingRotation = 0
        }

        pair = Pair(ids: ids, angle: tickAngle)
        pairing = ids
        angle = tickAngle

        if let centroid = tick.centroid {
            if let previous = previousCentroid {
                horizontalTravel += abs(centroid.x - previous.x)
                verticalTravel += abs(centroid.y - previous.y)
                if options.axisLockEnabled, let locked = lockedAxis(), locked != axis {
                    axis = locked
                    signals.append(.axisLock(locked))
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
        horizontalTravel = 0
        verticalTravel = 0
        previousCentroid = nil
        return signals
    }

    private mutating func lockedAxis() -> TrackpadTwoFingerAxis? {
        guard horizontalTravel > 0 || verticalTravel > 0 else { return nil }
        if horizontalTravel > verticalTravel * axisLockRatio { return .horizontal }
        if verticalTravel > horizontalTravel * axisLockRatio { return .vertical }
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
