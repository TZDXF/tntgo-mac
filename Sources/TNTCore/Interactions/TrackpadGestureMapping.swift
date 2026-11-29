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
    case twoFingerRightEdgeSwipe
    case twoFingerHorizontalSwipe
    case smartZoom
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
             .twoFingerRightEdgeSwipe, .twoFingerHorizontalSwipe, .smartZoom:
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
    /// A three-finger drag commits on the first movement (button down + pointer
    /// follows), so it swallows **every** three-finger stroke before any swipe
    /// threshold is reached — up, down and horizontal alike. This mirrors macOS:
    /// enabling three-finger drag there retires the whole three-finger swipe
    /// family (Mission Control / App Exposé move to four fingers, space
    /// switching to two).
    public var mutuallyExclusiveWith: [TrackpadGesture] {
        switch self {
        case .threeFingerDrag:
            return [.threeFingerSwipeUp, .threeFingerSwipeDown, .threeFingerSwipeHorizontal]
        case .threeFingerSwipeUp, .threeFingerSwipeDown, .threeFingerSwipeHorizontal:
            return [.threeFingerDrag]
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
    /// Two-finger double tap: the macOS smart-zoom toggle. Posting depends on a
    /// private Quartz field that must be verified on hardware first.
    case smartMagnify
    /// Two-finger horizontal flick posting an NSEvent swipe (page back/forward).
    /// Also gated on unverified private fields; the space-switch binding is the
    /// default for the same stroke.
    case swipePages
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
        TrackpadGestureRule(gesture: .twoFingerRightEdgeSwipe, enabled: false, binding: .system(.notificationCenter)),
        TrackpadGestureRule(gesture: .twoFingerHorizontalSwipe, enabled: false, binding: .none),
        TrackpadGestureRule(gesture: .smartZoom, enabled: false, binding: .none),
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

    /// The MacBook-style mapping this app now ships. Differences from the
    /// MacBook defaults that are deliberate or forced:
    ///
    /// - `.threeFingerDrag` ships off (like macOS, where it lives in
    ///   Accessibility): enabling it retires the whole three-finger swipe family
    ///   through `mutuallyExclusiveWith`.
    /// - `.threeFingerTap` is off: MacBook binds it to Look Up & Data Detectors,
    ///   which has no public trigger. The settings page can re-bind it to
    ///   Spotlight.
    /// - `.smartZoom` is off until the private Quartz field behind smart
    ///   magnify is verified on hardware (same situation as rotation).
    /// - `.fourFingerSwipeHorizontal` is an extra beyond the MacBook set (space
    ///   switching already lives on two/three fingers there); kept on as a
    ///   convenience.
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
        TrackpadGestureRule(gesture: .twoFingerRightEdgeSwipe, enabled: true, binding: .system(.notificationCenter)),
        TrackpadGestureRule(gesture: .twoFingerHorizontalSwipe, enabled: true, binding: .system(.switchSpace(.right))),
        TrackpadGestureRule(gesture: .smartZoom, enabled: false, binding: .smartMagnify),
        TrackpadGestureRule(gesture: .threeFingerSwipeUp, enabled: true, binding: .system(.missionControl)),
        TrackpadGestureRule(gesture: .threeFingerSwipeDown, enabled: true, binding: .system(.appExpose)),
        TrackpadGestureRule(gesture: .threeFingerSwipeHorizontal, enabled: true, binding: .system(.switchSpace(.right))),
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
    /// Span change (largest pairwise distance) a four-finger group needs before
    /// it counts as pinch-in/spread-out. Deliberately much larger than the
    /// two-finger `pinchDistanceChange`: the device reports one contact per
    /// report, so a swipe produces per-report transient span changes, and a
    /// two-digit threshold would hijack every four-finger swipe.
    public var fourFingerSpanChange: Double
    /// A two-finger contact must start inside this right-hand fraction of the pad
    /// to be an edge swipe for Notification Center.
    public var rightEdgeZoneRatio: Double
    /// Leftward centroid travel needed before a right-edge two-finger contact
    /// opens Notification Center.
    public var edgeSwipeDistance: Double
    /// Windowed centroid speed (pad units per second) a two-finger stroke must
    /// reach to count as a horizontal flick that switches spaces. A deliberate
    /// horizontal scroll drag stays an order of magnitude below this; a flick is
    /// a short burst. The pad's raw span is 2751 × 1771 units.
    public var spaceSwitchFlickSpeed: Double
    /// Fingers land one by one, so a contact group's count changes for a few
    /// hundred milliseconds. System gestures (three/four-finger swipes,
    /// pinch/spread, three-finger drag) arm only after the count has been
    /// stable this long — otherwise a three-finger swipe fires mid-placement
    /// and latches the whole group before a four-finger gesture can ever be
    /// recognized.
    public var swipeArmDelay: TimeInterval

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
        rightClickZoneRatio: Double = 0.72,
        fourFingerSpanChange: Double = 150,
        swipeArmDelay: TimeInterval = 0.08,
        rightEdgeZoneRatio: Double = 0.85,
        edgeSwipeDistance: Double = 150,
        spaceSwitchFlickSpeed: Double = 1500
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
        self.fourFingerSpanChange = fourFingerSpanChange
        self.swipeArmDelay = swipeArmDelay
        self.rightEdgeZoneRatio = rightEdgeZoneRatio
        self.edgeSwipeDistance = edgeSwipeDistance
        self.spaceSwitchFlickSpeed = spaceSwitchFlickSpeed
    }

    /// Defaults for a pad whose usable size is still unmeasured: the same digits
    /// that ship today. The S0 hardware capture decides whether the small
    /// physical span needs tighter travel thresholds.
    public static let currentBehavior = TrackpadThresholds()
}
