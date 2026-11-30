import AppKit
import CoreGraphics
import Foundation
import IOKit.hid
import TNTCore

/// Diagnostic-only event trace enabled with TNTGO_POINTER_TRACE=1. Disk I/O
/// happens on a private serial queue so filter/listener callbacks never block
/// on the file system.
final class PointerDiagnosticTrace: @unchecked Sendable {
    static let shared = PointerDiagnosticTrace()

    private let enabled = ProcessInfo.processInfo.environment["TNTGO_POINTER_TRACE"] == "1"
    private let queue = DispatchQueue(label: "dev.tntgo.mac.pointer-trace", qos: .utility)
    private var handle: FileHandle?

    private init() {
        guard enabled else { return }
        let url = URL(fileURLWithPath: "/tmp/tntgo-pointer-events.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
    }

    func recordMonitor(type: CGEventType, event: CGEvent, synthetic: Bool) {
        guard enabled else { return }
        let line = String(
            format: "%.3f MON type=%u button=%lld click=%lld pressure=%.3f subtype=%lld flags=0x%llx srcPID=%lld synthetic=%d x=%.1f y=%.1f\n",
            ProcessInfo.processInfo.systemUptime,
            type.rawValue,
            event.getIntegerValueField(.mouseEventButtonNumber),
            event.getIntegerValueField(.mouseEventClickState),
            event.getDoubleValueField(.mouseEventPressure),
            event.getIntegerValueField(.mouseEventSubtype),
            event.flags.rawValue,
            event.getIntegerValueField(.eventSourceUnixProcessID),
            synthetic ? 1 : 0,
            event.location.x,
            event.location.y
        )
        append(line)
    }

    func recordSystem(_ message: String) {
        guard enabled else { return }
        append(String(format: "%.3f SYS %@\n", ProcessInfo.processInfo.systemUptime, message))
    }

    func recordHIDPoll(successes: Int, failures: Int, firstError: kern_return_t, left: Int64, right: Int64, other: Int64) {
        guard enabled else { return }
        append(String(format: "%.3f HIDPOLL success=%d fail=%d error=0x%x left=%lld right=%lld other=%lld\n",
                      ProcessInfo.processInfo.systemUptime, successes, failures,
                      UInt32(bitPattern: firstError), left, right, other))
    }

    func recordHIDRaw(page: UInt32, usage: UInt32, value: UInt64) {
        guard enabled else { return }
        append(String(format: "%.3f HIDRAW page=%u usage=%u value=%llu\n",
                      ProcessInfo.processInfo.systemUptime, page, usage, value))
    }

    func recordHIDButton(button: PointerButtonLatch.Button, down: Bool, usage: UInt32) {
        guard enabled else { return }
        let name: String
        switch button {
        case .left: name = "left"
        case .right: name = "right"
        case .other: name = "other"
        }
        let stamp = String(format: "%.3f", ProcessInfo.processInfo.systemUptime)
        append("\(stamp) HID button=\(name) down=\(down ? 1 : 0) usage=\(usage)\n")
    }

    func recordButtonState(event: CGEvent, pressed: Int, hidLeft: Bool, hidRight: Bool, hidCenter: Bool) {
        guard enabled else { return }
        let line = String(
            format: "%.3f STATE pressed=%d hidLeft=%d hidRight=%d hidCenter=%d type=%u button=%lld click=%lld pressure=%.3f\n",
            ProcessInfo.processInfo.systemUptime,
            pressed,
            hidLeft ? 1 : 0,
            hidRight ? 1 : 0,
            hidCenter ? 1 : 0,
            event.type.rawValue,
            event.getIntegerValueField(.mouseEventButtonNumber),
            event.getIntegerValueField(.mouseEventClickState),
            event.getDoubleValueField(.mouseEventPressure)
        )
        append(line)
    }

    func recordRepair(event: CGEvent, buttonDown: Bool, rewritten: Bool) {
        guard enabled else { return }
        let line = String(
            format: "%.3f TAP buttonDown=%d rewritten=%d click=%lld pressure=%.3f button=%lld srcPID=%lld\n",
            ProcessInfo.processInfo.systemUptime,
            buttonDown ? 1 : 0,
            rewritten ? 1 : 0,
            event.getIntegerValueField(.mouseEventClickState),
            event.getDoubleValueField(.mouseEventPressure),
            event.getIntegerValueField(.mouseEventButtonNumber),
            event.getIntegerValueField(.eventSourceUnixProcessID)
        )
        append(line)
    }

    private func append(_ line: String) {
        guard let handle, let data = line.data(using: .utf8) else { return }
        queue.async { try? handle.write(contentsOf: data) }
    }
}

/// Observes system pointer input, including physical mice that never pass
/// through TNTGo's HIDController. Synthetic events are tagged by EventPoster.
enum PointerActivityKind {
    case movement
    case button
}

final class PointerActivityMonitor {
    var onPointerActivity: (PointerActivityKind) -> Void = { _ in }
    /// Called on the main queue when a physical mouse button changes. This is
    /// independent of WindowServer's leaked event state.
    var onHIDButtonChange: (PointerButtonLatch.Button, Bool) -> Void = { _, _ in }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var hidManager: IOHIDManager?
    private let hidQueue = DispatchQueue(label: "dev.tntgo.mac.hid-buttons", qos: .userInteractive)
    private var hidPollTimer: DispatchSourceTimer?
    private var hidButtonElements: [IOHIDElement] = []
    private var openedHIDDevices: [IOHIDDevice] = []
    private var hidDownButtons: Set<PointerButtonLatch.Button> = []
    private var hidLastRawTraceAt: TimeInterval = 0
    private let buttonLatch: PointerButtonLatch
    private var lastTraceButtonStateAt: TimeInterval = 0

