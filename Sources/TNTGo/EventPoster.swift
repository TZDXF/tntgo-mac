import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import TNTCore

final class EventPoster {
    var pointerSpeed = 1.0
    var virtualTrackpadSpeed = 1.0
    var scrollSpeed = 1.0
    var reverseScroll = false
    var touchReverseScroll = false
    var tapToClick = true
    var gesturesEnabled = true
    /// Two-finger rotation, off until the pad geometry and the rotation field
    /// are verified on hardware.
    var rotationEnabled = false
    /// Two-finger double tap (smart magnify), off until the probe's
    /// `--gesture-fields` run verifies the event type on hardware.
    var smartZoomEnabled = false
    /// Synthetic page swipe events, off until field 116's encoding is verified.
    var syntheticSwipeEnabled = false

    /// The two-finger posting switchboard. Kept in `TNTCore` so its gates are
    /// unit-tested; `EventPoster` never decides on its own.
    private var actionGate: TrackpadActionGate {
        TrackpadActionGate(
            gesturesEnabled: gesturesEnabled,
            rotationEnabled: rotationEnabled,
            smartZoomEnabled: smartZoomEnabled,
            syntheticSwipeEnabled: syntheticSwipeEnabled
        )
    }
    var keyboardDictationHoldToTalk = false
    var inputBindings: [String: String] = [:]
    var screenshotMode: ScreenshotMode = .selection
    var displayBounds: () -> CGRect = { CGRect.null }

    private let source = CGEventSource(stateID: .hidSystemState)
    private let pointerVisibility = PointerVisibilityController()
    private var leftButtonOwner: ButtonOwner?
    private var rightButtonDown = false
    private var mouseButtons: UInt8 = 0
    private var scrollResidual = InputPoint.zero
    private var keyboardRepeatTimer: Timer?
    private var keyboardRepeatKey: (key: CGKeyCode, modifiers: UInt8)?
    private var keyboardRepeatTime = TimeInterval(0)
    private var stopDictationOnRelease = false
    private var dockRevealGeneration: UInt64 = 0
    private var dockRevealOriginalPointer: CGPoint?
    private var pendingTouchClick: (point: InputPoint, clickCount: Int, owner: ButtonOwner, up: DispatchWorkItem)?
    private var missionControlPointerLocation = InputPoint.zero

    private var penLocation = InputPoint.zero
    private var penTabletX: Int64 = 0
    private var penTabletY: Int64 = 0
    private var penTiltX = 0.0
    private var penTiltY = 0.0

    private var scrollSamples: [(time: TimeInterval, delta: InputPoint)] = []
    private var momentumTimer: Timer?
    private var momentumVelocity = InputPoint.zero
    private var momentumGain = 1.0
    private var momentumReversed = false
    private var momentumLastTime: TimeInterval = 0
    private var momentumStarted = false

    private var leftButtonDown: Bool { leftButtonOwner != nil }

    private var naturalScroll: Bool {
        UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
    }

    func touchBeganOrContinued() {
        pointerVisibility.touchBeganOrContinued()
    }

    func touchEnded() {
        pointerVisibility.touchEnded()
    }

    func externalPointerActivity() {
        prepareForPointerInput()
    }

    func penHover(at point: InputPoint, tabletX: Int, tabletY: Int, tiltX: Double, tiltY: Double) {
        guard leftButtonOwner != .pen else { return }
        penLocation = point
        penTabletX = Int64(tabletX)
        penTabletY = Int64(tabletY)
        penTiltX = tiltX
        penTiltY = tiltY
        cancelMomentum()
        postPenMouse(type: .mouseMoved, at: point, pressure: 0)
    }

    func penBegan(at point: InputPoint, tabletX: Int, tabletY: Int, pressure: Double, tiltX: Double, tiltY: Double) {
        cancelMomentum()
        if let previous = leftButtonOwner, previous != .pen {
            postLeft(down: false, at: point, owner: previous)
        }
        penLocation = point
        penTabletX = Int64(tabletX)
        penTabletY = Int64(tabletY)
        penTiltX = tiltX
        penTiltY = tiltY
        leftButtonOwner = .pen
        pointerVisibility.touchBeganOrContinued()
        postPenMouse(type: .leftMouseDown, at: point, pressure: pressure)
    }

    func penDragged(at point: InputPoint, tabletX: Int, tabletY: Int, pressure: Double, tiltX: Double, tiltY: Double) {
        guard leftButtonOwner == .pen else { return }
        penLocation = point
        penTabletX = Int64(tabletX)
        penTabletY = Int64(tabletY)
        penTiltX = tiltX
        penTiltY = tiltY
        postPenMouse(type: .leftMouseDragged, at: point, pressure: pressure)
    }

    func penEnded(at point: InputPoint) {
        guard leftButtonOwner == .pen else { return }
        penLocation = point
        leftButtonOwner = nil
        postPenMouse(type: .leftMouseUp, at: point, pressure: 0)
        pointerVisibility.touchEnded()
    }

    func penBarrelClick(at point: InputPoint) {
        cancelMomentum()
        penLocation = point
        postClick(right: true, at: point)
    }

    func performPencilAction(_ action: PencilButtonAction) {
        switch action {
        case .none:
            return
        case .rightClick:
            postClick(right: true, at: cursorLocation())
        case .screenshot:
            postScreenshot()
        case .spotlight:
            postSystemAction(.spotlight)
        case .missionControl:
            postSystemAction(.missionControl)
        }
    }

