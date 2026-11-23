import Foundation

public enum TouchAction: Equatable, Sendable {
    case tap(InputPoint, clickCount: Int)
    case directDragStarted(InputPoint)
    case directDragChanged(InputPoint)
    case directDragEnded(InputPoint)
    case rightClick(InputPoint)
    case pan(delta: InputPoint, location: InputPoint, phase: GesturePhase)
    case magnify(Double, phase: GesturePhase, location: InputPoint)
    case system(SystemAction)
}

/// Windows-style tablet interaction: tap on release, hold for context menu,
/// direct manipulation or panning, two-finger pinch, and system gestures.
public struct TouchGestureEngine: Sendable {
    private enum Mode: Sendable {
        case idle
        case pending
        case directDrag
        case oneFingerPan
        case multiple
        case waitForRelease
    }

    private enum MultiMode: Sendable {
        case undecided
        case pan
        case pinch
        case system
    }

    private var mode: Mode = .idle
    private var contactID: UInt8 = 0
    private var startPoint = InputPoint.zero
    private var lastPoint = InputPoint.zero
    private var startTime: TimeInterval = 0
    private var lastTap: (point: InputPoint, time: TimeInterval)?

    private var multiMode: MultiMode = .undecided
    private var lastCount = 0
    private var maximumContacts = 0
    private var lastCentroid = InputPoint.zero
    private var groupCentroid = InputPoint.zero
    private var swipeOrigin = InputPoint.zero
    private var groupStart: TimeInterval = 0
    private var groupTravel: Double = 0
    private var initialDistance: Double = 0
    private var previousDistance: Double = 0
    private var swipeSent = false
    private var panBegan = false
    private var zoomBegan = false

    public init() {}

    public mutating func reset() {
        self = Self()
    }

