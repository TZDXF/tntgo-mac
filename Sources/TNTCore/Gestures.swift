import Foundation

public struct InputPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static func +(lhs: Self, rhs: Self) -> Self {
        Self(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func -(lhs: Self, rhs: Self) -> Self {
        Self(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public var length: Double { hypot(x, y) }
}

public enum GesturePhase: Equatable, Sendable {
    case began
    case changed
    case ended
}

public enum SwipeDirection: Equatable, Sendable {
    case left
    case right
    case up
    case down
}

public enum TouchAction: Equatable, Sendable {
    case leftDown(InputPoint)
    case leftDrag(InputPoint)
    case leftUp(InputPoint)
    case rightClick(InputPoint)
    case scroll(delta: InputPoint, location: InputPoint, phase: GesturePhase)
    case swipe(SwipeDirection)
}

public struct TouchGestureEngine: Sendable {
    private enum Mode: Sendable {
        case idle
        case one(UInt8)
        case multiple
        case waitForRelease
    }

    private var mode: Mode = .idle
    private var lastPoint = InputPoint(x: 0, y: 0)
    private var lastCentroid = InputPoint(x: 0, y: 0)
    private var multiStartCentroid = InputPoint(x: 0, y: 0)
    private var multiStartTime: TimeInterval = 0
    private var multiTravel: Double = 0
    private var maximumContacts = 0
    private var scrolling = false
    private var swipeSent = false

    public init() {}

    public mutating func reset() {
        self = Self()
    }

    public mutating func process(
        contacts: [(id: UInt8, point: InputPoint)],
        timestamp: TimeInterval
    ) -> [TouchAction] {
        let active = contacts.sorted { $0.id < $1.id }
        var actions: [TouchAction] = []

        if active.isEmpty {
            switch mode {
            case .one:
                actions.append(.leftUp(lastPoint))
            case .multiple:
                if maximumContacts == 2 && !scrolling && !swipeSent,
                   timestamp - multiStartTime <= 0.25, multiTravel < 18 {
                    actions.append(.rightClick(lastCentroid))
                }
                if scrolling {
                    actions.append(.scroll(delta: InputPoint(x: 0, y: 0), location: lastCentroid, phase: .ended))
                }
            case .idle, .waitForRelease:
                break
            }
            reset()
            return actions
        }

        if active.count == 1 {
            let current = active[0]
            switch mode {
            case .idle:
                mode = .one(current.id)
                lastPoint = current.point
                actions.append(.leftDown(current.point))
            case .one(let id):
                if id == current.id {
                    if current.point != lastPoint {
                        actions.append(.leftDrag(current.point))
                    }
                } else {
                    actions.append(.leftUp(lastPoint))
                    actions.append(.leftDown(current.point))
                }
                mode = .one(current.id)
                lastPoint = current.point
            case .multiple, .waitForRelease:
                if scrolling {
                    actions.append(.scroll(delta: InputPoint(x: 0, y: 0), location: lastCentroid, phase: .ended))
                    scrolling = false
                }
                mode = .waitForRelease
                lastPoint = current.point
            }
            return actions
        }

        let centroid = Self.centroid(active.map(\.point))
        if case .one = mode {
            actions.append(.leftUp(lastPoint))
            beginMultiple(at: centroid, timestamp: timestamp, count: active.count)
            return actions
        }

        if case .idle = mode {
            beginMultiple(at: centroid, timestamp: timestamp, count: active.count)
            return actions
        }

        if case .waitForRelease = mode { return actions }

        maximumContacts = max(maximumContacts, active.count)
        multiTravel = max(multiTravel, (centroid - multiStartCentroid).length)
        let delta = centroid - lastCentroid

        if active.count == 2 {
            if delta.length > 0.01 {
                actions.append(.scroll(
                    delta: delta,
                    location: centroid,
                    phase: scrolling ? .changed : .began
                ))
                scrolling = true
            }
        } else if active.count == 3, !swipeSent {
            let total = centroid - multiStartCentroid
            if let direction = Self.swipeDirection(for: total, threshold: 90) {
                actions.append(.swipe(direction))
                swipeSent = true
            }
        }

        lastCentroid = centroid
        return actions
    }

    private mutating func beginMultiple(at point: InputPoint, timestamp: TimeInterval, count: Int) {
        mode = .multiple
        lastCentroid = point
        multiStartCentroid = point
        multiStartTime = timestamp
        multiTravel = 0
        maximumContacts = count
        scrolling = false
        swipeSent = false
    }

    private static func centroid(_ points: [InputPoint]) -> InputPoint {
        let total = points.reduce(InputPoint(x: 0, y: 0), +)
        return InputPoint(x: total.x / Double(points.count), y: total.y / Double(points.count))
    }

    fileprivate static func swipeDirection(for delta: InputPoint, threshold: Double) -> SwipeDirection? {
        if abs(delta.x) > abs(delta.y), abs(delta.x) >= threshold {
            return delta.x > 0 ? .right : .left
        }
        if abs(delta.y) >= threshold {
            return delta.y > 0 ? .down : .up
        }
        return nil
    }
}

public enum TrackpadAction: Equatable, Sendable {
    case relativeMove(InputPoint)
    case leftDown
    case leftUp
    case leftClick
    case rightClick
    case scroll(InputPoint)
    case magnify(Double, GesturePhase)
    case swipe(SwipeDirection)
}

public struct TrackpadGestureEngine: Sendable {
    private struct Contact: Sendable {
        var x: Double
        var y: Double
        let startX: Double
        let startY: Double
        var lastTime: TimeInterval
        var travel: Double
    }

    private enum MultiMode: Sendable {
        case undecided
        case scroll
        case pinch
        case swipe
    }

    private var contacts: [UInt8: Contact] = [:]
    private var groupActive = false
    private var groupStart: TimeInterval = 0
    private var groupTravel: Double = 0
    private var contactTravel: Double = 0
    private var maximumContacts = 0
    private var lastCount = 0
    private var lastCentroid: InputPoint?
    private var groupCentroid = InputPoint(x: 0, y: 0)
    private var initialDistance: Double = 0
    private var previousDistance: Double = 0
    private var multiMode: MultiMode = .undecided
    private var zoomBegan = false
    private var swipeOrigin: InputPoint?
    private var swipeSent = false
    private var suppressTap = false
    private var physicalButtonDown = false
    private var physicalButtonRight = false

    public init() {}

    public mutating func reset() {
        self = Self()
    }

    public mutating func process(report: TouchpadReport, timestamp: TimeInterval) -> [TrackpadAction] {
        let id = report.contactID
        let previous = contacts[id]
        let now = timestamp
        var actions: [TrackpadAction] = []

        if report.tipSwitch {
            let x = Double(report.x)
            let y = Double(report.y)
            if var contact = previous {
                contact.travel = max(contact.travel, hypot(x - contact.startX, y - contact.startY))
                contact.x = x
                contact.y = y
                contact.lastTime = now
                contacts[id] = contact
            } else {
                contacts[id] = Contact(
                    x: x, y: y, startX: x, startY: y, lastTime: now, travel: 0
                )
            }
        } else {
            contacts.removeValue(forKey: id)
        }

        let stale = contacts.filter { now - $0.value.lastTime > 0.08 }.map(\.key)
        for key in stale { contacts.removeValue(forKey: key) }

        let count = contacts.count
        if report.button != physicalButtonDown {
            if report.button {
                physicalButtonRight = count >= 2
                actions.append(physicalButtonRight ? .rightClick : .leftDown)
            } else if !physicalButtonRight {
                actions.append(.leftUp)
            }
            physicalButtonDown = report.button
            suppressTap = true
        }

        if count == 0 {
            if groupActive {
                if zoomBegan { actions.append(.magnify(0, .ended)) }
                let duration = now - groupStart
                if !suppressTap && !physicalButtonDown && duration <= 0.22,
                   max(groupTravel, contactTravel) < 35 {
                    if maximumContacts == 1 {
                        actions.append(.leftClick)
                    } else if maximumContacts == 2 && multiMode == .undecided {
                        actions.append(.rightClick)
                    }
                }
            }
            resetGesture()
            return actions
        }

        let centroid = Self.centroid(contacts.values.map { InputPoint(x: $0.x, y: $0.y) })
        let distance = Self.distance(contacts)
        if !groupActive {
            groupActive = true
            groupStart = now
            groupCentroid = centroid
            groupTravel = 0
            maximumContacts = count
            lastCount = 0
            multiMode = .undecided
            suppressTap = physicalButtonDown
        }
        maximumContacts = max(maximumContacts, count)

        if count != lastCount {
            groupCentroid = centroid
            groupTravel = 0
            lastCentroid = centroid
            initialDistance = distance
            previousDistance = distance
            if count >= 3 {
                swipeOrigin = centroid
                swipeSent = false
                multiMode = .swipe
            }
        }

        groupTravel = max(groupTravel, (centroid - groupCentroid).length)
        if let contact = contacts[id] {
            contactTravel = max(contactTravel, contact.travel)
        }

        switch count {
        case 1 where maximumContacts == 1:
            if let previous, report.tipSwitch {
                let delta = InputPoint(x: Double(report.x) - previous.x, y: Double(report.y) - previous.y)
                if delta.length > 0 { actions.append(.relativeMove(delta)) }
            }

        case 2:
            if lastCount == 2, let lastCentroid {
                let delta = centroid - lastCentroid
                if multiMode == .undecided {
                    if abs(distance - initialDistance) > 30 {
                        multiMode = .pinch
                    } else if groupTravel > 12 {
                        multiMode = .scroll
                    }
                }

                switch multiMode {
                case .scroll:
                    if delta.length > 0 {
                        actions.append(.scroll(delta))
                        suppressTap = true
                    }
                case .pinch:
                    if !zoomBegan {
                        actions.append(.magnify(0, .began))
                        zoomBegan = true
                    }
                    let magnification = (distance - previousDistance) / max(previousDistance, 1)
                    if abs(magnification) > 0.0001 {
                        actions.append(.magnify(magnification, .changed))
                    }
                    suppressTap = true
                case .undecided, .swipe:
                    break
                }
            }

        default:
            if count >= 3, !swipeSent, let swipeOrigin {
                let delta = centroid - swipeOrigin
                if let direction = TouchGestureEngine.swipeDirection(for: delta, threshold: 200) {
                    actions.append(.swipe(direction))
                    swipeSent = true
                    suppressTap = true
                }
            }
        }

        lastCentroid = centroid
        previousDistance = distance
        lastCount = count
        return actions
    }

    private mutating func resetGesture() {
        contacts.removeAll()
        groupActive = false
        groupTravel = 0
        contactTravel = 0
        maximumContacts = 0
        lastCount = 0
        lastCentroid = nil
        initialDistance = 0
        previousDistance = 0
        multiMode = .undecided
        zoomBegan = false
        swipeOrigin = nil
        swipeSent = false
        suppressTap = false
    }

    private static func centroid(_ points: [InputPoint]) -> InputPoint {
        let total = points.reduce(InputPoint(x: 0, y: 0), +)
        return InputPoint(x: total.x / Double(points.count), y: total.y / Double(points.count))
    }

    private static func distance(_ contacts: [UInt8: Contact]) -> Double {
        guard contacts.count == 2, let first = contacts.values.first, let last = contacts.values.dropFirst().first else {
            return 0
        }
        return hypot(first.x - last.x, first.y - last.y)
    }
}
