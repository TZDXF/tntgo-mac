import Foundation

/// Every multi-touch gesture the TNT go touchpad can be asked to recognize.
///
/// This is the vocabulary the recognizer, the settings page and the tests share.
/// `TrackpadGestureMapping` attaches a binding and an on/off state to each case;
/// nothing here posts events, so the catalogue can be diffed against the
/// intended MacBook mapping without touching the input pipeline.
public enum TrackpadGesture: String, CaseIterable, Sendable {
    case singleFingerMove
    case singleTap
    case doubleTap
    case tripleTap
    case tapDrag
    case twoFingerScroll
    case twoFingerPinch
    case twoFingerRotate
    case twoFingerTap
    case twoFingerSmartZoom
    case twoFingerRightEdgeSwipe
    case threeFingerSwipeUp
    case threeFingerSwipeDown
    case threeFingerSwipeHorizontal
    case threeFingerTap
    case threeFingerDrag
    case fourFingerSwipeHorizontal
    case fourFingerSwipeUp
    case fourFingerSwipeDown
    case fourFingerPinch
    case fourFingerSpread
    case fourFingerTap

    /// Number of contacts the gesture needs. Used to reject impossible frames
    /// early and to describe the mapping table.
    public var contactCount: Int {
        switch self {
        case .singleFingerMove, .singleTap, .doubleTap, .tripleTap, .tapDrag:
            return 1
        case .twoFingerScroll, .twoFingerPinch, .twoFingerRotate, .twoFingerTap,
             .twoFingerSmartZoom, .twoFingerRightEdgeSwipe:
            return 2
        case .threeFingerSwipeUp, .threeFingerSwipeDown, .threeFingerSwipeHorizontal,
             .threeFingerTap, .threeFingerDrag:
            return 3
        case .fourFingerSwipeHorizontal, .fourFingerSwipeUp, .fourFingerSwipeDown,
             .fourFingerPinch, .fourFingerSpread, .fourFingerTap:
            return 4
        }
    }

    /// Gestures that can only share a contact count if the user picks one.
    /// A three-finger drag cannot coexist with a three-finger horizontal swipe:
    /// the drag would swallow every sideways stroke before the swipe threshold.
    public var mutuallyExclusiveWith: [TrackpadGesture] {
        switch self {
        case .threeFingerDrag: return [.threeFingerSwipeHorizontal]
        case .threeFingerSwipeHorizontal: return [.threeFingerDrag]
        default: return []
        }
    }
}

/// The macOS command a system-level gesture maps to.
///
/// Deliberately its own type instead of extending `SystemAction`: `SystemAction`
/// is what the touch pipeline already posts, and adding `appExpose` / `launchpad`
/// cases to it would force `EventPoster` to switch on them in the same change.
/// The mapping is declarative until the slice that wires posting.
public enum TrackpadSystemCommand: Equatable, Sendable {
    case missionControl
    case appExpose
    case showDesktop
    case switchSpace(SwipeDirection)
    case switchApplication(SwipeDirection)
    case launchpad
    case spotlight
    case notificationCenter
}

/// What a recognized gesture should produce. Mirrors `TrackpadAction` without
/// depending on it, so the mapping can describe gestures the engine cannot
/// emit yet.
public enum TrackpadGestureBinding: Equatable, Sendable {
    case pointer
    case click(clickCount: Int)
    case secondaryClick
    case scroll
    case magnify
    case rotate
    case drag
    case smartZoom
    case system(TrackpadSystemCommand)
    case none
}

public struct TrackpadGestureRule: Equatable, Sendable {
    public let gesture: TrackpadGesture
    public let enabled: Bool
    public let binding: TrackpadGestureBinding

    public init(gesture: TrackpadGesture, enabled: Bool, binding: TrackpadGestureBinding) {
        self.gesture = gesture
        self.enabled = enabled
        self.binding = binding
    }
}

/// A conflict between rules the caller has to resolve before enabling them.
public struct TrackpadGestureConflict: Equatable, Sendable {
    public let gesture: TrackpadGesture
    public let other: TrackpadGesture

