import CoreGraphics
import Foundation
import IOKit
import TNTCore

enum TNTGoConnection: Equatable {
    case connected
    case displayOnly
    case noVideo
    case videoDidNotReconnect
    case portWithoutVideo
    case usb2OnlyCable
    case notDetected

    private static let lastWorkingLinkKey = "TNTGoLastWorkingUSBLink"
    private static let bootSessionID: String? = {
        var buffer = [CChar](repeating: 0, count: 37)
        var size = buffer.count
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBufferPointer { buffer in
            guard let value = buffer.baseAddress, let text = String(validatingCString: value) else { return nil }
            return UUID(uuidString: text)?.uuidString
        }
    }()

    static func read(defaults: UserDefaults = .standard) -> Self {
        let hasDisplay = hasOnlineDisplay()
        let lastWorkingLink = defaults.dictionary(forKey: lastWorkingLinkKey) as? [String: String]
        let match = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        match[kIOPropertyMatchKey] = ["idVendor": TNTGoUSB.vendorID, "idProduct": TNTGoUSB.productID]
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &devices) == kIOReturnSuccess else {
            return hasDisplay ? .displayOnly : .notDetected
        }
        defer { IOObjectRelease(devices) }

        let device = IOIteratorNext(devices)
        guard device != 0 else {
            if hasDisplay { return .displayOnly }
            return needsReconnect(lastWorkingLink, matchedUSBPort: nil) ? .videoDidNotReconnect : .notDetected
        }
        defer { IOObjectRelease(device) }

        // A diagnosis for one cable or port is ambiguous with multiple TNT go units.
        let anotherDevice = IOIteratorNext(devices)
        let usbPort = anotherDevice == 0 ? usbCPort(for: device) : nil
        if anotherDevice != 0 { IOObjectRelease(anotherDevice) }
        if hasDisplay {
            let currentLink = usbPort.flatMap { $0.hubCount <= 1 ? workingLink(at: $0.path) : nil }
            if currentLink != lastWorkingLink { defaults.set(currentLink, forKey: lastWorkingLinkKey) }
            return .connected
        }
        guard let usbPort else { return .noVideo }
        let port = IORegistryEntryFromPath(kIOMainPortDefault, usbPort.path)
        guard port != 0 else { return .noVideo }
        defer { IOObjectRelease(port) }
        guard property("PortTypeDescription", on: port) as? String == "USB-C" else { return .noVideo }

        if let transports = property("TransportsSupported", on: port) as? [String],
           transports.contains("USB2"), !transports.contains("DisplayPort") {
            return .portWithoutVideo
        }
        // Beyond the TNT go's internal hub, the Mac may be reading a dock's cable.
        guard usbPort.hubCount <= 1 else { return .noVideo }
        if hasUSB2OnlyCable(on: port) { return .usb2OnlyCable }
        return needsReconnect(lastWorkingLink, matchedUSBPort: usbPort.path) ? .videoDidNotReconnect : .noVideo
    }

    private static func workingLink(at path: String) -> [String: String]? {
        guard let bootSessionID else { return nil }
        let port = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard port != 0 else { return nil }
        defer { IOObjectRelease(port) }
        guard property("HPDAsserted", on: port) as? Bool == true else { return nil }
        var link = ["bootSession": bootSessionID, "port": path]
        link["cable"] = cableIdentity(on: port)?.fingerprint
        return link
    }

    private static func needsReconnect(_ lastWorkingLink: [String: String]?, matchedUSBPort: String?) -> Bool {
        guard let bootSessionID, let previousBoot = lastWorkingLink?["bootSession"],
              previousBoot != bootSessionID, let path = lastWorkingLink?["port"],
              matchedUSBPort == nil || matchedUSBPort == path,
              ProcessInfo.processInfo.systemUptime >= 30 else { return false }

        let port = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard port != 0 else { return false }
        defer { IOObjectRelease(port) }
        guard property("ConnectionActive", on: port) as? Bool == true else { return false }

        if let hpdAsserted = property("HPDAsserted", on: port) as? Bool {
            guard !hpdAsserted else { return false }
        } else {
            let displayPort = IORegistryEntryFromPath(kIOMainPortDefault, path + "/DisplayPort")
            guard displayPort != 0 else { return false }
            defer { IOObjectRelease(displayPort) }
            guard property("HPD_State", on: displayPort) as? Int == 0 else { return false }
        }

        if let previousCable = lastWorkingLink?["cable"], let cable = cableIdentity(on: port)?.fingerprint {
            return cable == previousCable
        }
        return matchedUSBPort != nil
    }

    private static func hasOnlineDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { display in
            // EDID vendor and product IDs of the wired TNT go's RTK FHD panel.
            CGDisplayVendorNumber(display) == 0x4A8B && CGDisplayModelNumber(display) == 0x01BF
        }
    }

    private static func usbCPort(for device: io_registry_entry_t) -> (path: String, hubCount: Int)? {
        // Apple's USB host port links to its physical USB-C port. Follow USB
        // ancestors because the TNT go USB device is behind its internal hub.
        var entry = device
        var ownedParent: io_registry_entry_t?
        var hubCount = 0
        defer { if let ownedParent { IOObjectRelease(ownedParent) } }
        while true {
            if let path = property("UsbIOPort", on: entry) as? String, !path.isEmpty {
                return (path, hubCount)
            }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == kIOReturnSuccess else {
                return nil
            }
            if let ownedParent { IOObjectRelease(ownedParent) }
            ownedParent = parent
            entry = parent
            if IOObjectConformsTo(parent, "IOUSBHostDevice") != 0 { hubCount += 1 }
        }
    }

    private static func hasUSB2OnlyCable(on port: io_registry_entry_t) -> Bool {
        // Only interpret passive-cable USB PD 3.x identity data. Negotiated
        // USB speed describes the link, while the marker describes the cable.
        guard let cable = cableIdentity(on: port), cable.specificationRevision == 3, cable.productType == 3,
              cable.vdos.count == 4 else { return false }
        let cableVDO = cable.vdos[3].withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        let connectorType = (cableVDO >> 18) & 0b11
        let highestUSBSpeed = cableVDO & 0b111
        return connectorType == 0b10 && highestUSBSpeed == 0
    }

    private struct CableIdentity {
        let specificationRevision: Int?
        let productType: Int?
        let vdos: [Data]

        // Units with the same electronics can share the same marker.
        var fingerprint: String { vdos.map { $0.base64EncodedString() }.joined(separator: ".") }
    }

    private static func cableIdentity(on port: io_registry_entry_t) -> CableIdentity? {
        var children: io_iterator_t = 0
        let options = IOOptionBits(kIORegistryIterateRecursively)
        guard IORegistryEntryCreateIterator(port, kIOServicePlane, options, &children) == kIOReturnSuccess else {
            return nil
        }
        defer { IOObjectRelease(children) }

        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOPortTransportComponentCCUSBPDSOPp") != 0,
                  let metadata = property("Metadata", on: child) as? [String: Any],
                  let vdos = metadata["VDOs"] as? [Data], !vdos.isEmpty,
                  vdos.allSatisfy({ $0.count == MemoryLayout<UInt32>.size }) else { continue }
            return CableIdentity(
                specificationRevision: property("Specification Revision", on: child) as? Int,
                productType: property("Product Type", on: child) as? Int,
                vdos: vdos
            )
        }
        return nil
    }

    private static func property(_ key: String, on entry: io_registry_entry_t) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
