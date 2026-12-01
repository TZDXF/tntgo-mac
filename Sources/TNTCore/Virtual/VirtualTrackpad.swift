import CoreGraphics
import Foundation

/// Regions used by the floating virtual panels. The keyboard still has a drag
/// handle and resize grip; the virtual trackpad now consists only of `.move`.
/// Rectangles and points use flipped local coordinates (y down).
public enum VirtualPanelZone: Equatable, Sendable {
    case handle
    case move
    case leftButton
    case rightButton
    case resizeLeft
    case resizeRight
    case resizeBottom
    case none
}

public enum VirtualPointerButton: Equatable, Sendable {
    case left
    case right
}

public enum VirtualPointerAction: Equatable, Sendable {
    case movePointer(delta: CGPoint)
    case button(VirtualPointerButton, down: Bool, clickCount: Int)
}

public enum VirtualTrackpadInteraction: Equatable, Sendable {
    case idle
    case touching
    case longPress
    case doubleTapDrag
    case repositioning
}

/// A compact touch origin rather than a miniature absolute-position trackpad.
/// Every contact starts relative pointer movement from the visible origin.
public struct VirtualTrackpadLayout: Equatable, Sendable {
    public static let diameter: CGFloat = 88
    /// Extra distance beyond the visible ring in which a contact can pick up
    /// the origin. The hit area is circular, rather than a larger square.
    public static let touchHitSlop: CGFloat = 44
    public static let defaultSize = CGSize(width: diameter, height: diameter)
    public static let minimumSize = defaultSize

    public let bounds: CGRect

    public init(bounds: CGRect) {
        self.bounds = bounds
    }

    public var origin: CGPoint {
        CGPoint(x: bounds.midX, y: bounds.midY)
    }

    public func zone(at point: CGPoint) -> VirtualPanelZone {
        bounds.contains(point) ? .move : .none
    }

    /// Whether a new contact is close enough to pick up the visible origin.
    public static func touchHitAreaContains(_ point: CGPoint, frame: CGRect) -> Bool {
        if frame.contains(point) { return true }
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let radius = min(frame.width, frame.height) / 2 + touchHitSlop
        return hypot(point.x - centre.x, point.y - centre.y) <= radius
    }

    /// Frame used while a contact owns the origin: put its centre directly
    /// under the initial contact so relative movement starts without a jump.
    public func frame(centeredAt point: CGPoint) -> CGRect {
        CGRect(
            x: point.x - bounds.width / 2,
            y: point.y - bounds.height / 2,
            width: bounds.width,
            height: bounds.height
        )
    }

    /// Moves the centre indicator in the finger's direction, clamped inside the
    /// ring. Distances below the cap map one-to-one so small strokes are visible.
    public func indicatorOffset(for contactOffset: CGSize, maximumTravel: CGFloat = 22) -> CGSize {
        let distance = hypot(contactOffset.width, contactOffset.height)
        guard distance > 0, maximumTravel > 0 else { return .zero }
        let scale = min(distance, maximumTravel) / distance
        return CGSize(width: contactOffset.width * scale, height: contactOffset.height * scale)
    }
}

/// Relative-pointer and click recognizer for the on-screen touch origin.
///
/// A normal stroke moves the pointer without pressing a button. A quick tap
/// clicks on release, and a second quick tap emits click state 2. Moving during
/// the second contact presses the left button to start a drag. Like a native
/// trackpad's tap-drag, the held button starts a new
/// single-click drag sequence so WindowServer accepts title-bar movement.
/// Holding either contact still presses after `longPressInterval`, so subsequent
/// movement performs the same kind of normal drag.
/// A stationary five-second hold releases the button and hands the contact to
/// panel placement until the finger lifts.
/// `tick(timestamp:)` is deliberately independent of touch reports: a motionless
/// finger must be able to trigger a long press even when the HID device sends no
/// new frames.
public struct VirtualTrackpadEngine: Sendable {
    public static let doubleTapInterval: TimeInterval = 0.32
    public static let longPressInterval: TimeInterval = 0.45
    public static let repositionInterval: TimeInterval = 5
    public static let movementTolerance: CGFloat = 10

    private var zone: VirtualPanelZone = .none
    private var startPoint: CGPoint = .zero
    private var lastPoint: CGPoint = .zero
    private var startTime: TimeInterval = 0
    private var maximumTravel: CGFloat = 0
    private var secondContact = false
    private var buttonDown = false
    private var buttonClickCount = 1
    private var secondaryContactDown = false
    private var rightClickTriggered = false
    private var lastTap: (point: CGPoint, time: TimeInterval, clickCount: Int)?

    public private(set) var interaction: VirtualTrackpadInteraction = .idle

    public init() {}