    public init(gesture: TrackpadGesture, other: TrackpadGesture) {
        self.gesture = gesture
        self.other = other
    }
}

/// Which gesture does what, and whether it is on.
///
/// Two presets exist on purpose:
///
/// - `currentBehavior` reproduces the hardcoded behavior that ships today, so
///   the slice that introduces this type cannot change any input behavior.
/// - `macBookReference` is the mapping agreed for this feature. The recognizer
///   is moved onto it one gesture family at a time, which is why both presets
///   are asserted in `TrackpadGestureMappingTests`.
public struct TrackpadGestureMapping: Equatable, Sendable {
    public let rules: [TrackpadGestureRule]

    public init(rules: [TrackpadGestureRule]) {
        self.rules = rules
    }

    public func rule(for gesture: TrackpadGesture) -> TrackpadGestureRule? {
        rules.first { $0.gesture == gesture }
    }

    public func isEnabled(_ gesture: TrackpadGesture) -> Bool {
        rule(for: gesture)?.enabled ?? false
    }

    public func binding(for gesture: TrackpadGesture) -> TrackpadGestureBinding {
        rule(for: gesture)?.binding ?? .none
    }

    public func enabledGestures(forContactCount count: Int) -> [TrackpadGesture] {
        rules.filter { $0.enabled && $0.gesture.contactCount == count }.map(\.gesture)
    }

    /// Rules that are both enabled even though they fight over the same stroke.
    public var conflicts: [TrackpadGestureConflict] {
        var found: [TrackpadGestureConflict] = []
        for rule in rules where rule.enabled {
            for other in rule.gesture.mutuallyExclusiveWith
            where isEnabled(other) && !found.contains(where: {
                ($0.gesture == rule.gesture && $0.other == other)
                    || ($0.gesture == other && $0.other == rule.gesture)
            }) {
                found.append(TrackpadGestureConflict(gesture: rule.gesture, other: other))
            }
        }
        return found
    }

    /// Applies one user-facing toggle. Switching on a gesture whose exclusive
    /// partner is on turns that partner off, so the mapping never carries a
    /// conflict that the recognizer would have to guess about.
    ///
    /// A gesture without a rule is left untouched: appending one would create an
    /// "enabled but does nothing" entry (`binding: .none`), which reads like a
    /// working gesture in the settings page. Call `withBinding` first to
    /// introduce a gesture, then toggle it.
    public func withEnabled(_ enabled: Bool, for gesture: TrackpadGesture) -> TrackpadGestureMapping {
        var updatedRules = rules
        guard let index = updatedRules.firstIndex(where: { $0.gesture == gesture }) else {
            return self
        }
        let existing = updatedRules[index]
        updatedRules[index] = TrackpadGestureRule(
            gesture: existing.gesture,
            enabled: enabled,
            binding: existing.binding
        )
        if enabled {
            for other in gesture.mutuallyExclusiveWith {
                guard let index = updatedRules.firstIndex(where: { $0.gesture == other }) else { continue }
                let existing = updatedRules[index]
                updatedRules[index] = TrackpadGestureRule(
                    gesture: existing.gesture,
                    enabled: false,
                    binding: existing.binding
                )
            }
        }
        return TrackpadGestureMapping(rules: updatedRules)
    }

    public func withBinding(_ binding: TrackpadGestureBinding, for gesture: TrackpadGesture) -> TrackpadGestureMapping {
        var updatedRules = rules
        if let index = updatedRules.firstIndex(where: { $0.gesture == gesture }) {
            let existing = updatedRules[index]
            updatedRules[index] = TrackpadGestureRule(
                gesture: existing.gesture,
                enabled: existing.enabled,
                binding: binding
            )
        } else {
            updatedRules.append(TrackpadGestureRule(gesture: gesture, enabled: false, binding: binding))
        }
        return TrackpadGestureMapping(rules: updatedRules)
    }

