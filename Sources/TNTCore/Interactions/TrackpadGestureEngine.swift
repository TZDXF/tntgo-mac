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
    /// Two-finger double tap on a page or document: the macOS smart-zoom
    /// toggle. No phase — the native event is a discrete notification. Posting
    /// depends on a private Quartz field that `TrackpadActionGate` gates.
    case smartMagnify
    /// A synthetic NSEvent swipe (page back/forward) from a two-finger
    /// horizontal flick when the mapping binds the stroke to pages instead of
    /// spaces. Gated the same way as smart zoom.
    case pageSwipe(SwipeDirection)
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
    /// Cross-group chain for smart zoom: the previous two-finger tap, consumed
    /// when the next contact group enters two-finger territory. Mirrors `lastTap`,
    /// which is why it must survive `resetGesture` (a double tap is two groups).
    private var lastTwoFingerTap: (point: InputPoint, time: TimeInterval)?
    private var twoFingerTapCandidate = false
    /// Centroid of the most recent frame that still had **both** fingers down.
    /// `lastCentroid` is overwritten by the surviving finger when a two-finger
    /// tap lifts one finger first, which would record a 130-unit-off tap point
    /// and break the smart-zoom chain; this is the honest last pair position.
    private var lastTwoFingerCentroid: InputPoint?
    /// Latch for the two-finger horizontal flick that switches spaces: one
    /// switch per contact group, and the rest of that stroke stops scrolling.
    private var spaceSwitchSent = false
    /// Recent two-finger centroid deltas for the flick velocity window.
    private var recentTwoFingerDeltas: [(time: TimeInterval, delta: InputPoint)] = []
    /// Whether the contact group's **first** report landed in the right-edge
    /// band, the precondition for the Notification Center edge swipe.
    private var groupStartedAtRightEdge = false
    private var edgeSwipeOrigin = InputPoint.zero
    private var edgeSwipeSent = false
    /// macOS-style three-finger drag session: button held, pointer follows the
    /// contact centroid. Ended by count changes, finger lift, button edges.
    private var threeFingerDragActive = false
    private var fourFingerOrigin: [UInt8: InputPoint]?
    private var fourFingerUpdatedIDs: Set<UInt8> = []
    /// Centroid captured when the third finger landed. Promoted to
    /// `swipeOrigin` once the count has been stable for `swipeArmDelay`.
    private var swipeArmCandidate: InputPoint?
    private var lastCountChangeAt: TimeInterval = 0

    /// Tunable boundaries. Defaults are the literals this engine shipped with,
    /// so introducing the struct cannot move a gesture boundary; S0's hardware
    /// capture decides whether the pad's real span needs tighter travels.
    private var thresholds: TrackpadThresholds
    /// Which gesture is bound to what. The engine only consults the binding of
    /// one of two three-finger swipes that are mutually exclusive.
    private var mapping: TrackpadGestureMapping
    /// Groups per-contact reports into `scanTime` ticks for the two-finger
    /// geometry track and diagnostics.
    public private(set) var frames = TrackpadFrameBuilder()
    /// The most recent tick closed by the frame builder. The open tick can
    /// still grow while the device reports the rest of the fingers.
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

    /// Latest device coordinates for the contacts still down, keyed by HID contact ID.
    public var activeContactPositions: [UInt8: InputPoint] {
        contacts.mapValues { InputPoint(x: $0.x, y: $0.y) }
    }

    public var hasActiveInput: Bool { !contacts.isEmpty || physicalButtonDown }

    /// The gesture recognized while processing the latest report, independent of its action binding.
    public private(set) var recognizedGestureThisReport: TrackpadGesture?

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

    /// Closes ongoing gesture actions while keeping the current contacts available for recognition.
    public mutating func endActiveGestures() -> [TrackpadAction] {
        var actions = twoFingerEndActions()
        actions.append(contentsOf: endContinuousGestures())
        cancelTapDrag(actions: &actions)
        endThreeFingerDrag(actions: &actions)
        return actions
    }

    /// Full reset. Also closes a running rotation session first, for the same
    /// reason as `updateTwoFingerOptions`: a reset that silently drops the
    /// `ended` phase leaves the app stuck in "rotating" state. A running
    /// three-finger drag releases its button for the same reason — a reset that
    /// drops the up leaves the left button held in WindowServer.
    @discardableResult
    public mutating func reset() -> [TrackpadAction] {
        let options = twoFingerOptions
        var actions = twoFingerEndActions()
        if threeFingerDragActive {
            actions.append(.leftUp)
            threeFingerDragActive = false
        }
        self = Self(thresholds: thresholds, mapping: mapping)
        twoFingerOptions = options
        return actions
    }

    public mutating func process(report: TouchpadReport, timestamp: TimeInterval) -> [TrackpadAction] {
        recognizedGestureThisReport = nil
        let update = frames.append(report, timestamp: timestamp)
        // Per-call event first, latch second: the event is cleared on every
        // report that closes nothing, so a poller cannot replay a stale frame.
        lastClosedTickEvent = update.completedTick
        lastClosedTickEventIndex = update.completedTickIndex
        if let completed = update.completedTick {
            lastCompletedTick = completed
        }
        var actions = process(sample: update.sample)
        // A closed tick can contain just the two fingers that were first down
        // or last up in a multi-finger group.
        if maximumContacts == 2, let completed = update.completedTick {
            actions.append(contentsOf: twoFingerActions(for: completed, timestamp: timestamp))
        }
        return actions
    }

    /// Ends any active rotation when the contact group ends or grows past two.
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
        let signals = twoFinger.consume(
            tick: tick, options: twoFingerOptions, timestamp: timestamp, rotationArmDelay: thresholds.swipeArmDelay
        )
        // Only an angular change past the track's dead zone counts as a gesture here.
        if recognizedGestureThisReport == nil, signals.contains(where: {
            if case .rotateChanged = $0 { return true }
            return false
        }) {
            recognizedGestureThisReport = .twoFingerRotate
        }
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
            endThreeFingerDrag(actions: &actions)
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
                endThreeFingerDrag(actions: &actions)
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
                        case 1:
                            actions.append(.leftClick)
                            recognizedGestureThisReport = .singleTap
                        case 2:
                            actions.append(.leftDoubleClick)
                            recognizedGestureThisReport = .doubleTap
                        default:
                            actions.append(.leftTripleClick)
                            recognizedGestureThisReport = .tripleTap
                        }
                        lastTap = clickCount >= 3 ? nil : (point, now, clickCount)
                    case 2 where multiMode == .undecided:
                        // Two-finger tap: a single tap is a secondary click; the
                        // second tap inside the double-tap window is the macOS
                        // smart zoom instead. Only the non-smart-zoom taps feed
                        // the chain, so the tap after a smart zoom stays a
                        // plain secondary click.
                        let point = lastTwoFingerCentroid ?? lastCentroid ?? groupCentroid
                        if twoFingerTapCandidate, mapping.isEnabled(.smartZoom) {
                            actions.append(.smartMagnify)
                            recognizedGestureThisReport = .smartZoom
                            twoFingerTapCandidate = false
                        } else {
                            actions.append(.rightClick)
                            recognizedGestureThisReport = .twoFingerTap
                            lastTwoFingerTap = (point, now)
                        }
                    case 3 where !swipeSent && maximumContacts < 4:
                        if let action = systemActionIfEnabled(.threeFingerTap, direction: .up) {
                            actions.append(.system(action))
                            recognizedGestureThisReport = .threeFingerTap
                        }
                    case 4 where !swipeSent:
                        if let action = systemActionIfEnabled(.fourFingerTap, direction: .up) {
                            actions.append(.system(action))
                            recognizedGestureThisReport = .fourFingerTap
                        }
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
            // The edge swipe needs the group's *first* position: a contact that
            // did not start in the right-edge band never opens Notification
            // Center, no matter where it moves afterwards.
            groupStartedAtRightEdge = Double(report.x) >= TouchpadReport.maximumX * thresholds.rightEdgeZoneRatio
            edgeSwipeOrigin = center
            edgeSwipeSent = false
            spaceSwitchSent = false
            recentTwoFingerDeltas = []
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
        let fourFingerGestureCompleted = swipeSent && maximumContacts >= 4
        maximumContacts = max(maximumContacts, count)
        let replacedFourFingerContact = count == 4 && report.tipSwitch && previous == nil

        if count != lastCount || replacedFourFingerContact {
            actions.append(contentsOf: endContinuousGestures())
            if count != 1 {
                cancelTapDrag(actions: &actions)
                tapDragCandidate = false
            }
            groupCentroid = center
            groupTravel = 0
            lastCentroid = center
            initialDistance = distance
            previousDistance = distance
            // A membership change invalidates the geometry baseline and
            // restarts the settling period.
            swipeArmCandidate = nil
            fourFingerOrigin = nil
            fourFingerUpdatedIDs.removeAll(keepingCapacity: true)
            lastCountChangeAt = now
            if count >= 3 {
                actions.append(contentsOf: twoFingerEndActions())
                swipeOrigin = nil
                swipeSent = fourFingerGestureCompleted
                multiMode = .system
                if count == 3 { swipeArmCandidate = center }
            }
            // Flick and edge sessions exist only while exactly two fingers are
            // down; a count change discards both and the velocity window.
            if count != 2 {
                spaceSwitchSent = false
                edgeSwipeSent = false
                recentTwoFingerDeltas = []
            }
            // A three-finger interlude must not chain into the next two-finger
            // tap's smart zoom — but a single-finger lead-in must keep the chain
            // alive, because every two-finger contact group starts as one finger.
            if count >= 3 {
                lastTwoFingerTap = nil
                twoFingerTapCandidate = false
            }
            // A second finger inside the smart-zoom window arms the candidate,
            // exactly like `tapDragCandidate` does for the single-finger chain.
            if count == 2, let lastTwoFingerTap,
               now - lastTwoFingerTap.time <= thresholds.doubleTapInterval,
               (lastTwoFingerTap.point - center).length <= thresholds.doubleTapDistance {
                twoFingerTapCandidate = true
            } else if count == 2 {
                twoFingerTapCandidate = false
            }
            if count == 2 { lastTwoFingerTap = nil }
        }

        // Arm the system gestures once the finger count has settled, and start
        // the three-finger drag with them: a drag that armed mid-placement
        // would press the button transiently while a fourth finger is still
        // landing, and a swipe fired mid-placement would latch the group and
        // swallow the four-finger gesture entirely.
        if count == 3, let candidate = swipeArmCandidate,
           now - lastCountChangeAt >= thresholds.swipeArmDelay {
            swipeOrigin = candidate
            swipeArmCandidate = nil
        }
        if threeFingerDragActive {
            if count != 3 { endThreeFingerDrag(actions: &actions) }
        } else if count == 3, maximumContacts == 3, mapping.isEnabled(.threeFingerDrag), swipeOrigin != nil {
            threeFingerDragActive = true
            suppressTap = true
            actions.append(.leftDown)
            recognizedGestureThisReport = .threeFingerDrag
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
                        recognizedGestureThisReport = .tapDrag
                    } else if !tapDragging && !physicalButtonDown {
                        recognizedGestureThisReport = .singleFingerMove
                    }
                    actions.append(.relativeMove(delta))
                }
            }

        case 2 where maximumContacts == 2:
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
                    // A fired edge swipe or space switch owns the rest of the
                    // stroke: the scroll session was already closed and further
                    // movement must not resume scrolling.
                    guard !edgeSwipeSent, !spaceSwitchSent else { break }
                    // Notification Center edge swipe first: starting inside the
                    // right-edge band is the stronger signal, and its travel
                    // threshold is far below flick speed.
                    if let edge = edgeSwipeAction(center: center) {
                        actions.append(contentsOf: endContinuousGestures())
                        actions.append(edge)
                        recognizedGestureThisReport = .twoFingerRightEdgeSwipe
                        edgeSwipeSent = true
                        suppressTap = true
                        break
                    }
                    // Then the horizontal flick: a short fast burst of centroid
                    // travel that is clearly horizontal switches spaces (or,
                    // when the mapping binds it so, posts a page swipe). A slow
                    // deliberate horizontal drag stays a scroll.
                    recordTwoFingerDelta(delta, now: now)
                    if let flick = flickAction(now: now) {
                        actions.append(contentsOf: endContinuousGestures())
                        actions.append(flick)
                        recognizedGestureThisReport = .twoFingerHorizontalSwipe
                        spaceSwitchSent = true
                        suppressTap = true
                        break
                    }
                    let filtered = axisFiltered(delta)
                    if filtered.length > 0 {
                        actions.append(.scroll(filtered, scrollBegan ? .changed : .began))
                        if !scrollBegan { recognizedGestureThisReport = .twoFingerScroll }
                        scrollBegan = true
                        suppressTap = true
                    }
                case .pinch:
                    if !zoomBegan {
                        actions.append(.magnify(0, .began))
                        recognizedGestureThisReport = .twoFingerPinch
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

        case 3:
            if threeFingerDragActive {
                // Drag: the button is already down, the pointer follows the
                // contact centroid. `lastCentroid` was reset to `center` on the
                // frame the drag started, so the first frame contributes no jump.
                if let lastCentroid {
                    let delta = center - lastCentroid
                    if delta.length > 0 { actions.append(.relativeMove(delta)) }
                }
            } else if !swipeSent, maximumContacts < 4, let swipeOrigin,
                      let direction = SwipeDirection.from(center - swipeOrigin, threshold: thresholds.swipeDistance) {
                // `maximumContacts < 4`: once four contacts were seen in this
                // group the group belongs to the four-finger gestures — a
                // three-finger swipe firing here would make every four-finger
                // operation look like a three-finger one.
                let gesture: TrackpadGesture
                switch direction {
                case .up: gesture = .threeFingerSwipeUp
                case .down: gesture = .threeFingerSwipeDown
                case .left, .right: gesture = .threeFingerSwipeHorizontal
                }
                if let action = systemActionIfEnabled(gesture, direction: Self.actionDirection(for: direction)) {
                    actions.append(.system(action))
                    recognizedGestureThisReport = gesture
                    swipeSent = true
                    suppressTap = true
                }
            }

        case 4 where !swipeSent && report.tipSwitch && lastCount == 4 && !replacedFourFingerContact:
            if let (gesture, direction) = fourFingerGesture(updatedID: id, timestamp: now) {
                recognizedGestureThisReport = gesture
                swipeSent = true
                suppressTap = true
                if let action = systemActionIfEnabled(gesture, direction: Self.actionDirection(for: direction)) {
                    actions.append(.system(action))
                }
            }

        default:
            break
        }

        lastCentroid = center
        if count >= 2 { lastTwoFingerCentroid = center }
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

    /// Adds one two-finger centroid delta to the flick velocity window
    /// (~0.12 s, matching the poster's scroll-velocity window) and prunes it.
    private mutating func recordTwoFingerDelta(_ delta: InputPoint, now: TimeInterval) {
        recentTwoFingerDeltas.append((now, delta))
        recentTwoFingerDeltas.removeAll { now - $0.time > 0.12 }
        if recentTwoFingerDeltas.count > 12 {
            recentTwoFingerDeltas.removeFirst(recentTwoFingerDeltas.count - 12)
        }
    }

    /// The Notification Center edge swipe, if this stroke qualifies: the group
    /// must have started inside the right-edge band and the centroid must have
    /// travelled clearly leftwards past `edgeSwipeDistance`.
    private func edgeSwipeAction(center: InputPoint) -> TrackpadAction? {
        let travel = center - edgeSwipeOrigin
        guard groupStartedAtRightEdge else { return nil }
        guard travel.x <= -thresholds.edgeSwipeDistance, abs(travel.x) > abs(travel.y) else { return nil }
        return systemActionIfEnabled(.twoFingerRightEdgeSwipe, direction: .left).map { .system($0) }
    }

    /// The horizontal flick action, if the velocity window qualifies: a clearly
    /// horizontal net travel (≥ 4× dominance, the same ratio the axis lock uses)
    /// at or above `spaceSwitchFlickSpeed`. The mapping decides what the stroke
    /// produces — space switching by default, a page swipe when so bound.
    private func flickAction(now: TimeInterval) -> TrackpadAction? {
        guard let first = recentTwoFingerDeltas.first, recentTwoFingerDeltas.count >= 2 else { return nil }
        let duration = now - first.time
        guard duration > 0.02 else { return nil }
        // Drop the first delta like the poster's scroll-velocity window does:
        // it belongs to the interval *before* the window's first timestamp, so
        // counting it divides k movements by k-1 intervals and inflates slow
        // scrolls past the flick threshold.
        let net = recentTwoFingerDeltas.dropFirst().reduce(InputPoint.zero) { $0 + $1.delta }
        guard abs(net.x) > abs(net.y) * 4 else { return nil }
        guard abs(net.x) / duration >= thresholds.spaceSwitchFlickSpeed else { return nil }
        guard mapping.isEnabled(.twoFingerHorizontalSwipe) else { return nil }
        let direction = Self.actionDirection(for: net.x > 0 ? .right : .left)
        switch mapping.binding(for: .twoFingerHorizontalSwipe) {
        case .system(.switchSpace): return .system(.switchDesktop(direction))
        case .swipePages: return .pageSwipe(direction)
        default: return nil
        }
    }

    /// The `SystemAction` a gesture's mapping binding produces, if any. The
    /// gesture must be enabled — a disabled rule keeps its descriptive binding,
    /// and only `isEnabled` separates "off" from "bound but off". Direction
    /// placeholders in the preset (`switchSpace(.right)`) are replaced by the
    /// stroke's real direction.
    private func systemActionIfEnabled(_ gesture: TrackpadGesture, direction: SwipeDirection) -> SystemAction? {
        guard mapping.isEnabled(gesture) else { return nil }
        return Self.systemAction(for: mapping.binding(for: gesture), direction: direction)
    }

    /// Horizontal strokes follow direct manipulation, as on a touchscreen:
    /// moving fingers right pulls content right and therefore switches left.
    private static func actionDirection(for physicalDirection: SwipeDirection) -> SwipeDirection {
        switch physicalDirection {
        case .left: return .right
        case .right: return .left
        case .up, .down: return physicalDirection
        }
    }

    public static func systemAction(for binding: TrackpadGestureBinding, direction: SwipeDirection) -> SystemAction? {
        guard case .system(let command) = binding else { return nil }
        switch command {
        case .missionControl: return .missionControl
        case .appExpose: return .appExpose
        case .showDesktop: return .showDesktop
        case .switchSpace: return .switchDesktop(direction)
        case .switchApplication: return .switchApplication(direction)
        case .launchpad: return .launchpad
        case .spotlight: return .spotlight
        case .notificationCenter: return .notificationCenter
        }
    }

    private mutating func fourFingerGesture(
        updatedID: UInt8, timestamp: TimeInterval
    ) -> (TrackpadGesture, SwipeDirection)? {
        // Each report updates one finger. Wait for all four IDs to refresh
        // before comparing shapes, even if scanTime stalls or never groups them.
        fourFingerUpdatedIDs.insert(updatedID)
        guard fourFingerUpdatedIDs.count == 4 else { return nil }
        fourFingerUpdatedIDs.removeAll(keepingCapacity: true)
        let positions = activeContactPositions
        guard let origin = fourFingerOrigin else {
            fourFingerOrigin = positions
            return nil
        }
        guard timestamp - lastCountChangeAt >= thresholds.swipeArmDelay else { return nil }

        let ids = positions.keys.sorted()
        let starts = ids.compactMap { origin[$0] }
        let ends = ids.compactMap { positions[$0] }
        guard starts.count == ends.count else { return nil }
        let movements = zip(ends, starts).map { $0 - $1 }
        let translation = centroid(movements)
        if let direction = SwipeDirection.from(translation, threshold: thresholds.swipeDistance),
           movements.filter({ SwipeDirection.from($0, threshold: thresholds.swipeDistance / 2) == direction }).count >= 3 {
            switch direction {
            case .up: return (.fourFingerSwipeUp, direction)
            case .down: return (.fourFingerSwipeDown, direction)
            case .left, .right: return (.fourFingerSwipeHorizontal, direction)
            }
        }

        // A pinch must be driven by shape change. Each moving finger can
        // affect three of the six distances, so require four to agree.
        let shapeTravel = movements.reduce(0.0) { $0 + ($1 - translation).length } / Double(movements.count)
        guard shapeTravel > translation.length else { return nil }
        let spanChanges = starts.indices.flatMap { i in
            starts.indices.dropFirst(i + 1).map { j in
                (ends[i] - ends[j]).length - (starts[i] - starts[j]).length
            }
        }
        let spanThreshold = thresholds.fourFingerSpanChange
        let supportingChange = spanThreshold / 4
        if spanChanges.contains(where: { $0 < -spanThreshold }),
           spanChanges.filter({ $0 < -supportingChange }).count >= 4 {
            return (.fourFingerPinch, .up)
        }
        if spanChanges.contains(where: { $0 > spanThreshold }),
           spanChanges.filter({ $0 > supportingChange }).count >= 4 {
            return (.fourFingerSpread, .up)
        }
        return nil
    }

    /// Ends a three-finger drag session by releasing the button. Every exit
    /// path must go through this so the left button never strands down.
    private mutating func endThreeFingerDrag(actions: inout [TrackpadAction]) {
        guard threeFingerDragActive else { return }
        threeFingerDragActive = false
        actions.append(.leftUp)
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
        twoFingerTapCandidate = false
        lastTwoFingerCentroid = nil
        swipeArmCandidate = nil
        lastCountChangeAt = 0
        spaceSwitchSent = false
        recentTwoFingerDeltas = []
        groupStartedAtRightEdge = false
        edgeSwipeSent = false
        threeFingerDragActive = false
        fourFingerOrigin = nil
        fourFingerUpdatedIDs.removeAll(keepingCapacity: true)
        // `lastTwoFingerTap` deliberately survives: a smart-zoom double tap is
        // two separate contact groups, exactly like the single-finger `lastTap`
        // chain it mirrors.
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
