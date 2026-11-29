import CoreFoundation
import CoreGraphics
import Darwin
import Foundation
import IOKit.hid
import TNTCore

private func property<T>(_ device: IOHIDDevice, _ key: String, as type: T.Type = T.self) -> T? {
    IOHIDDeviceGetProperty(device, key as CFString) as? T
}

/// Aggregates what a touchpad capture revealed about the hardware.
private struct PadObservation {
    var reportCount = 0
    var tickCount = 0
    var maximumSimultaneousContacts = 0
    var maximumContactsPerTick = 0
    var rolloverCount = 0
    var observedIDs: Set<UInt8> = []
    var minimumX = UInt16.max
    var maximumX: UInt16 = 0
    var minimumY = UInt16.max
    var maximumY: UInt16 = 0
    /// Distribution of `tipSwitch` × `confidence` (the descriptor's Touch Valid
    /// `0x47` bit). S0 needs this to decide whether the "empty slot" report the
    /// device sends (`id=0 & tip=0`) also clears Touch Valid; until then the
    /// frame layer must not filter on it.
    var tipOnConfidenceOn = 0
    var tipOnConfidenceOff = 0
    var tipOffConfidenceOn = 0
    var tipOffConfidenceOff = 0
    /// `id == 0 && tip == false` reports, split by `confidence`. A real finger 0
    /// lifting off (Touch Valid still set) and an empty slot (Touch Valid clear)
    /// are the same two fields otherwise, so one combined counter cannot decide
    /// which the device sends.
    var emptySlotZeroIDConf0 = 0
    var emptySlotZeroIDConf1 = 0
    /// Stall watchdog, so a frozen `scanTime` shows up in the captured log
    /// instead of silently merging the capture into one frame.
    var stall = TrackpadStallWatchdog()

    var isEmpty: Bool { reportCount == 0 }

    var summary: String {
        let spanX = maximumX > minimumX ? Int(maximumX) - Int(minimumX) : 0
        let spanY = maximumY > minimumY ? Int(maximumY) - Int(minimumY) : 0
        let confidence = "confidence=(tip1/conf1:\(tipOnConfidenceOn) tip1/conf0:\(tipOnConfidenceOff) tip0/conf1:\(tipOffConfidenceOn) tip0/conf0:\(tipOffConfidenceOff)) emptySlot(id0&tip0)=\(emptySlotZeroIDConf0 + emptySlotZeroIDConf1) emptySlotConf0=\(emptySlotZeroIDConf0) emptySlotConf1=\(emptySlotZeroIDConf1) maxStallRun=\(stall.maximumRun)"
        return "PADSTATS reports=\(reportCount) ticks=\(tickCount) maxContacts=\(maximumSimultaneousContacts) maxContactsInTick=\(maximumContactsPerTick) rollovers=\(rolloverCount) ids=[\(observedIDs.sorted().map(String.init).joined(separator: ","))] x=\(minimumX)...\(maximumX) (span \(spanX)/\(Int(TouchpadReport.maximumX))) y=\(minimumY)...\(maximumY) (span \(spanY)/\(Int(TouchpadReport.maximumY))) \(confidence)"
    }
}

private final class DeviceProbe {
    let device: IOHIDDevice
    let usagePage: Int
    let usage: Int
    let label: String
    let showRaw: Bool
    var reportBuffer: UnsafeMutablePointer<UInt8>
    var lastReports: [UInt8: [UInt8]] = [:]
    var isOpen = false
    /// Per-contact reports grouped by `scanTime`, so a capture can answer "how
    /// many fingers were down at once" and "how much span did they cover"
    /// instead of only showing a flat list of reports.
    private var padFrames = TrackpadFrameBuilder()
    private var padObservation = PadObservation()

    init?(device: IOHIDDevice, showRaw: Bool) {
        self.device = device
        self.showRaw = showRaw
        usagePage = property(device, kIOHIDPrimaryUsagePageKey) ?? 0
        usage = property(device, kIOHIDPrimaryUsageKey) ?? 0
        label = "page=0x\(String(usagePage, radix: 16)) usage=0x\(String(usage, radix: 16))"

        let maximumSize = (property(device, kIOHIDMaxInputReportSizeKey) as Int? ?? 64) + 1
        reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(maximumSize, 64))
        reportBuffer.initialize(repeating: 0, count: max(maximumSize, 64))