    /// Exactly what `TrackpadGestureEngine` and `EventPoster` do today.
    public static let currentBehavior = TrackpadGestureMapping(rules: [
        TrackpadGestureRule(gesture: .singleFingerMove, enabled: true, binding: .pointer),
        TrackpadGestureRule(gesture: .singleTap, enabled: true, binding: .click(clickCount: 1)),
        TrackpadGestureRule(gesture: .doubleTap, enabled: true, binding: .click(clickCount: 2)),
        TrackpadGestureRule(gesture: .tripleTap, enabled: true, binding: .click(clickCount: 3)),
        TrackpadGestureRule(gesture: .tapDrag, enabled: true, binding: .drag),
        TrackpadGestureRule(gesture: .twoFingerScroll, enabled: true, binding: .scroll),
        TrackpadGestureRule(gesture: .twoFingerPinch, enabled: true, binding: .magnify),
        TrackpadGestureRule(gesture: .twoFingerRotate, enabled: false, binding: .rotate),
        TrackpadGestureRule(gesture: .twoFingerTap, enabled: true, binding: .secondaryClick),
        TrackpadGestureRule(gesture: .twoFingerSmartZoom, enabled: false, binding: .smartZoom),
        TrackpadGestureRule(gesture: .twoFingerRightEdgeSwipe, enabled: false, binding: .system(.notificationCenter)),
        TrackpadGestureRule(gesture: .threeFingerSwipeUp, enabled: true, binding: .system(.missionControl)),
        TrackpadGestureRule(gesture: .threeFingerSwipeDown, enabled: true, binding: .system(.showDesktop)),
        TrackpadGestureRule(gesture: .threeFingerSwipeHorizontal, enabled: true, binding: .system(.switchApplication(.right))),
        TrackpadGestureRule(gesture: .threeFingerTap, enabled: true, binding: .system(.spotlight)),
        TrackpadGestureRule(gesture: .threeFingerDrag, enabled: false, binding: .drag),
        TrackpadGestureRule(gesture: .fourFingerSwipeHorizontal, enabled: true, binding: .system(.switchSpace(.right))),
        TrackpadGestureRule(gesture: .fourFingerSwipeUp, enabled: false, binding: .system(.missionControl)),
        TrackpadGestureRule(gesture: .fourFingerSwipeDown, enabled: false, binding: .none),
        TrackpadGestureRule(gesture: .fourFingerPinch, enabled: false, binding: .system(.launchpad)),
        TrackpadGestureRule(gesture: .fourFingerSpread, enabled: false, binding: .system(.showDesktop)),
        TrackpadGestureRule(gesture: .fourFingerTap, enabled: true, binding: .system(.notificationCenter)),
    ])

    /// The agreed MacBook-style mapping. Three-finger drag stays off because the
    /// three-finger horizontal swipe keeps its current job, and rotating needs a
    /// private Quartz field that still has to be verified, so it ships off.
    public static let macBookReference = TrackpadGestureMapping(rules: [
        TrackpadGestureRule(gesture: .singleFingerMove, enabled: true, binding: .pointer),
        TrackpadGestureRule(gesture: .singleTap, enabled: true, binding: .click(clickCount: 1)),
        TrackpadGestureRule(gesture: .doubleTap, enabled: true, binding: .click(clickCount: 2)),
        TrackpadGestureRule(gesture: .tripleTap, enabled: true, binding: .click(clickCount: 3)),
        TrackpadGestureRule(gesture: .tapDrag, enabled: true, binding: .drag),
        TrackpadGestureRule(gesture: .twoFingerScroll, enabled: true, binding: .scroll),
        TrackpadGestureRule(gesture: .twoFingerPinch, enabled: true, binding: .magnify),
        TrackpadGestureRule(gesture: .twoFingerRotate, enabled: false, binding: .rotate),
        TrackpadGestureRule(gesture: .twoFingerTap, enabled: true, binding: .secondaryClick),
        TrackpadGestureRule(gesture: .twoFingerSmartZoom, enabled: false, binding: .smartZoom),
        TrackpadGestureRule(gesture: .twoFingerRightEdgeSwipe, enabled: false, binding: .system(.notificationCenter)),
        TrackpadGestureRule(gesture: .threeFingerSwipeUp, enabled: true, binding: .system(.missionControl)),
        TrackpadGestureRule(gesture: .threeFingerSwipeDown, enabled: true, binding: .system(.appExpose)),
        TrackpadGestureRule(gesture: .threeFingerSwipeHorizontal, enabled: true, binding: .system(.switchApplication(.right))),
        TrackpadGestureRule(gesture: .threeFingerTap, enabled: false, binding: .system(.spotlight)),
        TrackpadGestureRule(gesture: .threeFingerDrag, enabled: false, binding: .drag),
        TrackpadGestureRule(gesture: .fourFingerSwipeHorizontal, enabled: true, binding: .system(.switchSpace(.right))),
        TrackpadGestureRule(gesture: .fourFingerSwipeUp, enabled: true, binding: .system(.missionControl)),
        TrackpadGestureRule(gesture: .fourFingerSwipeDown, enabled: false, binding: .none),
        TrackpadGestureRule(gesture: .fourFingerPinch, enabled: true, binding: .system(.launchpad)),
        TrackpadGestureRule(gesture: .fourFingerSpread, enabled: true, binding: .system(.showDesktop)),
        TrackpadGestureRule(gesture: .fourFingerTap, enabled: false, binding: .system(.notificationCenter)),
    ])
}