    func revealDock(in bounds: CGRect) {
        // The Dock requires both an actual cursor-position change and a downward
        // delta at the bottom edge. Merely posting an absolute event beyond the
        // display is ignored. Stay at the far left so no icon is selected or
        // hovered; unlike Control-F3 this never gives the Dock keyboard focus.
        cancelDockReveal()
        let generation = dockRevealGeneration
        dockRevealOriginalPointer = CGEvent(source: nil)?.location
            ?? CGPoint(x: bounds.midX, y: bounds.midY)

        let x = bounds.minX + 1
        let approach = CGPoint(x: x, y: bounds.maxY - 30)
        let edge = CGPoint(x: x, y: bounds.maxY - 1)
        CGWarpMouseCursorPosition(approach)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.dockRevealGeneration == generation else { return }
            CGWarpMouseCursorPosition(edge)
            self.postDockPointer(at: edge)
        }
        // A second push preserves the auto-reveal when the first event arrives
        // during the Dock's hide animation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) { [weak self] in
            guard let self, self.dockRevealGeneration == generation else { return }
            self.postDockPointer(at: edge)
        }
    }

    /// Ends the edge-push session on the next touch, not when the reveal stroke
    /// lifts. Moving away immediately would hide the Dock before it can be used;
    /// leaving the pointer at the edge forever would reveal it again after the
    /// user taps elsewhere. Restoring only the position avoids posting a mouse
    /// event that could steal the next direct-touch click.
    func cancelDockReveal() {
        dockRevealGeneration &+= 1
        guard let original = dockRevealOriginalPointer else { return }
        dockRevealOriginalPointer = nil
        CGWarpMouseCursorPosition(original)
    }

    private func postDockPointer(at point: CGPoint) {
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: 0)
        event.setIntegerValueField(.mouseEventDeltaY, value: 60)
        event.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        InputEventTag.mark(event)
        event.post(tap: .cghidEventTap)
    }

    func post(_ action: TouchAction, missionControlPID: pid_t? = nil) {
        completePendingTouchClick()
        let owner = missionControlPID.map(ButtonOwner.missionControl) ?? .touch
        switch action {
        case .tap(let point, let clickCount):
            cancelMomentum()
            postTouchClick(at: point, clickCount: clickCount, owner: owner)
        case .directDragStarted(let point):
            cancelMomentum()
            postLeft(down: true, at: point, owner: owner)
        case .directDragChanged(let point):
            guard leftButtonOwner == owner else { return }
            postMouse(type: .leftMouseDragged, button: .left, at: point, owner: owner)
        case .directDragEnded(let point):
            postLeft(down: false, at: point, owner: owner)
        case .rightClick(let point):
            cancelMomentum()
            postClick(right: true, at: point)
        case .pan(let delta, let location, let phase):
            handleScroll(
                delta: delta,
                phase: phase,
                baseGain: 1.0,
                reversed: touchReverseScroll,
                location: location
            )
        case .magnify(let value, let phase, let location):
            guard gesturesEnabled else { return }
            postMagnify(value: value, phase: phase, location: location)
        case .system(let action):
            if gesturesEnabled, !performOverride(for: InputTrigger(touch: action)) { postSystemAction(action) }
        }
    }

    func cancelMissionControlPointer() {
        if pendingTouchClick?.owner.missionControlPID != nil {
            completePendingTouchClick()
        }
        if let leftButtonOwner, leftButtonOwner.missionControlPID != nil {
            postLeft(down: false, at: missionControlPointerLocation, owner: leftButtonOwner)
        }
    }

    func post(_ action: TrackpadAction) {
        prepareForPointerInput()
        postTrackpadAction(action)
    }

    private func postTrackpadAction(_ action: TrackpadAction) {
        switch action {
        case .relativeMove(let delta):
            cancelMomentum()
            let acceleration = leftButtonDown ? 1 : 1 + min(delta.length / 250, 1.2)
            postRelativeMove(delta: delta, gain: 0.55 * pointerSpeed * acceleration)
        case .leftDown:
            cancelMomentum()
            postLeft(down: true, at: cursorLocation(), owner: .trackpad)
        case .leftUp:
            postLeft(down: false, at: cursorLocation(), owner: .trackpad)
        case .leftClick:
            if tapToClick { postClick(right: false, at: cursorLocation()) }
        case .leftDoubleClick:
            if tapToClick { postClick(right: false, at: cursorLocation(), clickCount: 2) }
        case .leftTripleClick:
            if tapToClick { postClick(right: false, at: cursorLocation(), clickCount: 3) }
        case .tapDragStarted:
            if tapToClick { postLeft(down: true, at: cursorLocation(), owner: .trackpad) }
        case .tapDragEnded:
            postLeft(down: false, at: cursorLocation(), owner: .trackpad)
        case .rightClick:
            postClick(right: true, at: cursorLocation())
        case .scroll(let delta, let phase):
            handleScroll(
                delta: delta,
                phase: phase,
                baseGain: 2.2,
                reversed: reverseScroll,
                location: cursorLocation()
            )
        case .smartMagnify:
            // The gate is the only decision point: recognition and the mapping
            // were checked upstream; posting depends on the verified-field gate.
            if actionGate.allows(.smartMagnify) {
                postSmartMagnify(at: cursorLocation())
            }
        case .pageSwipe(let direction):
            if actionGate.allows(.pageSwipe(direction)) {
                postPageSwipe(direction: direction, at: cursorLocation())
            }
        case .magnify(let value, let phase):
            if gesturesEnabled { postMagnify(value: value, phase: phase, location: cursorLocation()) }
        case .rotate(let radians, let phase):
            // What gets posted is decided by `TrackpadActionGate`, which is
            // covered by tests. Never filter on the value here: the ended phase
            // carries 0 and dropping it leaves a target app in "rotating" state.
            // Field 115 round-trips as 0.0 on this macOS anyway, so rotation is
            // most likely inert on real hardware — which is why it ships off.
            for post in actionGate.rotationPosts(for: .rotate(radians, phase)) {
                guard case .rotate(let value, let postPhase) = post else { continue }
                postRotate(radians: value, phase: postPhase, location: cursorLocation())
            }
        case .scrollAxisLock:
            // The axis is already enforced in the recognizer; nothing to post.
            break
        case .system(let action):
            if gesturesEnabled { postSystemAction(action) }
        }
    }

    /// Releases the input posted for the physical trackpad before entering the demo.
    func stopTrackpadOutput(ending actions: [TrackpadAction]) {
        if momentumTimer != nil, !momentumStarted {
            emitScroll(delta: .zero, baseGain: momentumGain, momentumPhase: 3, reversed: momentumReversed)
        }
        cancelMomentum()
        scrollSamples.removeAll()
        scrollResidual = .zero
        for action in actions { postTrackpadAction(action) }

        let point = cursorLocation()
        postLeft(down: false, at: point, owner: .trackpad)
        postLeft(down: false, at: point, owner: .mouse)
        if mouseButtons & 0x02 != 0, buttonDownOwner != .virtual {
            rightButtonDown = false
            postMouse(type: .rightMouseUp, button: .right, at: point)
        }
        if mouseButtons & 0x04 != 0 {
            postMouse(type: .otherMouseUp, button: .center, at: point)
        }
        mouseButtons = 0
    }

    var hasRelativeMouseButtonDown: Bool { mouseButtons != 0 }

    func post(mouse report: RelativeMouseReport) {
        prepareForPointerInput()
        if report.deltaX != 0 || report.deltaY != 0 {
            cancelMomentum()
            postRelativeMove(
                delta: InputPoint(x: Double(report.deltaX), y: Double(report.deltaY)),
                gain: pointerSpeed
            )
        }
        if report.buttons != mouseButtons {
            let changed = report.buttons ^ mouseButtons
            if changed & 0x01 != 0 { postLeft(down: report.buttons & 0x01 != 0, at: cursorLocation(), owner: .mouse) }
            if changed & 0x02 != 0 {
                let down = report.buttons & 0x02 != 0
                rightButtonDown = down
                postMouse(type: down ? .rightMouseDown : .rightMouseUp, button: .right, at: cursorLocation())
            }
            if changed & 0x04 != 0 {
                let down = report.buttons & 0x04 != 0
                postMouse(type: down ? .otherMouseDown : .otherMouseUp, button: .center, at: cursorLocation())
            }
            mouseButtons = report.buttons
        }
        if report.wheel != 0, let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .line,
            wheelCount: 1,
            wheel1: Int32(report.wheel),
            wheel2: 0,
            wheel3: 0
        ) {
            event.post(tap: .cghidEventTap)
        }
    }

    /// Moves and clicks produced by the on-screen virtual trackpad. The pointer
    /// stays visible: it is a trackpad, not direct manipulation.
    func postVirtualPointer(_ action: VirtualPointerAction) {
        prepareForPointerInput()
        switch action {
        case .movePointer(let delta):
            cancelMomentum()
            postRelativeMove(delta: InputPoint(delta), gain: 1.8 * virtualTrackpadSpeed)
        case .button(let button, let down, let clickCount):
            if down { cancelMomentum() }
            if button == .left {
                postLeft(down: down, at: cursorLocation(), owner: .virtual, clickCount: clickCount)
            } else {
                if down {
                    rightButtonDown = true
                    buttonDownOwner = .virtual
                } else {
                    guard buttonDownOwner == .virtual else { break }
                    rightButtonDown = false
                    buttonDownOwner = nil
                }
                postMouse(
                    type: down ? .rightMouseDown : .rightMouseUp,
                    button: .right,
                    at: cursorLocation(),
                    clickCount: clickCount
                )
            }
        }
    }

    /// Types one key from the on-screen keyboard. Printable and editing keys
    /// use real key codes with `CGEventFlags`, including unmodified typing, so
    /// Chinese and other input methods can compose text and consume candidates.
    /// Unicode insertion is only a fallback for characters with no ANSI key.
    func postVirtualKey(_ stroke: VirtualKeyStroke) {
        // Typing never moves the pointer, so the pointer-visibility bookkeeping
        // that touch and trackpad input needs is deliberately skipped here.
        switch stroke {
        case .text(let text):
            postUnicode(text)
        case .key(let code, let modifiers):
            postVirtualKeyCode(code, modifiers: modifiers)
        }
    }

    /// Replays a seized keyboard, or emits only unsupported shortcut actions in
    /// non-exclusive mode. Reports from other keyboards never pass here.
    func postKeyboardEvents(
        _ events: [TNTGoKeyboardOutput],
        forwardingKeys: Bool = true,
        includeNativeMedia: Bool = true
    ) {
        for event in events {
            switch event {
            case .key(let keyCode, let isDown, let modifiers):
                guard forwardingKeys else { continue }
                let key = CGKeyCode(keyCode)
                if isDown {
                    if Self.keyboardKeyRepeats(key) {
                        scheduleKeyboardRepeat(key: key, modifiers: modifiers)
                    } else {
                        cancelKeyboardRepeat()
                    }
                } else if keyboardRepeatKey?.key == key {
                    cancelKeyboardRepeat()
                }
                postSyntheticKeyCode(
                    key,
                    keyDown: isDown,
                    flags: Self.keyboardFlags(from: modifiers)
                )
            case .action(let action):
                guard includeNativeMedia || !Self.isNativeConsumerAction(action) else { continue }
                cancelKeyboardRepeat()
                if !performOverride(for: InputTrigger(keyboard: action)) { performKeyboardAction(action) }
            }
        }
    }

    /// Ends everything the compat input pipeline still has in flight: a held left
    /// or right button, momentum from a finished scroll/drag, and the scroll
    /// accumulator. Deliberately **not** pointer visibility — see `releaseAll`.
    ///
    /// Used when a virtual panel takes over the touch stream: the panel is neither
    /// the compat pipeline nor the native one, so it must not change the cursor
    /// state either side owns.
    func releaseInputs() {
        completePendingTouchClick()
        cancelDockReveal()
        cancelMomentum()
        let point = cursorLocation()
        if leftButtonOwner == .pen {
            penEnded(at: penLocation)
        } else if let leftButtonOwner, leftButtonOwner.missionControlPID != nil {
            postLeft(down: false, at: missionControlPointerLocation, owner: leftButtonOwner)
        } else if let leftButtonOwner {
            postLeft(down: false, at: point, owner: leftButtonOwner)
        }
        if rightButtonDown {
            rightButtonDown = false
            buttonDownOwner = nil
            postMouse(type: .rightMouseUp, button: .right, at: point)
        }
        mouseButtons = 0
        scrollResidual = .zero
        scrollSamples.removeAll()
    }

    /// Full teardown for the compat pipeline: the in-flight inputs above plus
    /// handing the cursor back to the system.
    ///
    /// The pointer restore belongs here and only here, because this controller is
    /// the one that hid it (`scope = compatibility`). In native mode the cursor is
    /// owned by `nativePointerVisibility`, so calling this there would show a
    /// cursor the native pipeline deliberately keeps hidden.
    func releaseAll() {
        releaseInputs()
        restorePointer()
        recoverStrandedDigitizerButtons()
    }

    /// Native touchscreen contacts are dispatched by the dext straight to
    /// WindowServer, so `releaseInputs()` cannot pair their button transitions.
    /// Unplugging the display mid-contact therefore strands a pressed button in
    /// WindowServer's global state (observed as bit 29 of
    /// `NSEvent.pressedMouseButtons`). That state survives both disconnecting and
    /// quitting, and third-party apps refuse to start a window drag while a
    /// button is already down. Repost the matching up events on teardown.
    /// Also called after each native contact ends and when a real pointer takes
    /// over, not just during full teardown. A dext-side release can be dropped
    /// while the app keeps running, and the stranded bit then blocks every
    /// physical-mouse window drag until something posts the matching up.
    func recoverStrandedDigitizerButtons() {
        let stranded = PointerButtonRecovery.strandedDigitizerButtons(pressed: NSEvent.pressedMouseButtons)
        guard !stranded.isEmpty else { return }
        let point = cursorLocation()
        for button in stranded {
            guard let up = CGEvent(
                mouseEventSource: source,
                mouseType: .otherMouseUp,
                mouseCursorPosition: CGPoint(x: point.x, y: point.y),
                mouseButton: .center
            ) else { continue }
            up.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
            up.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
            up.post(tap: .cghidEventTap)
        }
    }

    /// Hands the cursor back to the system, undoing this pipeline's own hide.
    /// Only the compat pipeline may call this: it is the controller that hid it.
    func restorePointer() {
        pointerVisibility.restore()
    }

    /// Whether this (compat) pipeline is currently hiding the cursor. Exposed so a
    /// probe can assert that a panel contact leaves the state untouched.
    var isHidingPointer: Bool { pointerVisibility.isHiddenForTouch }

    /// Whether the compat pipeline still has a button or drag in flight. Exposed so
    /// a probe can assert that `releaseInputs()` really ends it.
    var hasPendingInputs: Bool { leftButtonOwner != nil || rightButtonDown || mouseButtons != 0 }

    /// Sub-pixel scroll carry-over left by the last scroll gesture, exposed for the
    /// same reason: `releaseInputs()` has to zero it.
    var pendingScrollResidual: InputPoint { scrollResidual }

    private func prepareForPointerInput() {
        completePendingTouchClick()
        pointerVisibility.pointerDeviceUsed()
        cancelMomentum()
        // A synthetic touch drag must not suppress subsequent hardware mouse
        // movement. End it before the pointer device generates its next event.
        if leftButtonOwner == .touch {
            postLeft(down: false, at: cursorLocation(), owner: .touch)
        } else if leftButtonOwner == .pen {
            penEnded(at: penLocation)
        }
    }

    private func cursorLocation() -> InputPoint {
        let point = CGEvent(source: nil)?.location ?? .zero
        return InputPoint(x: point.x, y: point.y)
    }

    private func postMove(to point: InputPoint) {
        postMouse(type: leftButtonDown ? .leftMouseDragged : .mouseMoved, button: .left, at: point)
    }

    private func postRelativeMove(delta: InputPoint, gain: Double) {
        let current = cursorLocation()
        var next = InputPoint(x: current.x + delta.x * gain, y: current.y + delta.y * gain)
        let bounds = displayBounds()
        if !bounds.isNull && !bounds.isEmpty {
            next.x = min(max(next.x, bounds.minX + 1), bounds.maxX - 1)
            next.y = min(max(next.y, bounds.minY + 1), bounds.maxY - 1)
        }
        postMove(to: next)
    }

    private func postMouse(
        type: CGEventType, button: CGMouseButton, at point: InputPoint,
        clickCount: Int = 1, owner: ButtonOwner? = nil
    ) {
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: CGPoint(x: point.x, y: point.y),
            mouseButton: button
        ) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        event.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        InputEventTag.mark(event)
        if let processID = owner?.missionControlPID {
            // WindowManager consumes the event's coordinates directly. The
            // shared pointer position stays put throughout the touch gesture.
            missionControlPointerLocation = point
            event.postToPid(processID)
        } else {
            event.post(tap: .cghidEventTap)
        }
    }

    private func postPenMouse(type: CGEventType, at point: InputPoint, pressure: Double) {
        let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: CGPoint(x: point.x, y: point.y),
            mouseButton: .left
        )
        guard let event else { return }
        event.setIntegerValueField(.mouseEventSubtype, value: 1)
        event.setDoubleValueField(.tabletEventPointPressure, value: pressure)
        event.setDoubleValueField(.tabletEventTiltX, value: penTiltX)
        event.setDoubleValueField(.tabletEventTiltY, value: penTiltY)
        event.setIntegerValueField(.tabletEventPointX, value: penTabletX)
        event.setIntegerValueField(.tabletEventPointY, value: penTabletY)
        let isDown = type == .leftMouseDown || type == .leftMouseDragged
        let buttons: Int64 = isDown ? 1 : 0
        // Mouse pressure describes the button state: zero means up. Keep the
        // actual stylus pressure in the tablet field so light contact still
        // clicks without flattening pressure-sensitive drawing.
        event.setDoubleValueField(.mouseEventPressure, value: isDown ? 1 : 0)
        event.setIntegerValueField(.tabletEventPointButtons, value: buttons)
        event.setIntegerValueField(.tabletEventDeviceID, value: 1)
        event.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        InputEventTag.mark(event)
        event.post(tap: .cghidEventTap)
    }

    private func postLeft(down: Bool, at point: InputPoint, owner: ButtonOwner, clickCount: Int = 1) {
        if down {
            if let previous = leftButtonOwner {
                guard previous != owner else { return }
                let releasePoint = previous.missionControlPID == nil ? point : missionControlPointerLocation
                postMouse(type: .leftMouseUp, button: .left, at: releasePoint, owner: previous)
            }
            leftButtonOwner = owner
            postMouse(type: .leftMouseDown, button: .left, at: point, clickCount: clickCount, owner: owner)
        } else {
            guard leftButtonOwner == owner else { return }
            leftButtonOwner = nil
            postMouse(type: .leftMouseUp, button: .left, at: point, clickCount: clickCount, owner: owner)
        }
    }

    private func postClick(right: Bool, at point: InputPoint, clickCount: Int = 1) {
        if !right, let leftButtonOwner {
            postLeft(down: false, at: point, owner: leftButtonOwner)
        }
        let button: CGMouseButton = right ? .right : .left
        let downType: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = right ? .rightMouseUp : .leftMouseUp
        postMouse(type: downType, button: button, at: point, clickCount: clickCount)
        postMouse(type: upType, button: button, at: point, clickCount: clickCount)
    }

    /// AppKit outline rows can miss a click whose down and up events arrive in
    /// the same run-loop turn. Touch taps are recognized on finger release, so
    /// give AppKit a short press interval just like a physical mouse click.
    private func postTouchClick(at point: InputPoint, clickCount: Int, owner: ButtonOwner) {
        postLeft(down: true, at: point, owner: owner, clickCount: clickCount)
        let up = DispatchWorkItem { [weak self] in
            self?.completePendingTouchClick()
        }
        pendingTouchClick = (point, clickCount, owner, up)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: up)
    }

    /// Finishes a delayed tap before another input source or teardown takes
    /// over. The posted up keeps WindowServer and AppKit button state balanced;
    /// cancelling the work item prevents a second, stale up from arriving later.
    private func completePendingTouchClick() {
        guard let pendingTouchClick else { return }
        self.pendingTouchClick = nil
        pendingTouchClick.up.cancel()
        postLeft(
            down: false,
            at: pendingTouchClick.point,
            owner: pendingTouchClick.owner,
            clickCount: pendingTouchClick.clickCount
        )
    }

    private func handleScroll(
        delta: InputPoint,
        phase: GesturePhase,
        baseGain: Double,
        reversed: Bool,
        location: InputPoint
    ) {
        switch phase {
        case .began:
            cancelMomentum()
            scrollSamples.removeAll()
            emitScroll(delta: delta, baseGain: baseGain, phase: .began, reversed: reversed, location: location)
            recordScrollSample(delta)
        case .changed:
            emitScroll(delta: delta, baseGain: baseGain, phase: .changed, reversed: reversed, location: location)
            recordScrollSample(delta)
        case .ended:
            emitScroll(delta: .zero, baseGain: baseGain, phase: .ended, reversed: reversed, location: location)
            startMomentum(baseGain: baseGain, reversed: reversed)
        }
    }

    private func emitScroll(
        delta: InputPoint,
        baseGain: Double,
        phase: GesturePhase? = nil,
        momentumPhase: Int64 = 0,
        reversed: Bool? = nil,
        location: InputPoint? = nil
    ) {
        let direction = ScrollDirectionResolver.sign(
            naturalScroll: naturalScroll,
            reversed: reversed ?? reverseScroll
        )
        let gain = baseGain * scrollSpeed * direction
        scrollResidual.x += delta.x * gain
        scrollResidual.y += delta.y * gain
        let x = Int32(scrollResidual.x.rounded())
        let y = Int32(scrollResidual.y.rounded())
        if phase == .changed && x == 0 && y == 0 { return }
        scrollResidual.x -= Double(x)
        scrollResidual.y -= Double(y)
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: y,
            wheel2: x,
            wheel3: 0
        ) else { return }
        // Momentum must follow the current pointer, not the last touch point.
        // Otherwise a physical mouse and the remaining inertia fight over the
        // absolute event location until momentum decays.
        let eventLocation = location ?? cursorLocation()
        event.location = CGPoint(x: eventLocation.x, y: eventLocation.y)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        if let phase, let field = CGEventField(rawValue: 99) {
            let value: Int64 = phase == .began ? 1 : (phase == .changed ? 2 : 4)
            event.setIntegerValueField(field, value: value)
        }
        if momentumPhase != 0, let field = CGEventField(rawValue: 123) {
            event.setIntegerValueField(field, value: momentumPhase)
        }
        event.post(tap: .cghidEventTap)
    }

    private func recordScrollSample(_ delta: InputPoint) {
        guard delta.length > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        scrollSamples.append((now, delta))
        scrollSamples.removeAll { now - $0.time > 0.12 }
    }

    private func startMomentum(baseGain: Double, reversed: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        scrollSamples.removeAll { now - $0.time > 0.12 }
        defer { scrollSamples.removeAll() }
        guard scrollSamples.count >= 3,
              let first = scrollSamples.first,
              let last = scrollSamples.last,
              last.time - first.time > 0.025 else { return }

        let duration = last.time - first.time
        let sum = scrollSamples.dropFirst().reduce(InputPoint.zero) { $0 + $1.delta }
        let velocity = InputPoint(x: sum.x / duration, y: sum.y / duration)
        guard velocity.length > 40 else { return }

        cancelMomentum()
        momentumVelocity = velocity
        momentumGain = baseGain
        momentumReversed = reversed
        momentumLastTime = now
        momentumStarted = true
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.momentumTick()
        }
        momentumTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func momentumTick() {
        let now = ProcessInfo.processInfo.systemUptime
        let interval = min(max(now - momentumLastTime, 0.001), 0.05)
        momentumLastTime = now
        let delta = InputPoint(x: momentumVelocity.x * interval, y: momentumVelocity.y * interval)
        emitScroll(
            delta: delta,
            baseGain: momentumGain,
            momentumPhase: momentumStarted ? 1 : 2,
            reversed: momentumReversed
        )
        momentumStarted = false
        let damping = exp(-interval / 0.42)
        momentumVelocity.x *= damping
        momentumVelocity.y *= damping
        if momentumVelocity.length < 18 {
            emitScroll(
                delta: .zero,
                baseGain: momentumGain,
                momentumPhase: 3,
                reversed: momentumReversed
            )
            cancelMomentum()
        }
    }

    private func cancelMomentum() {
        momentumTimer?.invalidate()
        momentumTimer = nil
        momentumVelocity = .zero
        momentumStarted = false
    }

    private func postMagnify(value: Double, phase: GesturePhase, location: InputPoint) {
        // Quartz has no public magnify-event constructor. Keep the IOHID fields
        // isolated so other input still works if a future macOS changes them.
        guard let event = CGEvent(source: nil),
              let typeField = CGEventField(rawValue: 55),
              let subtypeField = CGEventField(rawValue: 110),
              let magnificationField = CGEventField(rawValue: 113),
              let phaseField = CGEventField(rawValue: 132) else { return }
        let phaseValue: Int64
        switch phase {
        case .began: phaseValue = 1
        case .changed: phaseValue = 2
        case .ended: phaseValue = 4
        }
        event.location = CGPoint(x: location.x, y: location.y)
        event.setIntegerValueField(typeField, value: 29)
        event.setIntegerValueField(subtypeField, value: 8)
        event.setDoubleValueField(magnificationField, value: value)
        event.setIntegerValueField(phaseField, value: phaseValue)
        event.post(tap: .cghidEventTap)
    }

    /// Rotation keeps its own private-field block, separate from `postMagnify`,
    /// so it cannot affect pinch or scrolling.
    ///
    /// This is **not** a graceful-failure path. Field 115 round-trips as `0.0`
    /// on this macOS (checked with `setDoubleValueField`/`getDoubleValueField`),
    /// so rotation most likely does nothing on real hardware. That is why it
    /// ships switched off (`TrackpadActionGate`) and is not advertised as a
    /// working capability. `CGEventField(rawValue:)` returns a value for every
    /// input here (probed with 0 and 9999), so there is deliberately no
    /// `guard let` pretending the field ids could be rejected.
    private func postRotate(radians: Double, phase: GesturePhase, location: InputPoint) {
        guard let event = CGEvent(source: nil) else { return }
        let typeField = CGEventField(rawValue: 55)!
        let subtypeField = CGEventField(rawValue: 110)!
        let rotationField = CGEventField(rawValue: 115)!
        let phaseField = CGEventField(rawValue: 132)!
        let phaseValue: Int64
        switch phase {
        case .began: phaseValue = 1
        case .changed: phaseValue = 2
        case .ended: phaseValue = 4
        }
        event.location = CGPoint(x: location.x, y: location.y)
        event.setIntegerValueField(typeField, value: 29)
        event.setIntegerValueField(subtypeField, value: 8)
        event.setDoubleValueField(rotationField, value: radians)
        event.setIntegerValueField(phaseField, value: phaseValue)
        event.post(tap: .cghidEventTap)
    }

    /// Smart zoom (two-finger double tap) reuses the same synthesis trick as
    /// `postMagnify`, with event type 33 (`NSEventTypeSmartMagnify`) and no
    /// phase — the native event is a discrete notification, not a stream.
    ///
    /// **Provisional until verified**: the subtype value and whether type 33
    /// survives the private-field path on this macOS at all are exactly what
    /// the probe's `--gesture-fields` mode checks. Rotation ships off because
    /// field 115 failed that check; smart zoom stays behind
    /// `TrackpadActionGate.smartZoomEnabled` until this one passes.
    private func postSmartMagnify(at location: InputPoint) {
        guard let event = CGEvent(source: nil),
              let typeField = CGEventField(rawValue: 55),
              let subtypeField = CGEventField(rawValue: 110) else { return }
        event.location = CGPoint(x: location.x, y: location.y)
        event.setIntegerValueField(typeField, value: 33)
        event.setIntegerValueField(subtypeField, value: 8)
        event.post(tap: .cghidEventTap)
    }

    /// Synthetic page swipe (NSEvent type 32, `NSEventTypeSwipe`) for the
    /// two-finger back/forward binding.
    ///
    /// **Provisional until verified**, like smart zoom: the direction lives in
    /// field 116, whose encoding is not documented. The probe's
    /// `--gesture-fields` mode posts all four values so the receiving app's
    /// reaction identifies the order; until that run, the gate ships this off.
    private func postPageSwipe(direction: SwipeDirection, at location: InputPoint) {
        guard let event = CGEvent(source: nil),
              let typeField = CGEventField(rawValue: 55),
              let subtypeField = CGEventField(rawValue: 110),
              let directionField = CGEventField(rawValue: 116) else { return }
        event.location = CGPoint(x: location.x, y: location.y)
        event.setIntegerValueField(typeField, value: 32)
        event.setIntegerValueField(subtypeField, value: 8)
        event.setIntegerValueField(directionField, value: Self.swipeDirectionValue(direction))
        event.post(tap: .cghidEventTap)
    }

    /// Candidate encoding of field 116, to be confirmed by `--gesture-fields`:
    /// ordered like the gesture phase values, up first. If real hardware
    /// disagrees, fix the mapping here and record the observed order in the
    /// README — nothing else depends on the numeric values.
    private static func swipeDirectionValue(_ direction: SwipeDirection) -> Int64 {
        switch direction {
        case .up: return 0
        case .down: return 1
        case .left: return 2
        case .right: return 3
        }
    }

    private func postSystemAction(_ action: SystemAction) {
        switch action {
        case .missionControl:
            postHotkey(126, modifiers: [.control])
        case .appExpose:
            // App Exposé（当前应用的所有窗口）：macOS 默认快捷键 Ctrl+↓。
            postHotkey(125, modifiers: [.control])
        case .showDesktop:
            postHotkey(103, modifiers: [], functionKey: true)
        case .switchApplication(let direction):
            postHotkey(48, modifiers: direction == .left ? [.command, .shift] : [.command])
        case .switchDesktop(let direction):
            postHotkey(direction == .left ? 123 : 124, modifiers: [.control])
        case .launchpad:
            openLaunchpad()
        case .spotlight:
            postHotkey(49, modifiers: [.command])
        case .notificationCenter:
            openNotificationCenter()
        }
    }

    /// 启动台没有键盘快捷键，直接打开对应的应用。macOS 26 起 Launchpad 被
    /// 「App 库」（Apps.app，`com.apple.apps.launcher`）取代，旧系统仍保留
    /// Launchpad，两者按可用性依次尝试。注意：App 库没有"再次捏合关闭"的
    /// 行为，Esc 或点按空白处关闭。
    private func openLaunchpad() {
        let identifiers = ["com.apple.launchpad.launcher", "com.apple.apps.launcher"]
        for identifier in identifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
                NSWorkspace.shared.open(url)
                return
            }
        }
    }

    private static func keyboardFlags(from modifiers: UInt8) -> CGEventFlags {
        var flags: CGEventFlags = []
        if (modifiers & 0x11) != 0 { flags.insert(.maskControl) }
        if (modifiers & 0x22) != 0 { flags.insert(.maskShift) }
        if (modifiers & 0x44) != 0 { flags.insert(.maskAlternate) }
        if (modifiers & 0x88) != 0 { flags.insert(.maskCommand) }
        return flags
    }

    private static func keyboardKeyRepeats(_ key: CGKeyCode) -> Bool {
        // Modifier and lock keys never auto-repeat. All other forwarded keys
        // use the last-pressed-key rule, matching the native HID driver.
        ![54, 55, 56, 57, 58, 59, 60, 61, 62].contains(key)
    }

    private static func isNativeConsumerAction(_ action: TNTGoKeyboardAction) -> Bool {
        switch action {
        case .volumeUp, .volumeDown, .mute, .playPause, .nextTrack, .previousTrack,
             .brightnessUp, .brightnessDown:
            return true
        case .back, .spotlight, .applicationSwitcher, .dictation, .dictationRelease, .screenshot:
            return false
        }
    }

    private func scheduleKeyboardRepeat(key: CGKeyCode, modifiers: UInt8) {
        cancelKeyboardRepeat()
        keyboardRepeatKey = (key, modifiers)
        keyboardRepeatTime = ProcessInfo.processInfo.systemUptime + 0.45
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
            guard let self, let repeating = self.keyboardRepeatKey else {
                timer.invalidate()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= self.keyboardRepeatTime else { return }
            self.keyboardRepeatTime = now + 1.0 / 30.0
            self.postSyntheticKeyCode(
                repeating.key,
                keyDown: true,
                flags: Self.keyboardFlags(from: repeating.modifiers),
                autorepeat: true
            )
        }
        keyboardRepeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancelKeyboardRepeat() {
        keyboardRepeatTimer?.invalidate()
        keyboardRepeatTimer = nil
        keyboardRepeatKey = nil
    }

    private func performOverride(for trigger: InputTrigger?) -> Bool {
        guard let trigger, let raw = inputBindings[trigger.rawValue],
              let command = InputCommand(rawValue: raw) else { return false }
        if let action = TrackpadGestureEngine.systemAction(for: command.binding, direction: .up) {
            postSystemAction(action)
        }
        return true
    }

    private func performKeyboardAction(_ action: TNTGoKeyboardAction) {
        switch action {
        case .back:
            postHotkey(33, modifiers: [.command])
        case .spotlight:
            postSystemAction(.spotlight)
        case .applicationSwitcher:
            postSystemAction(.switchApplication(.right))
        case .dictation:
            stopDictationOnRelease = keyboardDictationHoldToTalk
            postDictationKey()
        case .dictationRelease:
            let shouldStop = stopDictationOnRelease
            stopDictationOnRelease = false
            if shouldStop { postDictationKey() }
        case .screenshot:
            postScreenshot()
        case .brightnessUp:
            postAuxiliaryKey(2)
        case .brightnessDown:
            postAuxiliaryKey(3)
        case .volumeUp:
            postAuxiliaryKey(0)
        case .volumeDown:
            postAuxiliaryKey(1)
        case .mute:
            postAuxiliaryKey(7)
        case .playPause:
            postAuxiliaryKey(16)
        case .nextTrack:
            postAuxiliaryKey(17)
        case .previousTrack:
            postAuxiliaryKey(18)
        }
    }

    private func postDictationKey() {
        // Apple's dedicated microphone / Dictation key (F5 on current Apple
        // keyboards) uses virtual key code 0xB0. Both edges carry the Fn flag;
        // an immediate down/up toggles Dictation without becoming a Siri hold.
        for isDown in [true, false] {
            postSyntheticKeyCode(0xB0, keyDown: isDown, flags: .maskSecondaryFn)
        }
    }

    private func postScreenshot() {
        switch screenshotMode {
        case .fullScreen:
            postHotkey(20, modifiers: [.command, .shift])
        case .selection:
            postHotkey(21, modifiers: [.command, .shift])
        case .window:
            // ⇧⌘4 starts area selection. Space switches it to window mode; the
            // delay gives the overlay time to become key before the second key.
            postHotkey(21, modifiers: [.command, .shift])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.postHotkey(49, modifiers: [])
            }
        }
    }

    private func postAuxiliaryKey(_ key: Int) {
        for down in [true, false] {
            let state = down ? 0x0A00 : 0x0B00
            guard let nsEvent = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: (key << 16) | state,
                data2: -1
            ), let event = nsEvent.cgEvent else { continue }
            markAndPost(event)
        }
    }

    private enum ButtonOwner: Equatable {
        case touch
        case missionControl(pid_t)
        case pen
        case trackpad
        case mouse
        case virtual

        var missionControlPID: pid_t? {
            if case .missionControl(let processID) = self { return processID }
            return nil
        }
    }

    private var buttonDownOwner: ButtonOwner?

    private func postUnicode(_ text: String) {
        // Text insertion is driven by the key-down event. Repeating the Unicode
        // payload on key-up would double-insert in apps that act on it.
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) else { return }
        let units = Array(text.utf16)
        units.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
        }
        down.flags = []
        down.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData)
        down.post(tap: .cghidEventTap)
        markAndPost(CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false))
    }

    private func postVirtualKeyCode(_ key: VirtualKeyCode, modifiers: VirtualModifiers) {
        // The chord is laid out in `TNTCore` so the ordering is unit tested:
        // hold the physical modifier keys, press the character key with the
        // full flag set, then release in reverse. Emitting both the modifier
        // key stream and the flags covers apps that read either.
        for event in VirtualKeyChord.events(keyCode: key.keyCode, modifiers: modifiers) {
            postSyntheticKeyCode(event.keyCode, keyDown: event.isDown, flags: event.flags)
            usleep(1_500)
        }
    }

    private func postSyntheticKeyCode(_ key: CGKeyCode, keyDown: Bool, flags: CGEventFlags, autorepeat: Bool = false) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: keyDown) else { return }
        event.flags = flags
        if autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        markAndPost(event)
    }

    /// Tags synthetic events with the app's source marker, so
    /// `PointerActivityMonitor` never mistakes them for hardware input.
    private func markAndPost(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: InputEventTag.userData)
        event.post(tap: .cghidEventTap)
    }

    private enum HotkeyModifier {
        case command
        case shift
        case control
    }

    private func postHotkey(_ key: CGKeyCode, modifiers: [HotkeyModifier], functionKey: Bool = false) {
        let names = modifiers.map {
            switch $0 {
            case .command: return "command down"
            case .shift: return "shift down"
            case .control: return "control down"
            }
        }
        let suffix = names.isEmpty ? "" : " using {\(names.joined(separator: ", "))}"
        let script = NSAppleScript(source: "tell application \"System Events\" to key code \(key)\(suffix)")
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if error == nil { return }

        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
            var flags: CGEventFlags = functionKey ? [.maskSecondaryFn] : []
            if modifiers.contains(.command) { flags.insert(.maskCommand) }
            if modifiers.contains(.shift) { flags.insert(.maskShift) }
            if modifiers.contains(.control) { flags.insert(.maskControl) }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    private func openNotificationCenter() {
        let source = """
        tell application "System Events"
            tell application process "ControlCenter"
                try
                    click menu bar item "Notification Center" of menu bar 1
                on error
                    click menu bar item "通知中心" of menu bar 1
                end try
            end tell
        end tell
        """
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { NSLog("Unable to open Notification Center: \(error)") }
    }
}
