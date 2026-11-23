import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import TNTCore

final class EventPoster {
    var pointerSpeed = 1.0
    var scrollSpeed = 1.0
    var reverseScroll = false
    var touchReverseScroll = false
    var tapToClick = true
    var gesturesEnabled = true
    var displayBounds: () -> CGRect = { CGRect.null }

    private let source = CGEventSource(stateID: .hidSystemState)
    private var leftButtonDown = false
    private var rightButtonDown = false
    private var mouseButtons: UInt8 = 0
    private var scrollResidual = InputPoint.zero

    private var scrollSamples: [(time: TimeInterval, delta: InputPoint)] = []
    private var momentumTimer: Timer?
    private var momentumVelocity = InputPoint.zero
    private var momentumGain = 1.0
    private var momentumReversed = false
    private var momentumLastTime: TimeInterval = 0
    private var momentumStarted = false

    private var naturalScroll: Bool {
        UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
    }

    func post(_ action: TouchAction) {
        switch action {
        case .tap(let point, let clickCount):
            cancelMomentum()
            postMove(to: point)
            postClick(right: false, at: point, clickCount: clickCount)
        case .directDragStarted(let point):
            cancelMomentum()
            postMove(to: point)
            postLeft(down: true, at: point)
        case .directDragChanged(let point):
            postMouse(type: .leftMouseDragged, button: .left, at: point)
        case .directDragEnded(let point):
            postLeft(down: false, at: point)
        case .rightClick(let point):
            cancelMomentum()
            postMove(to: point)
            postClick(right: true, at: point)
        case .pan(let delta, let location, let phase):
            if phase == .began { postMove(to: location) }
            handleScroll(delta: delta, phase: phase, baseGain: 1.0, reversed: touchReverseScroll)
        case .magnify(let value, let phase, let location):
            guard gesturesEnabled else { return }
            if phase == .began { postMove(to: location) }
            postMagnify(value: value, phase: phase)
        case .system(let action):
            if gesturesEnabled { postSystemAction(action) }
        }
    }

    func post(_ action: TrackpadAction) {
        switch action {
        case .relativeMove(let delta):
            cancelMomentum()
            let acceleration = leftButtonDown ? 1 : 1 + min(delta.length / 250, 1.2)
            postRelativeMove(delta: delta, gain: 0.55 * pointerSpeed * acceleration)
        case .leftDown:
            cancelMomentum()
            postLeft(down: true, at: cursorLocation())
        case .leftUp:
            postLeft(down: false, at: cursorLocation())
        case .leftClick:
            if tapToClick { postClick(right: false, at: cursorLocation()) }
        case .rightClick:
            postClick(right: true, at: cursorLocation())
        case .scroll(let delta, let phase):
            handleScroll(delta: delta, phase: phase, baseGain: 2.2, reversed: reverseScroll)
        case .magnify(let value, let phase):
            if gesturesEnabled { postMagnify(value: value, phase: phase) }
        case .system(let action):
            if gesturesEnabled { postSystemAction(action) }
        }
    }

    func post(mouse report: RelativeMouseReport) {
        if report.deltaX != 0 || report.deltaY != 0 {
            cancelMomentum()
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
        cancelMomentum()
        let point = cursorLocation()
        if leftButtonDown { postLeft(down: false, at: point) }
        if rightButtonDown {
            rightButtonDown = false
            postMouse(type: .rightMouseUp, button: .right, at: point)
        }
        mouseButtons = 0
        scrollResidual = .zero
        scrollSamples.removeAll()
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

    private func postMouse(type: CGEventType, button: CGMouseButton, at point: InputPoint, clickCount: Int = 1) {
        let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: CGPoint(x: point.x, y: point.y),
            mouseButton: button
        )
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        event?.post(tap: .cghidEventTap)
    }

    private func postLeft(down: Bool, at point: InputPoint) {
        leftButtonDown = down
        postMouse(type: down ? .leftMouseDown : .leftMouseUp, button: .left, at: point)
    }

    private func postClick(right: Bool, at point: InputPoint, clickCount: Int = 1) {
        let button: CGMouseButton = right ? .right : .left
        let downType: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = right ? .rightMouseUp : .leftMouseUp
        postMouse(type: downType, button: button, at: point, clickCount: clickCount)
        postMouse(type: upType, button: button, at: point, clickCount: clickCount)
    }

    private func handleScroll(delta: InputPoint, phase: GesturePhase, baseGain: Double, reversed: Bool) {
        switch phase {
        case .began:
            cancelMomentum()
            scrollSamples.removeAll()
            emitScroll(delta: delta, baseGain: baseGain, phase: .began, reversed: reversed)
            recordScrollSample(delta)
        case .changed:
            emitScroll(delta: delta, baseGain: baseGain, phase: .changed, reversed: reversed)
            recordScrollSample(delta)
        case .ended:
            emitScroll(delta: .zero, baseGain: baseGain, phase: .ended, reversed: reversed)
            startMomentum(baseGain: baseGain, reversed: reversed)
        }
    }

    private func emitScroll(
        delta: InputPoint,
        baseGain: Double,
        phase: GesturePhase? = nil,
        momentumPhase: Int64 = 0,
        reversed: Bool? = nil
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
            emitScroll(delta: .zero, baseGain: momentumGain, momentumPhase: 3, reversed: momentumReversed)
            cancelMomentum()
        }
    }

    private func cancelMomentum() {
        momentumTimer?.invalidate()
        momentumTimer = nil
        momentumVelocity = .zero
        momentumStarted = false
    }

    private func postMagnify(value: Double, phase: GesturePhase) {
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
        event.setIntegerValueField(typeField, value: 29)
        event.setIntegerValueField(subtypeField, value: 8)
        event.setDoubleValueField(magnificationField, value: value)
        event.setIntegerValueField(phaseField, value: phaseValue)
        event.post(tap: .cghidEventTap)
    }

    private func postSystemAction(_ action: SystemAction) {
        switch action {
        case .missionControl:
            postHotkey(126, modifiers: [.control])
        case .showDesktop:
            postHotkey(103, modifiers: [], functionKey: true)
        case .switchApplication(let direction):
            postHotkey(48, modifiers: direction == .left ? [.command, .shift] : [.command])
        case .switchDesktop(let direction):
            postHotkey(direction == .left ? 123 : 124, modifiers: [.control])
        case .spotlight:
            postHotkey(49, modifiers: [.command])
        case .notificationCenter:
            openNotificationCenter()
        }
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