/// Recognition thresholds in one place.
///
/// Values are the literals `TrackpadGestureEngine` has always used, so turning
/// them into a configurable struct cannot move any gesture boundary. The field
/// names describe intent; `TrackpadGestureMappingTests` pins them against the
/// engine's shipped behavior.
public struct TrackpadThresholds: Equatable, Sendable {
    /// A contact missing from the report stream for this long is treated as up.
    public var contactStaleness: TimeInterval
    /// Maximum gap between two taps for them to count as a double/triple tap.
    public var doubleTapInterval: TimeInterval
    /// Maximum travel between two taps for them to belong together.
    public var doubleTapDistance: Double
    /// Longest contact group that can still resolve to a tap.
    public var tapMaximumDuration: TimeInterval
    /// Largest travel of a contact group that can still resolve to a tap.
    public var tapMaximumTravel: Double
    /// Change in two-contact distance that switches a two-finger stroke to pinch.
    public var pinchDistanceChange: Double
    /// Centroid travel that switches a two-finger stroke to scroll.
    public var scrollTravel: Double
    /// Centroid travel needed before a three/four-finger swipe fires.
    public var swipeDistance: Double
    /// Smallest magnification change worth posting.
    public var magnificationEpsilon: Double
    /// Right-hand fraction of the pad that turns a physical click into a right click.
    public var rightClickZoneRatio: Double

    public init(
        contactStaleness: TimeInterval = 0.08,
        doubleTapInterval: TimeInterval = 0.32,
        doubleTapDistance: Double = 80,
        tapMaximumDuration: TimeInterval = 0.25,
        tapMaximumTravel: Double = 35,
        pinchDistanceChange: Double = 30,
        scrollTravel: Double = 12,
        swipeDistance: Double = 200,
        magnificationEpsilon: Double = 0.0001,
        rightClickZoneRatio: Double = 0.72
    ) {
        self.contactStaleness = contactStaleness
        self.doubleTapInterval = doubleTapInterval
        self.doubleTapDistance = doubleTapDistance
        self.tapMaximumDuration = tapMaximumDuration
        self.tapMaximumTravel = tapMaximumTravel
        self.pinchDistanceChange = pinchDistanceChange
        self.scrollTravel = scrollTravel
        self.swipeDistance = swipeDistance
        self.magnificationEpsilon = magnificationEpsilon
        self.rightClickZoneRatio = rightClickZoneRatio
    }

    /// Defaults for a pad whose usable size is still unmeasured: the same digits
    /// that ship today. The S0 hardware capture decides whether the small
    /// physical span needs tighter travel thresholds.
    public static let currentBehavior = TrackpadThresholds()
}
