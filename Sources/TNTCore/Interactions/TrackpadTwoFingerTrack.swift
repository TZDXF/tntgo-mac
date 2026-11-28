import Foundation

/// Options for the two-finger geometry track added in S2.
///
/// All of them ship **off**: the pad's real geometry is still unmeasured
/// (`ScanTime`'s unit declaration is invalid in the descriptor and S0 has no
/// capture yet), so nothing here may change behavior until those numbers land.
public struct TrackpadTwoFingerOptions: Equatable, Sendable {
    /// Two-finger rotation. Needs a private Quartz field that has not been
    /// verified on this macOS yet; while disabled the track still measures the
    /// angle (diagnostics only) and emits nothing.
    public var rotationEnabled: Bool
    /// Two-finger double tap (Smart Zoom).
    public var smartZoomEnabled: Bool
    /// Lock scrolling to the dominant axis once the stroke is clearly one
    /// direction, so a diagonal drag does not leak into the other axis.
    public var axisLockEnabled: Bool

    public init(
        rotationEnabled: Bool = false,
        smartZoomEnabled: Bool = false,
        axisLockEnabled: Bool = false
    ) {
        self.rotationEnabled = rotationEnabled
        self.smartZoomEnabled = smartZoomEnabled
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
    /// Rotation change for this tick in radians, positive counter-clockwise in
    /// pad coordinates.
    case rotate(delta: Double)
    /// The two fingers that were rotating left the pad or changed identity.
    case rotateEnded
    /// Two-finger double tap.
    case smartZoom
    /// The dominant scroll axis changed.
    case axisLock(TrackpadTwoFingerAxis)
}

/// Consumes **closed** `TrackpadTick`s and derives two-finger geometry.
///
/// Every gate the reviewer and the squad lead asked for lives here, in one
/// place, so no caller can skip it:
///
/// 1. `isComplete` — a limit-truncated tick (`isPartial`) or the still-open
///    `currentTick` never counts.
/// 2. `contactCount == 2` plus non-`nil` pair geometry.
/// 3. Dedupe by `scanTime`: `Limits` can split one physical contact into two
///    ticks sharing a `scanTime`, and the second half must not fire again.
/// 4. Pair continuity: the two contact ids must match the previous tick,
///    otherwise the rotation baseline resets. `id` reuse after a lift silently
///    pairs one finger with a different one, which measured ~0.245 rad of fake
///    rotation.
public struct TrackpadTwoFingerTrack: Sendable {
    private struct Pair {
        let ids: Set<UInt8>
        let angle: Double
    }

    /// The two contact ids of the current rotating pair, when one is active.
    public private(set) var pairing: Set<UInt8>?
    /// Angle of the current pair in the last accepted tick.
    public private(set) var angle: Double?
    /// Dominant axis of this contact, once the travel ratio is decisive.
    public private(set) var axis: TrackpadTwoFingerAxis?
    /// Total rotation reported since the pair was first seen.
    public private(set) var accumulatedRotation: Double = 0
    /// Midpoint of the current pair in pad coordinates.
    ///
    /// This is the pinch centre: magnification is derived from the **distance
    /// between the two contacts**, so the pair's midpoint is the natural
    /// reference and a pair that slides together does not register as a pinch.
    /// It is not a screen point — the pad reports device coordinates, not display
    /// coordinates — so the magnify event itself still posts at the cursor.
    public private(set) var pinchCenter: InputPoint?

    /// One axis must carry this many times the other's travel to lock.
    public let axisLockRatio: Double
    /// Centroid travel under which a two-finger contact still counts as a tap.
    public let smartZoomMaximumTravel: Double
    /// Maximum gap between the two taps of a Smart Zoom.
    public let smartZoomInterval: TimeInterval

    /// The last tick this track accepted, so `isContinuationOf` can compare the
    /// time gap and the builder index instead of `scanTime` alone.
    private var lastClosedTick: TrackpadTick?
    private var pair: Pair?
    private var previousCentroid: InputPoint?
    private var contactStartCentroid: InputPoint?
    private var horizontalTravel: Double = 0
    private var verticalTravel: Double = 0
    private var lastTapTime: TimeInterval?