        let status = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard status == kIOReturnSuccess else {
            let code = UInt32(bitPattern: status)
            FileHandle.standardError.write("Unable to open \(label): 0x\(String(code, radix: 16))\n".data(using: .utf8)!)
            return nil
        }
        isOpen = true

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, maximumSize, { context, result, _, _, reportID, report, length in
            guard let context, result == kIOReturnSuccess else { return }
            let probe = Unmanaged<DeviceProbe>.fromOpaque(context).takeUnretainedValue()
            probe.handleReport(reportID: reportID, report: report, length: length)
        }, context)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        print("MATCH \(label) maxInput=\(maximumSize - 1)")
    }

    deinit {
        if isOpen {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        reportBuffer.deallocate()
    }

    func handleReport(reportID: UInt32, report: UnsafeMutablePointer<UInt8>, length: CFIndex) {
        let bytes = Array(UnsafeBufferPointer(start: report, count: length))
        let id = UInt8(truncatingIfNeeded: reportID)
        if !showRaw, lastReports[id] == bytes { return }
        lastReports[id] = bytes

        let timestamp = String(format: "%.3f", Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000)
        let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        var decoded = ""
        let payload = bytes.first == id ? Array(bytes.dropFirst()) : bytes

        if usagePage == 0x01, usage == 0x06, id == 1, payload.count >= 8 {
            let modifiers = String(format: "%02x", payload[0])
            let usages = payload.dropFirst(2).filter { $0 != 0 }.map {
                String(format: "%02x", $0)
            }.joined(separator: ",")
            decoded = " KEYBOARD modifiers=0x\(modifiers) usages=[\(usages)]"
        } else if usagePage == 0x01, usage == 0x06, id == 9, payload.count >= 2 {
            let usage = UInt16(payload[0]) | (UInt16(payload[1]) << 8)
            decoded = " CONSUMER usage=0x\(String(usage, radix: 16))"
        } else if usagePage == 0x0D, usage == 0x04, let touch = TouchScreenReport(bytes: report, count: length) {
            let active = touch.contacts.filter(\.isActive).map {
                "#\($0.id)@(\($0.x),\($0.y))"
            }.joined(separator: " ")
            decoded = " TOUCH contacts=[\(active)] count=\(touch.contactCount) scan=\(touch.scanTime)"
        } else if usagePage == 0x0D, usage == 0x04, let pen = PenReport(bytes: report, count: length) {
            decoded = " PEN pressure=\(pen.pressure)/\(PenReport.maximumPressure) tip=\(pen.tipSwitch) range=\(pen.inRange) barrel=\(pen.barrelSwitch) eraser=\(pen.eraser) tilt=(\(pen.tiltX),\(pen.tiltY)) x=\(pen.x) y=\(pen.y) scan=\(pen.scanTime)"
        } else if usagePage == 0x01, usage == 0x06, let pad = TouchpadReport(bytes: report, count: length) {
            // The exact shape of this line is the contract with `s0-analyze.py`,
            // so it lives in `TNTCore` where a unit test pins it. 0/1 instead of
            // Swift's `true`/`false` is required by the analyzer's regex.
            decoded = TrackpadProbeLog.padLine(pad)
            let update = padFrames.append(pad, timestamp: Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000)
            observe(pad, update: update)
        } else if usagePage == 0x01, usage == 0x06, let mouse = RelativeMouseReport(bytes: report, count: length) {
            decoded = " MOUSE buttons=\(mouse.buttons) dx=\(mouse.deltaX) dy=\(mouse.deltaY) wheel=\(mouse.wheel)"
        }

        print(TrackpadProbeLog.logLine(
            timestamp: timestamp,
            usagePage: usagePage,
            usage: usage,
            reportID: id,
            hex: hex,
            decoded: decoded
        ))
    }

    /// Folds a touchpad report into `padObservation` and prints one line per
    /// completed tick. A tick is the set of contacts sharing one `scanTime`,
    /// which is the unit a multi-finger recognizer actually reasons about.
    private func observe(_ pad: TouchpadReport, update: TrackpadFrameUpdate) {
        padObservation.reportCount += 1
        switch (pad.tipSwitch, pad.confidence) {
        case (true, true): padObservation.tipOnConfidenceOn += 1
        case (true, false): padObservation.tipOnConfidenceOff += 1
        case (false, true): padObservation.tipOffConfidenceOn += 1
        case (false, false): padObservation.tipOffConfidenceOff += 1
        }
        if !pad.tipSwitch && pad.contactID == 0 {
            if pad.confidence {
                padObservation.emptySlotZeroIDConf1 += 1
            } else {
                padObservation.emptySlotZeroIDConf0 += 1
            }
        }
        if update.isRollover { padObservation.rolloverCount += 1 }
        if padObservation.stall.record(scanTime: pad.scanTime) {
            print(TrackpadProbeLog.stallLine(
                report: pad,
                run: padObservation.stall.currentRun,
                reports: padObservation.reportCount
            ))
        }
        if pad.tipSwitch {
            padObservation.observedIDs.insert(pad.contactID)
            padObservation.minimumX = min(padObservation.minimumX, pad.x)
            padObservation.maximumX = max(padObservation.maximumX, pad.x)
            padObservation.minimumY = min(padObservation.minimumY, pad.y)
            padObservation.maximumY = max(padObservation.maximumY, pad.y)
        }
        if let completed = update.completedTick {
            record(completed, tickIndex: update.completedTickIndex ?? update.tickIndex)
        }
        // The trailing tick is still open: count it, because a static multi-finger
        // hold sends no further scanTime and would otherwise be invisible.
        // `currentActiveContacts` is O(contacts); resolving a whole tick per
        // report would make the probe quadratic in the sample count.
        let resolvedCount = padFrames.currentActiveContacts.count
        let peakCount = padFrames.currentPeakContactCount
        padObservation.maximumSimultaneousContacts = max(
            padObservation.maximumSimultaneousContacts,
            max(resolvedCount, peakCount)
        )
    }

    private func record(_ tick: TrackpadTick, tickIndex: UInt64) {
        padObservation.tickCount += 1
        // Same measure as `maxContacts`: how many distinct fingers this tick ever
        // saw down. The resolved `contactCount` under-counts when an empty-slot
        // report (`id=0 & tip=0`) lands after a real finger 0.
        let peak = tick.peakContactIDs.count
        padObservation.maximumContactsPerTick = max(padObservation.maximumContactsPerTick, peak)
        padObservation.maximumSimultaneousContacts = max(padObservation.maximumSimultaneousContacts, peak)
        guard peak > 1 else { return }
        print(TrackpadProbeLog.tickLine(index: tickIndex, tick: tick))
    }

    /// Folds the still-open tick in when the capture ends, so the last gesture
    /// before the deadline is not lost.
    func finish() {
        if let tick = padFrames.diagnosticCaptureEndSnapshot() { record(tick, tickIndex: padFrames.tickIndex) }
    }

    var summary: String { padObservation.summary }
    var isSilent: Bool { padObservation.isEmpty }
}

