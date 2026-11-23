import AppKit
import CoreGraphics
import Foundation
import TNTCore

final class EventPoster {
    var pointerSpeed = 1.0
    var scrollSpeed = 1.0
    var reverseScroll = false
    var tapToClick = true
    var gesturesEnabled = true
    var displayBounds: () -> CGRect = { CGRect.null }

    private let source = CGEventSource(stateID: .hidSystemState)
    private var leftButtonDown = false
    private var rightButtonDown = false
    private var mouseButtons: UInt8 = 0
    private var scrollResidual = InputPoint(x: 0, y: 0)

    private var naturalScroll: Bool {
        UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
    }

    func post(_ action: TouchAction) {
        switch action {
        case .leftDown(let point):
            postMove(to: point)
            postLeft(down: true, at: point)
        case .leftDrag(let point):
            postMouse(type: .leftMouseDragged, button: .left, at: point)
        case .leftUp(let point):
            postLeft(down: false, at: point)
        case .rightClick(let point):
            postMove(to: point)
            postClick(right: true, at: point)
        case .scroll(let delta, let location, let phase):
            if phase == .began { postMove(to: location) }
            if phase != .ended { postScroll(delta: delta, baseGain: 1.0) }
        case .swipe(let direction):
            if gesturesEnabled { postHotkey(for: direction) }
        }
    }

    func post(_ action: TrackpadAction) {
        switch action {
        case .relativeMove(let delta):
            let acceleration = leftButtonDown ? 1 : 1 + min(delta.length / 250, 1.2)
            postRelativeMove(delta: delta, gain: 0.55 * pointerSpeed * acceleration)
        case .leftDown:
            postLeft(down: true, at: cursorLocation())
        case .leftUp:
            postLeft(down: false, at: cursorLocation())
        case .leftClick:
            if tapToClick { postClick(right: false, at: cursorLocation()) }
        case .rightClick:
            postClick(right: true, at: cursorLocation())
        case .scroll(let delta):
            postScroll(delta: delta, baseGain: 2.2)
        case .magnify(let value, let phase):
            if gesturesEnabled { postMagnify(value: value, phase: phase) }
        case .swipe(let direction):
            if gesturesEnabled { postHotkey(for: direction) }
        }
    }

    func post(mouse report: RelativeMouseReport) {
        if report.deltaX != 0 || report.deltaY != 0 {
            postRelativeMove(
                delta: InputPoint(x: Double(report.deltaX), y: Double(report.deltaY)),
                gain: pointerSpeed
            )
        }
        if report.buttons != mouseButtons {
            let changed = report.buttons ^ mouseButtons
            if changed & 0x01 != 0 { postLeft(down: report.buttons & 0x01 != 0, at: cursorLocation()) }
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

    func releaseAll() {
        let point = cursorLocation()
        if leftButtonDown { postLeft(down: false, at: point) }
        if rightButtonDown {
            rightButtonDown = false
            postMouse(type: .rightMouseUp, button: .right, at: point)
        }
        mouseButtons = 0
        scrollResidual = InputPoint(x: 0, y: 0)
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
        postMove(to: InputPoint(x: next.x, y: next.y))
    }

    private func postMouse(type: CGEventType, button: CGMouseButton, at point: InputPoint) {
        let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: CGPoint(x: point.x, y: point.y),
            mouseButton: button
        )
        event?.post(tap: .cghidEventTap)
    }

    private func postLeft(down: Bool, at point: InputPoint) {
        leftButtonDown = down
        postMouse(type: down ? .leftMouseDown : .leftMouseUp, button: .left, at: point)
    }

    private func postClick(right: Bool, at point: InputPoint) {
        let button: CGMouseButton = right ? .right : .left
        let downType: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = right ? .rightMouseUp : .leftMouseUp
        postMouse(type: downType, button: button, at: point)
        postMouse(type: upType, button: button, at: point)
    }

    private func postScroll(delta: InputPoint, baseGain: Double) {
        let direction = naturalScroll != reverseScroll ? 1.0 : -1.0
        let gain = baseGain * scrollSpeed * direction
        scrollResidual.x += delta.x * gain
        scrollResidual.y += delta.y * gain
        let x = Int32(scrollResidual.x.rounded())
        let y = Int32(scrollResidual.y.rounded())
        guard x != 0 || y != 0 else { return }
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
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.post(tap: .cghidEventTap)
    }

    private func postMagnify(value: Double, phase: GesturePhase) {
        // Quartz has no public magnify-event constructor. These IOHID fields are
        // isolated here so basic input still works if a future macOS changes them.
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
        event.setIntegerValueField(typeField, value: 29)
        event.setIntegerValueField(subtypeField, value: 8)
        event.setDoubleValueField(magnificationField, value: value)
        event.setIntegerValueField(phaseField, value: phaseValue)
        event.post(tap: .cghidEventTap)
    }

    private func postHotkey(for direction: SwipeDirection) {
        let key: CGKeyCode
        switch direction {
        case .left: key = 123
        case .right: key = 124
        case .down: key = 125
        case .up: key = 126
        }
        let script = NSAppleScript(
            source: "tell application \"System Events\" to key code \(key) using control down"
        )
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if error == nil { return }

        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
            event.flags = .maskControl
            event.post(tap: .cghidEventTap)
        }
    }
}