    public var activeZone: VirtualPanelZone { zone }
    public var contactOffset: CGSize {
        guard zone == .move else { return .zero }
        return CGSize(width: lastPoint.x - startPoint.x, height: lastPoint.y - startPoint.y)
    }

    public mutating func begin(
        zone: VirtualPanelZone,
        at point: CGPoint,
        timestamp: TimeInterval
    ) -> [VirtualPointerAction] {
        self.zone = zone
        startPoint = point
        lastPoint = point
        startTime = timestamp
        maximumTravel = 0
        buttonDown = false
        buttonClickCount = 1
        secondContact = false
        secondaryContactDown = false
        rightClickTriggered = false
        interaction = zone == .move ? .touching : .idle

        guard zone == .move else {
            lastTap = nil
            return []
        }
        if let lastTap,
           timestamp - lastTap.time <= Self.doubleTapInterval,
           hypot(point.x - lastTap.point.x, point.y - lastTap.point.y) <= Self.movementTolerance * 3 {
            secondContact = true
            buttonClickCount = min(lastTap.clickCount + 1, 3)
        }
        return []
    }

    public mutating func move(to point: CGPoint) -> [VirtualPointerAction] {
        guard zone == .move, interaction != .repositioning else { return [] }
        let delta = CGPoint(x: point.x - lastPoint.x, y: point.y - lastPoint.y)
        lastPoint = point
        maximumTravel = max(
            maximumTravel,
            hypot(point.x - startPoint.x, point.y - startPoint.y)
        )

        var actions: [VirtualPointerAction] = []
        if !buttonDown, maximumTravel >= Self.movementTolerance {
            lastTap = nil
            if secondContact {
                buttonDown = true
                // Tap-drag is a new drag gesture, not the held half of a
                // double-click. clickState 2 selects text but WindowServer
                // does not start a title-bar drag from it.
                buttonClickCount = 1
                interaction = .doubleTapDrag
                actions.append(.button(.left, down: true, clickCount: buttonClickCount))
            }
        }
        if delta != .zero, buttonDown || maximumTravel >= Self.movementTolerance {
            actions.append(.movePointer(delta: delta))
        }
        return actions
    }

    public mutating func tick(timestamp: TimeInterval) -> [VirtualPointerAction] {
        guard zone == .move,
              interaction != .repositioning,
              !rightClickTriggered,
              maximumTravel < Self.movementTolerance else { return [] }
        let elapsed = timestamp - startTime
        if elapsed >= Self.repositionInterval {
            interaction = .repositioning
            lastTap = nil
            guard buttonDown else { return [] }
            buttonDown = false
            return [.button(.left, down: false, clickCount: buttonClickCount)]
        }
        guard !buttonDown, elapsed >= Self.longPressInterval else { return [] }
        buttonDown = true
        buttonClickCount = 1
        interaction = .longPress
        lastTap = nil
        return [.button(.left, down: true, clickCount: buttonClickCount)]
    }

    /// A second physical contact anywhere on the touchscreen is the virtual
    /// equivalent of a two-finger trackpad click. The primary finger may keep
    /// moving; a later tap re-arms after `secondaryTouchEnded()`.
    public mutating func secondaryTouch() -> [VirtualPointerAction] {
        guard zone == .move, interaction != .repositioning, !secondaryContactDown else { return [] }
        secondaryContactDown = true
        rightClickTriggered = true
        lastTap = nil
        secondContact = false
        interaction = .touching

        var actions: [VirtualPointerAction] = []
        if buttonDown {
            actions.append(.button(.left, down: false, clickCount: buttonClickCount))
            buttonDown = false
        }
        buttonClickCount = 1
        actions.append(.button(.right, down: true, clickCount: 1))
        actions.append(.button(.right, down: false, clickCount: 1))
        return actions
    }

    public mutating func secondaryTouchEnded() {
        secondaryContactDown = false
    }

    public mutating func end(timestamp: TimeInterval) -> [VirtualPointerAction] {
        guard zone != .none else { return [] }
        defer {
            zone = .none
            interaction = .idle
            buttonDown = false
            secondContact = false
            secondaryContactDown = false
            rightClickTriggered = false
        }

        if interaction == .repositioning || rightClickTriggered { return [] }
        if buttonDown {
            return [.button(.left, down: false, clickCount: buttonClickCount)]
        }
        guard zone == .move, maximumTravel < Self.movementTolerance else {
            lastTap = nil
            return []
        }

        let clickCount = secondContact ? buttonClickCount : 1
        if clickCount >= 3 {
            lastTap = nil
        } else {
            lastTap = (lastPoint, timestamp, clickCount)
        }
        return [
            .button(.left, down: true, clickCount: clickCount),
            .button(.left, down: false, clickCount: clickCount),
        ]
    }

    public mutating func reset() {
        self = Self()
    }
}
