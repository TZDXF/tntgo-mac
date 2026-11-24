import CoreGraphics
import Foundation

/// Observes system pointer input, including physical mice that never pass
/// through TNTGo's HIDController. Synthetic events are tagged by EventPoster.
enum PointerActivityKind {
    case movement
    case button
}

final class PointerActivityMonitor {
    var onPointerActivity: (PointerActivityKind) -> Void = { _ in }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    func start() {
        guard eventTap == nil else { return }
        let types: [CGEventType] = [
            .mouseMoved,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<PointerActivityMonitor>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = monitor.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }

            guard !InputEventTag.isSynthetic(event) else {
                return Unmanaged.passUnretained(event)
            }
            let kind: PointerActivityKind = switch type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                .movement
            default:
                .button
            }
            DispatchQueue.main.async {
                monitor.onPointerActivity(kind)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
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

enum InputEventTag {
    static let userData: Int64 = 0x544E542D4D4F5553

    private static let lock = NSLock()
    private static var recentTimestamps: [UInt64] = []

    static func mark(_ event: CGEvent) {
        let timestamp = event.timestamp
        guard timestamp != 0 else { return }
        lock.lock()
        recentTimestamps.append(timestamp)
        if recentTimestamps.count > 128 { recentTimestamps.removeFirst() }
        lock.unlock()
    }

    static func isSynthetic(_ event: CGEvent) -> Bool {
        if event.getIntegerValueField(.eventSourceUserData) == userData { return true }
        let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
        if sourcePID != 0 && sourcePID == Int64(getpid()) { return true }
        let timestamp = event.timestamp
        guard timestamp != 0 else { return false }
        lock.lock()
        defer { lock.unlock() }
        return recentTimestamps.contains(timestamp)
    }
}
