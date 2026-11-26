import CoreFoundation
import CoreGraphics
import Darwin
import Foundation
import IOKit.hid
import TNTCore

private func property<T>(_ device: IOHIDDevice, _ key: String, as type: T.Type = T.self) -> T? {
    IOHIDDeviceGetProperty(device, key as CFString) as? T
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
            decoded = " PAD id=\(pad.contactID) tip=\(pad.tipSwitch) confidence=\(pad.confidence) x=\(pad.x) y=\(pad.y) count=\(pad.contactCount) button=\(pad.button) scan=\(pad.scanTime)"
        } else if usagePage == 0x01, usage == 0x06, let mouse = RelativeMouseReport(bytes: report, count: length) {
            decoded = " MOUSE buttons=\(mouse.buttons) dx=\(mouse.deltaX) dy=\(mouse.deltaY) wheel=\(mouse.wheel)"
        }

        print("\(timestamp) \(label) id=\(id) [\(hex)]\(decoded)")
    }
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
        print("Captured \(devices.count) HID interfaces")
    }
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
let showRaw = arguments.contains("--raw")
let duration = arguments.first(where: { $0.hasPrefix("--duration=") })
    .flatMap { TimeInterval($0.replacingOccurrences(of: "--duration=", with: "")) } ?? 10
Probe(showRaw: showRaw).run(duration: duration)
