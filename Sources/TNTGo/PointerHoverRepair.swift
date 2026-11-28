import AppKit
import CoreGraphics

/// Works around a WindowServer digitizer-state leak: once the TNT go
/// touchscreen is associated with a display through `displayUUID`, ordinary
/// mouse movement can be delivered as `otherMouseDragged` instead of
/// `mouseMoved`, so hover styles, text cursors and tracking areas stop
/// updating for real mice while the built-in trackpad keeps working. Apps
/// never receive a movement event they could hover with, and injecting button
/// releases does not clear the state.
///
/// The tap rewrites only those mislabelled events back to `mouseMoved`.
/// Drags performed with a physically held button are left untouched, and
/// movement that is already delivered correctly never matches the mask, so
/// the workaround is inert unless the leak is present.
final class PointerHoverRepair {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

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
            let leftDown = CGEventSource.buttonState(.hidSystemState, button: .left)
            let rightDown = CGEventSource.buttonState(.hidSystemState, button: .right)
            let centerDown = CGEventSource.buttonState(.hidSystemState, button: .center)
            if !leftDown && !rightDown && !centerDown {
                event.type = .mouseMoved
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

    func stop() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let eventTap { CFMachPortInvalidate(eventTap) }
        runLoopSource = nil
        eventTap = nil
    }
}