    public mutating func process(
        contacts: [(id: UInt8, point: InputPoint)],
        timestamp: TimeInterval,
        directDragAllowed: Bool
    ) -> [TouchAction] {
        let active = contacts.sorted { $0.id < $1.id }
        var actions: [TouchAction] = []

        if active.isEmpty {
            switch mode {
            case .pending:
                if timestamp - startTime < 0.35, (lastPoint - startPoint).length < 14 {
                    let isDouble = lastTap.map {
                        timestamp - $0.time < 0.32 && ($0.point - lastPoint).length < 32
                    } ?? false
                    actions.append(.tap(lastPoint, clickCount: isDouble ? 2 : 1))
                    lastTap = (lastPoint, timestamp)
                }
            case .directDrag:
                actions.append(.directDragEnded(lastPoint))
            case .oneFingerPan:
                actions.append(.pan(delta: .zero, location: lastPoint, phase: .ended))
            case .multiple:
                actions.append(contentsOf: endMultiple(location: lastCentroid))
            case .idle, .waitForRelease:
                break
            }
            resetGesture()
            return actions
        }

        if active.count == 1 {
            let current = active[0]
            switch mode {
            case .idle:
                beginPending(current, timestamp: timestamp)
            case .pending:
                guard contactID == current.id else {
                    beginPending(current, timestamp: timestamp)
                    return []
                }
                let elapsed = timestamp - startTime
                let total = current.point - startPoint
                if elapsed >= 0.55 && total.length < 14 {
                    mode = .waitForRelease
                    actions.append(.rightClick(startPoint))
                } else if total.length >= 12 {
                    if directDragAllowed {
                        mode = .directDrag
                        actions.append(.directDragStarted(startPoint))
                        actions.append(.directDragChanged(current.point))
                    } else {
                        mode = .oneFingerPan
                        actions.append(.pan(delta: current.point - lastPoint, location: current.point, phase: .began))
                    }
                }
                lastPoint = current.point
            case .directDrag:
                if current.point != lastPoint { actions.append(.directDragChanged(current.point)) }
                lastPoint = current.point
            case .oneFingerPan:
                let delta = current.point - lastPoint
                if delta.length > 0.01 {
                    actions.append(.pan(delta: delta, location: current.point, phase: .changed))
                }
                lastPoint = current.point
            case .multiple:
                actions.append(contentsOf: endMultiple(location: lastCentroid))
                mode = .waitForRelease
                lastPoint = current.point
            case .waitForRelease:
                lastPoint = current.point
            }
            return actions
        }

        if mode == .directDrag { actions.append(.directDragEnded(lastPoint)) }
        if mode == .oneFingerPan { actions.append(.pan(delta: .zero, location: lastPoint, phase: .ended)) }
        if mode == .waitForRelease { return actions }

        let center = centroid(active.map(\.point))
        let distance = Self.distance(active.map(\.point))
        if mode != .multiple {
            mode = .multiple
            multiMode = .undecided
            lastCount = 0
            maximumContacts = 0
            groupStart = timestamp
            groupTravel = 0
        }

        maximumContacts = max(maximumContacts, active.count)
        if active.count != lastCount {
            if multiMode == .pan { actions.append(.pan(delta: .zero, location: lastCentroid, phase: .ended)) }
            if multiMode == .pinch { actions.append(.magnify(0, phase: .ended, location: lastCentroid)) }
            // Once a system swipe fires, lifting or adding fingers must not
            // turn the remainder of that same contact group into a scroll.
            let systemSwipeCompleted = swipeSent
            multiMode = systemSwipeCompleted ? .system : (active.count >= 3 ? .system : .undecided)
            lastCentroid = center
            groupCentroid = center
            swipeOrigin = center
            groupTravel = 0
            initialDistance = distance
            previousDistance = distance
            swipeSent = systemSwipeCompleted
            panBegan = false
            zoomBegan = false
        }

        groupTravel = max(groupTravel, (center - groupCentroid).length)
        switch active.count {
        case 2:
            let delta = center - lastCentroid
            if multiMode == .undecided {
                if abs(distance - initialDistance) > 24 {
                    multiMode = .pinch
                } else if groupTravel > 8 {
                    multiMode = .pan
                }
            }
            if multiMode == .pan && delta.length > 0.01 {
                actions.append(.pan(delta: delta, location: center, phase: panBegan ? .changed : .began))
                panBegan = true
            } else if multiMode == .pinch {
                let magnification = (distance - previousDistance) / max(previousDistance, 1)
                if !zoomBegan {
                    actions.append(.magnify(0, phase: .began, location: center))
                    zoomBegan = true
                }
                if abs(magnification) > 0.0001 {
                    actions.append(.magnify(magnification, phase: .changed, location: center))
                }
            }

        case 3 where !swipeSent:
            if let direction = SwipeDirection.from(center - swipeOrigin, threshold: 90) {
                switch direction {
                case .up: actions.append(.system(.missionControl))
                case .down: actions.append(.system(.showDesktop))
                case .left, .right: actions.append(.system(.switchApplication(direction)))
                }
                swipeSent = true
            }

        case 4 where !swipeSent:
            if let direction = SwipeDirection.from(center - swipeOrigin, threshold: 90),
               direction == .left || direction == .right {
                actions.append(.system(.switchDesktop(direction)))
                swipeSent = true
            }

        default:
            break
        }

        lastCentroid = center
        previousDistance = distance
        lastCount = active.count
        return actions
    }

    private mutating func beginPending(_ contact: (id: UInt8, point: InputPoint), timestamp: TimeInterval) {
        mode = .pending
        contactID = contact.id
        startPoint = contact.point
        lastPoint = contact.point
        startTime = timestamp
    }

    private func endMultiple(location: InputPoint) -> [TouchAction] {
        switch multiMode {
        case .pan:
            return [.pan(delta: .zero, location: location, phase: .ended)]
        case .pinch:
            return [.magnify(0, phase: .ended, location: location)]
        case .undecided, .system:
            return []
        }
    }

    private mutating func resetGesture() {
        let tap = lastTap
        self = Self()
        lastTap = tap
    }

    private static func distance(_ points: [InputPoint]) -> Double {
        guard points.count == 2 else { return 0 }
        return (points[0] - points[1]).length
    }
}