    init(buttonLatch: PointerButtonLatch = PointerButtonLatch()) {
        self.buttonLatch = buttonLatch
    }

    deinit { stop() }

    func start() {
        startButtonMonitor()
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
                monitor.buttonLatch.reset()
                if let tap = monitor.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }

            let synthetic = InputEventTag.isSynthetic(event)
            PointerDiagnosticTrace.shared.recordMonitor(type: type, event: event, synthetic: synthetic)
            if type == .otherMouseDragged, !synthetic {
                let now = ProcessInfo.processInfo.systemUptime
                if now - monitor.lastTraceButtonStateAt >= 0.25 {
                    monitor.lastTraceButtonStateAt = now
                    PointerDiagnosticTrace.shared.recordButtonState(
                        event: event,
                        pressed: NSEvent.pressedMouseButtons,
                        hidLeft: CGEventSource.buttonState(.hidSystemState, button: .left),
                        hidRight: CGEventSource.buttonState(.hidSystemState, button: .right),
                        hidCenter: CGEventSource.buttonState(.hidSystemState, button: .center)
                    )
                }
            }
            guard !synthetic else {
                return Unmanaged.passUnretained(event)
            }
            switch type {
            case .leftMouseDown: monitor.buttonLatch.set(.left, down: true)
            case .leftMouseUp: monitor.buttonLatch.set(.left, down: false)
            case .rightMouseDown: monitor.buttonLatch.set(.right, down: true)
            case .rightMouseUp: monitor.buttonLatch.set(.right, down: false)
            case .otherMouseDown: monitor.buttonLatch.set(.other, down: true)
            case .otherMouseUp: monitor.buttonLatch.set(.other, down: false)
            default: break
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
        hidPollTimer?.cancel()
        hidPollTimer = nil
        if let hidManager {
            IOHIDManagerUnscheduleFromRunLoop(hidManager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue as CFString)
            IOHIDManagerClose(hidManager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        for device in openedHIDDevices {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue as CFString)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        openedHIDDevices.removeAll()
        hidManager = nil
        hidButtonElements.removeAll()
        hidDownButtons.removeAll()
    }

    /// Reads physical mouse buttons from the IOHID element stream. WindowServer
    /// can lose the press and report the held drag as button 29; the raw buttons
    /// remain available here because this is a non-exclusive listener.
    private func startButtonMonitor() {
        guard hidManager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        hidManager = manager
        let mouse: [String: Any] = [
            kIOHIDDeviceUsagePageKey: 0x01,
            kIOHIDDeviceUsageKey: 0x02,
        ]
        let pointer: [String: Any] = [
            kIOHIDDeviceUsagePageKey: 0x01,
            kIOHIDDeviceUsageKey: 0x01,
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, [mouse, pointer] as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(manager, { context, result, _, value in
            guard let context, result == kIOReturnSuccess else { return }
             let monitor = Unmanaged<PointerActivityMonitor>.fromOpaque(context).takeUnretainedValue()
            let element = IOHIDValueGetElement(value)
            let page = IOHIDElementGetUsagePage(element)
            let usage = IOHIDElementGetUsage(element)
            // Mouse usage 1/2 identifies the device; button elements themselves
            // live on the HID Button page (0x09), not Generic Desktop (0x01).
            guard page == 0x09, usage == 0x01 || usage == 0x02 || usage == 0x03 else { return }
            let button: PointerButtonLatch.Button
            switch usage {
            case 0x01: button = .left
            case 0x02: button = .right
            default: button = .other
            }
            let down = IOHIDValueGetIntegerValue(value) != 0
            monitor.buttonLatch.set(button, down: down)
            PointerDiagnosticTrace.shared.recordHIDButton(button: button, down: down, usage: usage)
            DispatchQueue.main.async {
                monitor.onHIDButtonChange(button, down)
            }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, result, _, _ in
            guard let context, result == kIOReturnSuccess else { return }
             let monitor = Unmanaged<PointerActivityMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.buttonLatch.reset()
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue as CFString)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        let deviceCount = IOHIDManagerCopyDevices(manager).map { CFSetGetCount($0) } ?? -1
        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        PointerDiagnosticTrace.shared.recordSystem(
            "HID mouse monitor open=0x\(String(UInt32(bitPattern: result), radix: 16)) devices=\(deviceCount) access=\(access.rawValue)"
        )
        if let copied = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> {
            for device in copied {
                let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "?"
                let deviceResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
                PointerDiagnosticTrace.shared.recordSystem(
                    "HID device open=\(deviceResult) product=\(product)"
                )
                guard deviceResult == kIOReturnSuccess else { continue }
                openedHIDDevices.append(device)
                IOHIDDeviceRegisterInputValueCallback(device, { context, callbackResult, _, value in
                    guard let context, callbackResult == kIOReturnSuccess else { return }
                     let monitor = Unmanaged<PointerActivityMonitor>.fromOpaque(context).takeUnretainedValue()
                    let element = IOHIDValueGetElement(value)
                    let page = IOHIDElementGetUsagePage(element)
                    let usage = IOHIDElementGetUsage(element)
                    if page == 0x09 {
                        PointerDiagnosticTrace.shared.recordHIDRaw(
                            page: page, usage: usage,
                            value: UInt64(max(0, IOHIDValueGetIntegerValue(value)))
                        )
                    }
                }, context)
                IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue as CFString)
            }
        }
        refreshHIDButtonElements()
        startHIDPolling()
    }

    /// IOHID input-value callbacks are unreliable for these composite receivers,
    /// but `IOHIDDeviceGetValue` returns their current button elements correctly.
    private func refreshHIDButtonElements() {
        guard let manager = hidManager else { return }
        hidQueue.async { [weak self] in
            guard let self else { return }
            let devices = IOHIDManagerCopyDevices(manager).map {
                Array($0 as! Set<IOHIDDevice>)
            } ?? []
            var elements: [IOHIDElement] = []
            for device in devices {
                let match: [String: Any] = [kIOHIDElementUsagePageKey: 0x09]
                guard let found = IOHIDDeviceCopyMatchingElements(
                    device, match as CFDictionary, 0
                ) as? [IOHIDElement] else { continue }
                elements.append(contentsOf: found.filter {
                    let usage = IOHIDElementGetUsage($0)
                    return usage == 0x01 || usage == 0x02 || usage == 0x03
                })
            }
            self.hidButtonElements = elements
            PointerDiagnosticTrace.shared.recordSystem("HID button elements=\(elements.count)")
        }
    }

    private func startHIDPolling() {
        guard hidPollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: hidQueue)
        timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.pollHIDButtons() }
        timer.resume()
        hidPollTimer = timer
    }

    private func pollHIDButtons() {
        var down: Set<PointerButtonLatch.Button> = []
        var successes = 0
        var failures = 0
        var firstError = kIOReturnSuccess
        var leftValue: Int64 = 0
        var rightValue: Int64 = 0
        var otherValue: Int64 = 0
        for element in hidButtonElements {
            let usage = IOHIDElementGetUsage(element)
            let placeholder = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, element, 0, 0)
            var value = Unmanaged.passUnretained(placeholder)
            let result = IOHIDDeviceGetValue(IOHIDElementGetDevice(element), element, &value)
            guard result == kIOReturnSuccess else {
                failures += 1
                if firstError == kIOReturnSuccess { firstError = result }
                continue
            }
            successes += 1
            let current = Int64(IOHIDValueGetIntegerValue(value.takeUnretainedValue()))
            switch usage {
            case 0x01:
                leftValue = max(leftValue, current)
                if current != 0 { down.insert(.left) }
            case 0x02:
                rightValue = max(rightValue, current)
                if current != 0 { down.insert(.right) }
            case 0x03:
                otherValue = max(otherValue, current)
                if current != 0 { down.insert(.other) }
            default: break
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now - hidLastRawTraceAt >= 0.5 {
            hidLastRawTraceAt = now
            PointerDiagnosticTrace.shared.recordHIDPoll(
                successes: successes, failures: failures, firstError: firstError,
                left: leftValue, right: rightValue, other: otherValue
            )
        }
        guard down != hidDownButtons else { return }
        let previous = hidDownButtons
        hidDownButtons = down
        for button in previous.subtracting(down) {
            buttonLatch.set(button, down: false)
            PointerDiagnosticTrace.shared.recordHIDButton(button: button, down: false, usage: 0)
            DispatchQueue.main.async { [weak self] in self?.onHIDButtonChange(button, false) }
        }
        for button in down.subtracting(previous) {
            buttonLatch.set(button, down: true)
            PointerDiagnosticTrace.shared.recordHIDButton(button: button, down: true, usage: 0)
            DispatchQueue.main.async { [weak self] in self?.onHIDButtonChange(button, true) }
        }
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
