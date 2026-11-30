import AppKit
import CoreGraphics
import TNTCore

/// Works around a WindowServer digitizer-state leak: once the TNT go
/// touchscreen is associated with a display through `displayUUID`, ordinary
/// mouse movement can be delivered as `otherMouseDragged` instead of
/// `mouseMoved`, so hover styles, text cursors and tracking areas stop
/// updating for real mice while the built-in trackpad keeps working. Apps
/// never receive a movement event they could hover with, and injecting button
/// releases does not clear the state.
///
/// The tap observes only `otherMouseDragged`. A real drag keeps its click state
/// and pressure fields and is passed through unchanged; only a zero-click,
/// zero-pressure leak is rewritten to `mouseMoved` so click/drag sequences are
/// never filtered.
final class PointerHoverRepair {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let buttonLatch: PointerButtonLatch
    private var synthesizedDragActive = false

    init(buttonLatch: PointerButtonLatch = PointerButtonLatch()) {
        self.buttonLatch = buttonLatch
    }

    func start() {
        guard eventTap == nil else { return }
        let mask = CGEventMask(1) << CGEventType.otherMouseDragged.rawValue
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let repair = Unmanaged<PointerHoverRepair>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = repair.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard type == .otherMouseDragged else { return Unmanaged.passUnretained(event) }
            guard !InputEventTag.isSynthetic(event) else {
                return Unmanaged.passUnretained(event)
            }
            let leftDown = repair.buttonLatch.isDown(.left)
            let anyDown = repair.buttonLatch.anyButtonDown
            let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
            if leftDown, buttonNumber == 29 {
                // WindowServer lost this physical press and labelled the real
                // left-drag as button 29. Build the standard AppKit sequence so
                // third-party window dragging can start and continue.
                if repair.synthesizedDragActive {
                    event.type = .leftMouseDragged
                } else {
                    event.type = .leftMouseDown
                    repair.synthesizedDragActive = true
                }
                event.setIntegerValueField(.mouseEventButtonNumber, value: 0)
                PointerDiagnosticTrace.shared.recordRepair(event: event, buttonDown: true, rewritten: true)
            } else if !anyDown {
                // No physical button is down: this is the hover movement leak.
                event.type = .mouseMoved
                PointerDiagnosticTrace.shared.recordRepair(event: event, buttonDown: false, rewritten: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: context
        ) else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }
        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Completes a drag sequence created from the leaked button-29 events.
    func physicalButtonChanged(button: PointerButtonLatch.Button, down: Bool) {
        guard button == .left, !down, synthesizedDragActive else { return }
        synthesizedDragActive = false
        let point = (CGEvent(source: nil)?.location ?? .zero)
        guard let up = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else { return }
        up.setIntegerValueField(.mouseEventButtonNumber, value: 0)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        up.post(tap: .cghidEventTap)
    }

    func stop() {
        if synthesizedDragActive { physicalButtonChanged(button: .left, down: false) }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let eventTap { CFMachPortInvalidate(eventTap) }
        runLoopSource = nil
        eventTap = nil
    }
}
