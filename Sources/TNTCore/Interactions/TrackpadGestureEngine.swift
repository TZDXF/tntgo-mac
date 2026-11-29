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
    /// Span (largest pairwise distance) between the four contacts when the
    /// group first reached four, the baseline for pinch-in/spread-out.
    private var fourFingerSpanOrigin = 0.0
    /// Pending system-gesture arming: the centroid (and, at four fingers, the
    /// span) captured at the last count change, promoted to `swipeOrigin` /
    /// `fourFingerSpanOrigin` once the count has been stable for
    /// `swipeArmDelay`. Fingers land one by one, and arming immediately let a
    /// three-finger swipe fire mid-placement and latch the whole group before
    /// a four-finger gesture could ever be recognized.
    private var swipeArmCandidate: (center: InputPoint, span: Double)?
    private var lastCountChangeAt: TimeInterval = 0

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
                        case 1: actions.append(.leftClick)
                        case 2: actions.append(.leftDoubleClick)
                        default: actions.append(.leftTripleClick)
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
                            twoFingerTapCandidate = false
                        } else {
                            actions.append(.rightClick)
                            lastTwoFingerTap = (point, now)
                        }
                    case 3 where !swipeSent && maximumContacts < 4:
                        if let action = systemActionIfEnabled(.threeFingerTap, direction: .up) {
                            actions.append(.system(action))
                        }
                    case 4 where !swipeSent:
                        if let action = systemActionIfEnabled(.fourFingerTap, direction: .up) {
                            actions.append(.system(action))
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
            fourFingerSpanOrigin = 0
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
            // Every count change disarms the system gestures; the pending
            // candidate is promoted after the delay below. The candidate keeps
            // the *unmoved* centroid and span, so the swipe travel and the
            // pinch baseline are measured from where the fingers settled.
            swipeArmCandidate = nil
            lastCountChangeAt = now
            if count >= 3 {
                swipeOrigin = nil
                swipeSent = false
                multiMode = .system
                swipeArmCandidate = (center: center, span: count == 4 ? Self.maximumSpan(Array(contacts.values)) : 0)
            } else if multiMode == .system {
                multiMode = systemSwipeCompleted ? .system : .undecided
                swipeSent = systemSwipeCompleted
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
        if count >= 3, let candidate = swipeArmCandidate,
           now - lastCountChangeAt >= thresholds.swipeArmDelay {
            swipeOrigin = candidate.center
            fourFingerSpanOrigin = candidate.span
            swipeArmCandidate = nil
        }
        if threeFingerDragActive {
            if count != 3 { endThreeFingerDrag(actions: &actions) }
        } else if count == 3, mapping.isEnabled(.threeFingerDrag), swipeOrigin != nil {
            threeFingerDragActive = true
            suppressTap = true
            actions.append(.leftDown)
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
                        spaceSwitchSent = true
                        suppressTap = true
                        break
                    }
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
                if let action = systemActionIfEnabled(gesture, direction: direction) {
                    actions.append(.system(action))
                    swipeSent = true
                    suppressTap = true
                }
            }

        case 4 where !swipeSent:
            // Pinch-in / spread-out first: four fingers converging or diverging
            // barely move the centroid, so the span is the discriminating
            // signal — same arbitration order as the two-finger pair. Only a
            // recognized gesture latches the group, so a stroke whose binding is
            // off can still fall through to the horizontal swipe.
            let span = Self.maximumSpan(Array(contacts.values))
            if fourFingerSpanOrigin > 0, abs(span - fourFingerSpanOrigin) > thresholds.fourFingerSpanChange {
                let gesture: TrackpadGesture = span < fourFingerSpanOrigin ? .fourFingerPinch : .fourFingerSpread
                if let action = systemActionIfEnabled(gesture, direction: .up) {
                    actions.append(.system(action))
                    swipeSent = true
                    suppressTap = true
                }
            } else if let swipeOrigin,
                      let direction = SwipeDirection.from(center - swipeOrigin, threshold: thresholds.swipeDistance) {
                let gesture: TrackpadGesture
                switch direction {
                case .up: gesture = .fourFingerSwipeUp
                case .down: gesture = .fourFingerSwipeDown
                case .left, .right: gesture = .fourFingerSwipeHorizontal
                }
                if let action = systemActionIfEnabled(gesture, direction: direction) {
                    actions.append(.system(action))
                    swipeSent = true
                    suppressTap = true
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
        let direction: SwipeDirection = net.x > 0 ? .right : .left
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

    private static func systemAction(for binding: TrackpadGestureBinding, direction: SwipeDirection) -> SystemAction? {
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

    /// Largest pairwise distance among the active contacts — the four-finger
    /// span whose shrink/grow discriminates pinch-in (Launchpad) from spread
    /// (Show Desktop). Six contacts make 36 pairs, which is nothing.
    private static func maximumSpan(_ contacts: [Contact]) -> Double {
        guard contacts.count >= 2 else { return 0 }
        var maximum = 0.0
        for a in contacts {
            for b in contacts {
                maximum = max(maximum, hypot(a.x - b.x, a.y - b.y))
            }
        }
        return maximum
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
        fourFingerSpanOrigin = 0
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