private final class Probe {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let showRaw: Bool
    var devices: [UInt: DeviceProbe] = [:]

    init(showRaw: Bool) {
        self.showRaw = showRaw
    }

    func run(duration: TimeInterval) {
        let matching: [String: Any] = [
            kIOHIDVendorIDKey: TNTGoUSB.vendorID,
            kIOHIDProductIDKey: TNTGoUSB.productID,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, result, _, device in
            guard let context, result == kIOReturnSuccess else { return }
            let probe = Unmanaged<Probe>.fromOpaque(context).takeUnretainedValue()
            let key = UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque())
            if let deviceProbe = DeviceProbe(device: device, showRaw: probe.showRaw) {
                probe.devices[key] = deviceProbe
            }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, result, _, device in
            guard let context, result == kIOReturnSuccess else { return }
            let probe = Unmanaged<Probe>.fromOpaque(context).takeUnretainedValue()
            let key = UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque())
            probe.devices.removeValue(forKey: key)
            print("REMOVED")
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        print("Waiting up to \(Int(duration))s for TNT go \(String(TNTGoUSB.vendorID, radix: 16)):\(String(TNTGoUSB.productID, radix: 16)); raw=\(showRaw)")
        RunLoop.current.run(until: Date().addingTimeInterval(duration))
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        for deviceProbe in devices.values {
            deviceProbe.finish()
            if !deviceProbe.isSilent { print(deviceProbe.summary) }
        }
        print("Captured \(devices.count) HID interfaces")
    }
}

