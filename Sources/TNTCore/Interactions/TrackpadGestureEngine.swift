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
    /// Two-finger rotation, phased like `magnify` so a target app can see the
    /// gesture start and end instead of staying in "rotating" state forever.
    /// Only emitted when the caller opts in; the Quartz field behind it is still
    /// unverified.
    case rotate(Double, GesturePhase)
    /// The dominant scroll axis of the current contact. Emitted only when axis
    /// lock is enabled.
    case scrollAxisLock(TrackpadTwoFingerAxis)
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

    /// Tunable boundaries. Defaults are the literals this engine shipped with,
    /// so introducing the struct cannot move a gesture boundary; S0's hardware
    /// capture decides whether the pad's real span needs tighter travels.
    private var thresholds: TrackpadThresholds
    /// Which gesture is bound to what. The engine only consults the binding of
    /// one of two three-finger swipes that are mutually exclusive.
    private var mapping: TrackpadGestureMapping
    /// Groups per-contact reports into `scanTime` ticks. Kept in lockstep with
    /// the report stream so later slices can evaluate multi-contact geometry
    /// per tick; recognition itself still runs per report (unchanged timeline).
    public private(set) var frames = TrackpadFrameBuilder()
    /// The most recent tick the builder **closed**, i.e. a complete view of one
    /// physical frame. Recognition that needs multi-contact geometry reads this
    /// and never the still-open `frames.currentTick`, because the open tick keeps
    /// growing while the device reports the rest of the fingers.
    ///
    /// `nil` until the first frame is closed. Reset by `reset()`.
    public private(set) var lastCompletedTick: TrackpadTick?
    /// The tick this very call closed, or `nil` when the call did not close one.
    ///
    /// `lastCompletedTick` above is a **latch**: once a frame closes, the value
    /// stays until the next one does. A consumer polling that property after
    /// every report therefore sees the *same* frame again and again — with a
    /// frozen report stream it re-read one frame eight times in the reviewer's
    /// reproduction. This event exists so "a frame just closed" and "here is the
    /// frame that was closed some time ago" cannot be confused.
    public private(set) var lastClosedTickEvent: TrackpadTick?
    /// Index of the tick `lastClosedTickEvent` closed, or `nil` when this call
    /// closed nothing.
    public private(set) var lastClosedTickEventIndex: UInt64?
    /// Whether the last report closed a frame, i.e. `lastClosedTickEvent != nil`.
    public var closedTickThisReport: Bool { lastClosedTickEvent != nil }
    /// Two-finger geometry track. Ships fully disabled; when every option is off
    /// it emits nothing, so recognition output is unchanged.
    private var twoFinger = TrackpadTwoFingerTrack()
    private var twoFingerOptions = TrackpadTwoFingerOptions.disabled

    public init() {
        self.init(thresholds: .currentBehavior, mapping: .currentBehavior)
    }

    public init(
        thresholds: TrackpadThresholds = .currentBehavior,
        mapping: TrackpadGestureMapping = .currentBehavior
    ) {
        self.thresholds = thresholds
        self.mapping = mapping
    }

    /// The mapping this engine was built with. Recognition still emits the
    /// shipped actions; the slice that wires App Exposé / launchpad reads the
    /// binding from here instead of hardcoding it a second time.
    public var gestureMapping: TrackpadGestureMapping { mapping }

    public var gestureThresholds: TrackpadThresholds { thresholds }

    public var twoFingerTrackingOptions: TrackpadTwoFingerOptions { twoFingerOptions }

    /// Enables the two-finger geometry features. Called from settings; the
    /// defaults keep everything off.
    ///
    /// Turning both switches off mid-contact has to **end** a running rotation
    /// session, not just forget it: `twoFinger.reset()` clears
    /// `rotationActive` without emitting anything, which left the target app in
    /// "rotating" state forever because it had seen `began` but never `ended`.
    /// The actions are returned so the caller posts them.
    @discardableResult
    public mutating func updateTwoFingerOptions(_ options: TrackpadTwoFingerOptions) -> [TrackpadAction] {
        twoFingerOptions = options
        guard !options.rotationEnabled, !options.axisLockEnabled else { return [] }
        var actions = twoFingerEndActions()
        twoFinger.reset()
        actions.append(contentsOf: endContinuousGestures())
        return actions
    }

    public mutating func updateThresholds(_ thresholds: TrackpadThresholds) {
        self.thresholds = thresholds
    }

    /// Swaps the mapping in place. Rebuilding the engine would drop the frame
    /// counter and the in-flight contact state, so S2/S4 change mappings here.
    public mutating func updateMapping(_ mapping: TrackpadGestureMapping) {
        self.mapping = mapping
    }

    /// Full reset. Also closes a running rotation session first, for the same
    /// reason as `updateTwoFingerOptions`: a reset that silently drops the
    /// `ended` phase leaves the app stuck in "rotating" state.
    @discardableResult
    public mutating func reset() -> [TrackpadAction] {
        let options = twoFingerOptions
        let actions = twoFingerEndActions()
        self = Self(thresholds: thresholds, mapping: mapping)
        twoFingerOptions = options
        return actions
    }

    public mutating func process(report: TouchpadReport, timestamp: TimeInterval) -> [TrackpadAction] {
        let update = frames.append(report, timestamp: timestamp)
        // Per-call event first, latch second: the event is cleared on every
        // report that closes nothing, so a poller cannot replay a stale frame.
        lastClosedTickEvent = update.completedTick
        lastClosedTickEventIndex = update.completedTickIndex
        if let completed = update.completedTick {
            lastCompletedTick = completed
        }
        var actions = process(sample: update.sample)
        // S2 consumes only the tick this call really closed, never the latch.
        if let completed = update.completedTick {
            actions.append(contentsOf: twoFingerActions(for: completed, timestamp: timestamp))
        }
        return actions
    }

    /// Fingers all lifted: the two-finger track closes its contact, which has to
    /// end a rotation session. Nothing is emitted while S2 is off.
    private mutating func twoFingerEndActions() -> [TrackpadAction] {
        let signals = twoFinger.endContact(options: twoFingerOptions)
        return signals.map(Self.trackpadAction(for:))
    }

    /// Turns a closed tick into the S2 signals. Returns nothing while every
    /// option is off, which is what keeps the default behavior identical.
    private mutating func twoFingerActions(for tick: TrackpadTick, timestamp: TimeInterval) -> [TrackpadAction] {
        // No early return when every option is off: `twoFingerOptions` *is*
        // `TrackpadTwoFingerOptions.disabled` at that point, so `consume` already
        // yields nothing while still keeping the dedupe/pairing baselines warm
        // (enabling at runtime must not start from a stale pair). The old guard
        // was a no-op with an identical call inside, so it is gone rather than
        // pretended to be covered.
        let signals = twoFinger.consume(tick: tick, options: twoFingerOptions, timestamp: timestamp)
        return signals.map(Self.trackpadAction(for:))
    }

    private static func trackpadAction(for signal: TrackpadTwoFingerSignal) -> TrackpadAction {
        switch signal {
        case .rotateBegan: return .rotate(0, .began)
        case .rotateChanged(let delta): return .rotate(delta, .changed)
        case .rotateEnded: return .rotate(0, .ended)
        case .axisLock(let axis): return .scrollAxisLock(axis)
        }
    }

    /// Report-level entry point after framing. Deliberately not public: the
    /// only supported way in is `process(report:timestamp:)`, which also keeps
    /// `frames` in lockstep. A public sample-only entry would silently leave
    /// `frames` empty for whoever calls it next.
    mutating func process(sample: TrackpadContactSample) -> [TrackpadAction] {
        let report = sample.report
        let timestamp = sample.timestamp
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

        for key in contacts.filter({ now - $0.value.lastTime > thresholds.contactStaleness }).map(\.key) {
            contacts.removeValue(forKey: key)
        }

        let count = contacts.count
        if report.button != physicalButtonDown {
            cancelTapDrag(actions: &actions)
            tapDragCandidate = false
            if report.button {
                let lowerRight = Double(report.x) > TouchpadReport.maximumX * thresholds.rightClickZoneRatio &&
                    Double(report.y) > TouchpadReport.maximumY * thresholds.rightClickZoneRatio
                physicalButtonRight = count >= 2 || lowerRight
                actions.append(physicalButtonRight ? .rightClick : .leftDown)
            } else if !physicalButtonRight {
                actions.append(.leftUp)
            }
            physicalButtonDown = report.button
            suppressTap = true
        }

        if count == 0 {
            actions.append(contentsOf: twoFingerEndActions())
            if groupActive {
                actions.append(contentsOf: endContinuousGestures())
                let duration = now - groupStart
                if tapDragging {
                    actions.append(.tapDragEnded)
                    lastTap = nil
                } else if !suppressTap && !physicalButtonDown && duration <= thresholds.tapMaximumDuration,
                   max(groupTravel, contactTravel) < thresholds.tapMaximumTravel {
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
               now - lastTap.time <= thresholds.doubleTapInterval,
               (lastTap.point - center).length <= thresholds.doubleTapDistance {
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
                    if abs(distance - initialDistance) > thresholds.pinchDistanceChange {
                        multiMode = .pinch
                    } else if groupTravel > thresholds.scrollTravel {
                        multiMode = .scroll
                    }
                }

                switch multiMode {
                case .scroll:
                    let filtered = axisFiltered(delta)
                    if filtered.length > 0 {
                        actions.append(.scroll(filtered, scrollBegan ? .changed : .began))
                        scrollBegan = true
                        suppressTap = true
                    }
                case .pinch:
                    if !zoomBegan {
                        actions.append(.magnify(0, .began))
                        zoomBegan = true
                    }
                    let magnification = (distance - previousDistance) / max(previousDistance, 1)
                    if abs(magnification) > thresholds.magnificationEpsilon {
                        actions.append(.magnify(magnification, .changed))
                    }
                    suppressTap = true
                case .undecided, .system:
                    break
                }
            }

        case 3 where !swipeSent:
            if let swipeOrigin, let direction = SwipeDirection.from(center - swipeOrigin, threshold: thresholds.swipeDistance) {
                switch direction {
                case .up: actions.append(.system(.missionControl))
                case .down: actions.append(.system(.showDesktop))
                case .left, .right: actions.append(.system(.switchApplication(direction)))
                }
                swipeSent = true
                suppressTap = true
            }

        case 4 where !swipeSent:
            if let swipeOrigin, let direction = SwipeDirection.from(center - swipeOrigin, threshold: thresholds.swipeDistance),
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

    /// Drops the minor axis once the contact is clearly one-directional.
    /// Returns `delta` untouched while axis lock is off, which keeps the default
    /// behavior identical.
    private func axisFiltered(_ delta: InputPoint) -> InputPoint {
        guard twoFingerOptions.axisLockEnabled, let axis = twoFinger.axis else { return delta }
        switch axis {
        case .horizontal: return InputPoint(x: delta.x, y: 0)
        case .vertical: return InputPoint(x: 0, y: delta.y)
        }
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
