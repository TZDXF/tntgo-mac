import Foundation

public enum TrackpadAction: Equatable, Sendable {
    case relativeMove(InputPoint)
    case leftDown
    case leftUp
    case leftClick
    case leftDoubleClick
    case leftTripleClick
    case tapDragStarted
    case tapDragEnded
    case rightClick
    case scroll(InputPoint, GesturePhase)
    case magnify(Double, GesturePhase)
    case system(SystemAction)
}

/// Windows Precision Touchpad-style recognition over TNT go's contact stream.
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
        case system
    }

    private var contacts: [UInt8: Contact] = [:]
    private var groupActive = false
    private var groupStart: TimeInterval = 0
    private var groupTravel: Double = 0
    private var contactTravel: Double = 0
    private var maximumContacts = 0
    private var lastCount = 0
    private var lastCentroid: InputPoint?
    private var groupCentroid = InputPoint.zero
    private var initialDistance: Double = 0
    private var previousDistance: Double = 0
    private var multiMode: MultiMode = .undecided
    private var scrollBegan = false
    private var zoomBegan = false
    private var swipeOrigin: InputPoint?
    private var swipeSent = false
    private var suppressTap = false
    private var physicalButtonDown = false
    private var physicalButtonRight = false
    private var lastTap: (point: InputPoint, time: TimeInterval, clickCount: Int)?
    private var tapDragCandidate = false
    private var tapCandidateClickCount = 1
    private var tapDragging = false

    private let doubleTapInterval: TimeInterval = 0.32
    private let doubleTapDistance: Double = 80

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
                contacts[id] = Contact(x: x, y: y, startX: x, startY: y, lastTime: now, travel: 0)
            }
        } else {
            contacts.removeValue(forKey: id)
        }

        for key in contacts.filter({ now - $0.value.lastTime > 0.08 }).map(\.key) {
            contacts.removeValue(forKey: key)
        }

        let count = contacts.count
        if report.button != physicalButtonDown {
            cancelTapDrag(actions: &actions)
            tapDragCandidate = false
            if report.button {
                let lowerRight = Double(report.x) > TouchpadReport.maximumX * 0.72 &&
                    Double(report.y) > TouchpadReport.maximumY * 0.72
                physicalButtonRight = count >= 2 || lowerRight
                actions.append(physicalButtonRight ? .rightClick : .leftDown)
            } else if !physicalButtonRight {
                actions.append(.leftUp)
            }
            physicalButtonDown = report.button
            suppressTap = true
        }

        if count == 0 {
            if groupActive {
                actions.append(contentsOf: endContinuousGestures())
                let duration = now - groupStart
                if tapDragging {
                    actions.append(.tapDragEnded)
                    lastTap = nil
                } else if !suppressTap && !physicalButtonDown && duration <= 0.25,
                   max(groupTravel, contactTravel) < 35 {
                    switch maximumContacts {
                    case 1:
                        let point = lastCentroid ?? groupCentroid
                        let clickCount = tapDragCandidate ? tapCandidateClickCount : 1
                        switch clickCount {
                        case 1: actions.append(.leftClick)
                        case 2: actions.append(.leftDoubleClick)
                        default: actions.append(.leftTripleClick)
                        }
                        lastTap = clickCount >= 3 ? nil : (point, now, clickCount)
                    case 2 where multiMode == .undecided: actions.append(.rightClick)
                    case 3 where !swipeSent: actions.append(.system(.spotlight))
                    case 4 where !swipeSent: actions.append(.system(.notificationCenter))
                    default: break
                    }
                }
            }
            resetGesture()
            return actions
        }

        let center = centroid(contacts.values.map { InputPoint(x: $0.x, y: $0.y) })
        let distance = Self.distance(contacts)
        if !groupActive {
            groupActive = true
            groupStart = now
            groupCentroid = center
            groupTravel = 0
            contactTravel = 0
            maximumContacts = count
            lastCount = 0
            multiMode = .undecided
            suppressTap = physicalButtonDown
            if count == 1, let lastTap,
               now - lastTap.time <= doubleTapInterval,
               (lastTap.point - center).length <= doubleTapDistance {
                tapDragCandidate = true
                tapCandidateClickCount = min(lastTap.clickCount + 1, 3)
            } else {
                tapDragCandidate = false
                tapCandidateClickCount = 1
            }
            // A tap only arms the immediately following contact group.
            lastTap = nil
        }
        maximumContacts = max(maximumContacts, count)

        if count != lastCount {
            actions.append(contentsOf: endContinuousGestures())
            if count != 1 {
                cancelTapDrag(actions: &actions)
                tapDragCandidate = false
            }
            // Once a system swipe fires, lifting fingers must not turn the
            // remainder of that same contact group into a scroll (mirrors the
            // TouchGestureEngine rule). Adding fingers back to 3+ still
            // re-arms a fresh swipe.
            let systemSwipeCompleted = swipeSent
            groupCentroid = center
            groupTravel = 0
            lastCentroid = center
            initialDistance = distance
            previousDistance = distance
            if count >= 3 {
                swipeOrigin = center
                swipeSent = false
                multiMode = .system
            } else if multiMode == .system {
                multiMode = systemSwipeCompleted ? .system : .undecided
                swipeSent = systemSwipeCompleted
            }
        }

        groupTravel = max(groupTravel, (center - groupCentroid).length)
        if let contact = contacts[id] { contactTravel = max(contactTravel, contact.travel) }

        switch count {
        case 1 where maximumContacts == 1:
            if let previous, report.tipSwitch {
                let delta = InputPoint(x: Double(report.x) - previous.x, y: Double(report.y) - previous.y)
                if delta.length > 0 {
                    if tapDragCandidate && !tapDragging {
                        tapDragging = true
                        suppressTap = true
                        actions.append(.tapDragStarted)
                    }
                    actions.append(.relativeMove(delta))
                }
            }

        case 2:
            if lastCount == 2, let lastCentroid {
                let delta = center - lastCentroid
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
                        actions.append(.scroll(delta, scrollBegan ? .changed : .began))
                        scrollBegan = true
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
                case .undecided, .system:
                    break
                }
            }

        case 3 where !swipeSent:
            if let swipeOrigin, let direction = SwipeDirection.from(center - swipeOrigin, threshold: 200) {
                switch direction {
                case .up: actions.append(.system(.missionControl))
                case .down: actions.append(.system(.showDesktop))
                case .left, .right: actions.append(.system(.switchApplication(direction)))
                }
                swipeSent = true
                suppressTap = true
            }

        case 4 where !swipeSent:
            if let swipeOrigin, let direction = SwipeDirection.from(center - swipeOrigin, threshold: 200),
               direction == .left || direction == .right {
                actions.append(.system(.switchDesktop(direction)))
                swipeSent = true
                suppressTap = true
            }

        default:
            break
        }

        lastCentroid = center
        previousDistance = distance
        lastCount = count
        return actions
    }

    private mutating func endContinuousGestures() -> [TrackpadAction] {
        var actions: [TrackpadAction] = []
        if scrollBegan { actions.append(.scroll(.zero, .ended)) }
        if zoomBegan { actions.append(.magnify(0, .ended)) }
        scrollBegan = false
        zoomBegan = false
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
        scrollBegan = false
        zoomBegan = false
        swipeOrigin = nil
        swipeSent = false
        suppressTap = false
        tapDragCandidate = false
        tapCandidateClickCount = 1
        tapDragging = false
    }

    private mutating func cancelTapDrag(actions: inout [TrackpadAction]) {
        if tapDragging { actions.append(.tapDragEnded) }
        tapDragging = false
    }

    private static func distance(_ contacts: [UInt8: Contact]) -> Double {
        guard contacts.count == 2, let first = contacts.values.first, let last = contacts.values.dropFirst().first else {
            return 0
        }
        return hypot(first.x - last.x, first.y - last.y)
    }
}
