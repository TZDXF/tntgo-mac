import Foundation

/// Which two-finger actions the input pipeline is allowed to post.
///
/// The switches live in `EventPoster`, which belongs to the `TNTGo` executable
/// target and has no test target of its own. Pulling the decision into
/// `TNTCore` makes it testable directly: removing any one of these gates has to
/// break a test, instead of silently turning a default-off feature on.
public struct TrackpadActionGate: Equatable, Sendable {
    /// Global "gestures" switch that also covers scrolling and system swipes.
    public var gesturesEnabled: Bool
    /// Two-finger rotation; off until the private Quartz field is verified.
    public var rotationEnabled: Bool
    /// Two-finger double tap (smart zoom); off until the private Quartz field
    /// behind smart magnify is verified on hardware.
    public var smartZoomEnabled: Bool
    /// Synthetic NSEvent swipes (page back/forward); off until the private
    /// Quartz fields behind swipe events are verified on hardware.
    public var syntheticSwipeEnabled: Bool

    public init(
        gesturesEnabled: Bool = true,
        rotationEnabled: Bool = false,
        smartZoomEnabled: Bool = false,
        syntheticSwipeEnabled: Bool = false
    ) {
        self.gesturesEnabled = gesturesEnabled
        self.rotationEnabled = rotationEnabled
        self.smartZoomEnabled = smartZoomEnabled
        self.syntheticSwipeEnabled = syntheticSwipeEnabled
    }

    /// Whether the rotate phases reach the event poster.
    public var postsRotation: Bool { gesturesEnabled && rotationEnabled }

    /// The rotation actions to hand to the event poster, out of one incoming
    /// action.
    ///
    /// This exists because `EventPoster` lives in the executable target with no
    /// test target of its own: the layer that used to drop `radians == 0` sat
    /// there, so restoring that filter kept all tests green while leaving a
    /// target app stuck in "rotating" state. The decision now lives here, and
    /// the poster may only post what this returns — a value-based filter
    /// reappearing anywhere in this path turns `TrackpadActionGateTests` red.
    public func rotationPosts(for action: TrackpadAction) -> [TrackpadAction] {
        guard case .rotate = action else { return [] }
        return postsRotation ? [action] : []
    }

    /// A `.rotate` action may be posted only when both switches allow it. The
    /// ended phase carries a value of 0 and must **not** be filtered out by
    /// value, or a target app stays in "rotating" state forever.
    ///
    /// `.smartMagnify` and `.pageSwipe` are gated the same way: both depend on
    /// private Quartz fields whose round-trip was checked by the probe's
    /// `--gesture-fields` mode, and the recognition side (`TrackpadGestureMapping`)
    /// gates them separately.
    public func allows(_ action: TrackpadAction) -> Bool {
        switch action {
        case .rotate: return postsRotation
        case .smartMagnify: return gesturesEnabled && smartZoomEnabled
        case .pageSwipe: return gesturesEnabled && syntheticSwipeEnabled
        case .scrollAxisLock: return false
        default: return true
        }
    }
}