/// `--gesture-fields`: the repeatable replacement for the ad-hoc check that
/// retired rotation (field 115 round-trips as `0.0` on this macOS, see the
/// `postRotate` comment in EventPoster). Two parts:
///
/// 1. Round-trip: set a value into each candidate private field and read it
///    back. A field that loses its value is inert the same way 115 is — that
///    alone retires a feature, and it needs no accessibility permission.
/// 2. Posting: one smart-zoom event (type 33) and four swipe events (type 32,
///    direction field 116 = 0…3) with two seconds between each. A human watches
///    Safari / 预览 / 照片 react: which value runs the page *back* identifies
///    the direction encoding; if nothing reacts at all, the fields are inert
///    and the smart-zoom / page-swipe gates stay off.
///
/// Record the verdict next to the field-115 note in EventPoster and in the
/// README before flipping any default gate.
private func runGestureFieldCheck() {
    print("== gesture field round-trip (no permission needed) ==")
    let integerFields: [(name: String, id: Int)] = [
        ("type(55)", 55),
        ("subtype(110)", 110),
        ("swipeDirection(116)", 116),
        ("phase(132)", 132),
    ]
    for field in integerFields {
        guard let eventField = CGEventField(rawValue: UInt32(field.id)) else {
            print("\(field.name): invalid field id")
            continue
        }
        let event = CGEvent(source: nil)
        event?.setIntegerValueField(eventField, value: 42)
        let readBack = event?.getIntegerValueField(eventField) ?? -1
        let verdict = readBack == 42 ? "PASS" : "FAIL (inert, like field 115)"
        print("\(field.name): set 42 -> read \(readBack) \(verdict)")
    }
    for (name, id) in [("magnification(113)", 113), ("rotation(115)", 115)] {
        guard let eventField = CGEventField(rawValue: UInt32(id)) else {
            print("\(name): invalid field id")
            continue
        }
        let event = CGEvent(source: nil)
        event?.setDoubleValueField(eventField, value: 1.5)
        let readBack = event?.getDoubleValueField(eventField) ?? -1
        let verdict = abs(readBack - 1.5) < 0.0001 ? "PASS" : "FAIL (inert)"
        print("\(name): set 1.5 -> read \(readBack) \(verdict)")
    }

    print("== synthetic gesture events ==")
    guard CGPreflightPostEventAccess() else {
        print("No CG post access; run with --request-permissions first, then re-run --gesture-fields.")
        return
    }
    print("Focus Safari, 预览 or 照片 now. Watch for smart zoom and page back/forward.")
    let location = CGEvent(source: nil)?.location ?? CGPoint(x: 500, y: 400)
    func post(type: Int64, direction: Int64?, label: String) {
        guard let event = CGEvent(source: nil),
              let typeField = CGEventField(rawValue: 55),
              let subtypeField = CGEventField(rawValue: 110) else { return }
        event.location = location
        event.setIntegerValueField(typeField, value: type)
        event.setIntegerValueField(subtypeField, value: 8)
        if let direction, let directionField = CGEventField(rawValue: 116) {
            event.setIntegerValueField(directionField, value: direction)
        }
        event.post(tap: .cghidEventTap)
        print("posted \(label)")
    }
    post(type: 33, direction: nil, label: "smartMagnify type=33 subtype=8")
    sleep(2)
    // The 0…3 order is the candidate encoding; which value scrolls *back*
    // identifies left/right. Nothing reacting at all means inert.
    for value in 0...3 {
        post(type: 32, direction: Int64(value), label: "swipe type=32 subtype=8 direction=\(value)")
        sleep(2)
    }
    print("Done. No reaction anywhere => fields inert; keep smartZoomEnabled/syntheticSwipeEnabled off and note the verdict in the README.")
}

setbuf(stdout, nil)
let arguments = CommandLine.arguments
if let logPath = arguments.first(where: { $0.hasPrefix("--log=") })?.dropFirst("--log=".count) {
    let path = String(logPath)
    freopen(path, "w", stdout)
    freopen(path, "a", stderr)
    setbuf(stdout, nil)
}
if arguments.contains("--permissions") || arguments.contains("--request-permissions") {
    let listenNames = ["granted", "denied", "unknown"]
    let listen = Int(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent).rawValue)
    print("HID listen access: \(listenNames.indices.contains(listen) ? listenNames[listen] : String(listen))")
    print("CG listen access: \(CGPreflightListenEventAccess())")
    print("CG post access: \(CGPreflightPostEventAccess())")
    if arguments.contains("--request-permissions") {
        print("Requesting HID listen access: \(IOHIDRequestAccess(kIOHIDRequestTypeListenEvent))")
        print("Requesting CG post access: \(CGRequestPostEventAccess())")
    }
    if !arguments.contains("--capture") { exit(EXIT_SUCCESS) }
}
if arguments.contains("--gesture-fields") {
    runGestureFieldCheck()
    exit(EXIT_SUCCESS)
}
let showRaw = arguments.contains("--raw")
let duration = arguments.first(where: { $0.hasPrefix("--duration=") })
    .flatMap { TimeInterval($0.replacingOccurrences(of: "--duration=", with: "")) } ?? 10
Probe(showRaw: showRaw).run(duration: duration)