    public init(
        axisLockRatio: Double = 4,
        smartZoomMaximumTravel: Double = 12,
        smartZoomInterval: TimeInterval = 0.32
    ) {
        self.axisLockRatio = axisLockRatio
        self.smartZoomMaximumTravel = smartZoomMaximumTravel
        self.smartZoomInterval = smartZoomInterval
    }

    public mutating func reset() {
        let options = (axisLockRatio, smartZoomMaximumTravel, smartZoomInterval)
        self = Self(
            axisLockRatio: options.0,
            smartZoomMaximumTravel: options.1,
            smartZoomInterval: options.2
        )
    }

    /// Feeds one closed tick. Ticks the gates reject return nothing and leave
    /// the dedupe and pairing baselines untouched: a truncated frame is a
    /// missing sample, not a new pair.
    public mutating func consume(
        tick: TrackpadTick,
        options: TrackpadTwoFingerOptions,
        timestamp: TimeInterval
    ) -> [TrackpadTwoFingerSignal] {
        // Recorded before the gates: the tail of a `Limits`-split frame is only
        // detectable by comparing it to its truncated predecessor, and the
        // predecessor itself was rejected here. `isComplete` alone cannot see the
        // split, because the carried successor *is* complete.
        let previousClosed = lastClosedTick
        lastClosedTick = tick

        guard tick.isComplete, tick.contactCount == 2, let tickAngle = tick.firstTwoContactAngle else {
            return []
        }

        let ids = tick.activeContactIDs
        if tick.isContinuationOf(previousClosed), pair?.ids == ids {
            // Second half of one physical contact: it may refresh the geometry
            // baseline but must not report a second gesture.
            pair = Pair(ids: ids, angle: tickAngle)
            pinchCenter = tick.centroid
            return []
        }

        var signals: [TrackpadTwoFingerSignal] = []
        let continuesSamePair = pair?.ids == ids

        if continuesSamePair, let previous = pair {
            let delta = Self.normalized(tickAngle - previous.angle)
            if delta != 0 {
                accumulatedRotation += delta
                if options.rotationEnabled { signals.append(.rotate(delta: delta)) }
            }
        } else {
            if pair != nil, options.rotationEnabled { signals.append(.rotateEnded) }
            accumulatedRotation = 0
        }
        pair = Pair(ids: ids, angle: tickAngle)
        pairing = ids
        angle = tickAngle
        pinchCenter = tick.centroid

        if let centroid = tick.centroid {
            if let start = contactStartCentroid {
                let moved = (centroid - start).length
                if moved > smartZoomMaximumTravel { lastTapTime = nil }
            } else {
                contactStartCentroid = centroid
            }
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

    /// Called when every finger left the pad. Clears the pair and reports
    /// `.smartZoom` when this contact completes a two-finger double tap.
    ///
    /// A tap is judged by the track's own travel (absolute movement summed per
    /// tick), so a short two-finger tap that drifted a little still counts.
    /// - Parameter finalTick: the still-open tick at the moment the last finger
    ///   lifted. Used **only** to answer "how many fingers was that?" for tap
    ///   detection; its geometry stays withheld, so a truncated frame can never
    ///   contribute an angle or a distance here.
    public mutating func endContact(
        timestamp: TimeInterval,
        options: TrackpadTwoFingerOptions,
        finalTick: TrackpadTick? = nil
    ) -> [TrackpadTwoFingerSignal] {
        var signals: [TrackpadTwoFingerSignal] = []
        // A quick two-finger tap may end before any tick closes, so the open
        // tick's report-level peak is the only evidence of "two fingers were
        // down". Its geometry stays unused.
        let wasTwoFinger = pairing != nil || (finalTick?.peakContactCount ?? 0) == 2
        let travelled = horizontalTravel + verticalTravel
        let isTap = wasTwoFinger && travelled < smartZoomMaximumTravel

        if isTap, let lastTapTime,
           timestamp - lastTapTime <= smartZoomInterval,
           options.smartZoomEnabled {
            signals.append(.smartZoom)
            self.lastTapTime = nil
        } else {
            self.lastTapTime = isTap ? timestamp : nil
        }
        if pair != nil, options.rotationEnabled { signals.append(.rotateEnded) }

        pair = nil
        pairing = nil
        angle = nil
        pinchCenter = nil
        axis = nil
        horizontalTravel = 0
        verticalTravel = 0
        previousCentroid = nil
        contactStartCentroid = nil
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
