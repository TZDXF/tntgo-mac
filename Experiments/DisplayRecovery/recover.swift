import Darwin
import Foundation
import IOKit

// Experimental, local-only DisplayPort recovery probe. This deliberately does
// not guess private IOConnect method selectors. It first establishes whether
// Apple's services implement the public IOServiceRequestProbe entry point and
// whether their documented registry user clients can be opened.

struct Target {
    let label: String
    let service: io_service_t
}

func property(_ service: io_registry_entry_t, _ key: String) -> Any? {
    IORegistryEntryCreateCFProperty(
        service, key as CFString, kCFAllocatorDefault, 0
    )?.takeRetainedValue()
}

func code(_ result: kern_return_t) -> String {
    String(format: "0x%08x", UInt32(bitPattern: result))
}

func matching(_ className: String) -> [io_service_t] {
    var iterator = io_iterator_t()
    let result = IOServiceGetMatchingServices(
        kIOMainPortDefault, IOServiceMatching(className), &iterator
    )
    guard result == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(iterator) }
    var services: [io_service_t] = []
    while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
        services.append(service)
    }
    return services
}

func children(_ service: io_registry_entry_t) -> [io_registry_entry_t] {
    var iterator = io_iterator_t()
    guard IORegistryEntryGetChildIterator(service, "IOService", &iterator) == KERN_SUCCESS else {
        return []
    }
    defer { IOObjectRelease(iterator) }
    var result: [io_registry_entry_t] = []
    while case let child = IOIteratorNext(iterator), child != IO_OBJECT_NULL {
        result.append(child)
    }
    return result
}

func path(_ service: io_registry_entry_t) -> String {
    var buffer = [CChar](repeating: 0, count: 1024)
    guard IORegistryEntryGetPath(service, "IOService", &buffer) == KERN_SUCCESS else {
        return "<unknown>"
    }
    return String(cString: buffer)
}

func describe(_ target: Target) {
    print("\n[\(target.label)] id=\(target.service)")
    print("path=\(path(target.service))")
    for key in [
        "Description", "TransportDescription", "ConnectionActive", "HPDAsserted",
        "HPD_State", "HPD_StateDescription", "Active", "LinkRateDescription",
        "DisplayPortPinAssignment", "IOAccessoryUSBActive", "TransportsActive",
        "ProductName", "IOUserClientClass",
    ] {
        if let value = property(target.service, key) {
            print("\(key)=\(value)")
        }
    }
}

func findTargets(port: Int) -> [Target] {
    let portDescription = "Port-USB-C@\(port)"
    var result: [Target] = []

    for service in matching("AppleHPMInterfaceType10") {
        if property(service, "Description") as? String == portDescription {
            result.append(Target(label: "HPM port", service: service))
        } else {
            IOObjectRelease(service)
        }
    }

    for service in matching("IOPortTransportStateDisplayPort") {
        if property(service, "TransportDescription") as? String == "\(portDescription)/DisplayPort" {
            result.append(Target(label: "DP transport", service: service))
        } else {
            IOObjectRelease(service)
        }
    }

    // The crossbar service identifies the physical USB-C port through its
    // IODPPortService child: PortType 2 is USB-C, and PortNumber is the HPM port.
    for altMode in matching("AppleATCDPAltModePort") {
        var matched = false
        for child in children(altMode) {
            let isDPService = IOObjectConformsTo(child, "IODPPortService")
            let number = property(child, "PortNumber") as? NSNumber
            let type = property(child, "PortType") as? NSNumber
            if isDPService != 0 && number?.intValue == port && type?.intValue == 2 {
                matched = true
                result.append(Target(label: "IODPPortService", service: child))
            } else {
                IOObjectRelease(child)
            }
        }
        if matched {
            result.append(Target(label: "DP Alt Mode", service: altMode))
        } else {
            IOObjectRelease(altMode)
        }
    }
    return result
}


func findHPMController(port: Int) -> (service: io_service_t, rid: UInt64)? {
    let wanted = "Port-USB-C@\(port)"
    for portService in matching("AppleHPMInterfaceType10") {
        guard property(portService, "Description") as? String == wanted else {
            IOObjectRelease(portService)
            continue
        }
        var hal = io_registry_entry_t()
        var controller = io_registry_entry_t()
        let halResult = IORegistryEntryGetParentEntry(portService, "IOService", &hal)
        let controllerResult = halResult == KERN_SUCCESS
            ? IORegistryEntryGetParentEntry(hal, "IOService", &controller)
            : halResult
        if halResult == KERN_SUCCESS { IOObjectRelease(hal) }
        IOObjectRelease(portService)
        guard controllerResult == KERN_SUCCESS,
              IOObjectConformsTo(controller, "AppleHPMARMSPMI") != 0,
              let rid = property(controller, "RID") as? NSNumber else {
            if controllerResult == KERN_SUCCESS { IOObjectRelease(controller) }
            continue
        }
        return (controller, rid.uint64Value)
    }
    return nil
}

func requireFailure(_ targets: [Target], forced: Bool) {
    guard !forced else { return }
    for target in targets {
        let hpd = (property(target.service, "HPD_State") as? NSNumber)?.intValue
        let asserted = (property(target.service, "HPDAsserted") as? NSNumber)?.boolValue
        if hpd == 2 || asserted == true {
            fputs("Refusing: \(target.label) already reports active HPD. Use status, or --force only for a controlled test.\n", stderr)
            exit(2)
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? "status"
var port = 2
if let index = arguments.firstIndex(of: "--port"), index + 1 < arguments.count {
    port = Int(arguments[index + 1]) ?? 2
}
let forced = arguments.contains("--force")

guard ["status", "probe", "open", "event", "vdm"].contains(command) else {
    fputs("Usage: recover.swift [status|probe|open|event|vdm] [config|plug|unplug|irq|discover|exit|enter] [--port 2] [--force] [--pd3]\n", stderr)
    exit(64)
}

let targets = findTargets(port: port)
guard !targets.isEmpty else {
    fputs("No USB-C DisplayPort services found for port \(port).\n", stderr)
    exit(1)
}

for target in targets { describe(target) }

if command == "probe" || command == "open" || command == "event" || command == "vdm" {
    requireFailure(targets, forced: forced)
}

if command == "probe" {
    print("\n=== IOServiceRequestProbe ===")
    for target in targets {
        let result = IOServiceRequestProbe(target.service, 0)
        print("\(target.label): \(code(result))")
        fflush(stdout)
        Thread.sleep(forTimeInterval: 0.5)
    }
}

if command == "open" {
    print("\n=== IOServiceOpen(type=0), no external methods called ===")
    for target in targets {
        var connection = io_connect_t()
        let result = IOServiceOpen(target.service, mach_task_self_, 0, &connection)
        print("\(target.label): \(code(result))")
        if result == KERN_SUCCESS { IOServiceClose(connection) }
    }
}

if command == "event" {
    let eventNames = ["config": 1, "plug": 2, "unplug": 3, "irq": 4]
    guard arguments.count > 1, let event = eventNames[arguments[1]] else {
        fputs("event requires one of: config, plug, unplug, irq\n", stderr)
        exit(64)
    }
    guard let target = targets.first(where: { $0.label == "IODPPortService" }) else {
        fputs("IODPPortService not found.\n", stderr)
        exit(1)
    }
    var connection = io_connect_t()
    var result = IOServiceOpen(target.service, mach_task_self_, 0, &connection)
    guard result == KERN_SUCCESS else {
        fputs("IODPPortService open failed: \(code(result))\n", stderr)
        exit(1)
    }
    var input = UInt64(event)
    // macOS 27.2.1 IODPPortUserClient dispatch entry 3 is _setPortEvent.
    // Its implementation forwards scalarInput[0] as IODP PortMessage:
    // 0=None, 1=ConfigChange, 2=Plug, 3=Unplug, 4=IRQ.
    result = IOConnectCallScalarMethod(connection, 3, &input, 1, nil, nil)
    print("IODPPortService setPortEvent(\(arguments[1])): \(code(result))")
    IOServiceClose(connection)
}

if command == "vdm" {
    guard arguments.count > 1 else {
        fputs("vdm requires one of: discover, exit, enter\n", stderr)
        exit(64)
    }
    let structuredVersion: UInt32 = arguments.contains("--pd3") ? 1 : 0
    let commandBits: UInt32
    switch arguments[1] {
    case "discover": commandBits = 2 // Discover Modes, object position 0.
    case "exit": commandBits = (1 << 11) | 4 // DP mode 1, Exit Mode.
    case "enter": commandBits = (1 << 11) | 3 // DP mode 1, Enter Mode.
    default:
        fputs("vdm requires one of: discover, exit, enter\n", stderr)
        exit(64)
    }
    guard let controller = findHPMController(port: port) else {
        fputs("HPM controller not found for USB-C port \(port).\n", stderr)
        exit(1)
    }
    defer { IOObjectRelease(controller.service) }
    var connection = io_connect_t()
    var result = IOServiceOpen(controller.service, mach_task_self_, 42, &connection)
    guard result == KERN_SUCCESS else {
        fputs("AppleHPMUserClient open failed: \(code(result))\n", stderr)
        exit(1)
    }
    defer { IOServiceClose(connection) }

    // Structured VDM header: DP SVID 0xff01, structured=1, request=0.
    // The VDM version is 0 for the original PD contract, or 1 with --pd3.
    let header = (UInt32(0xff01) << 16) | (1 << 15)
        | (structuredVersion << 13) | commandBits
    var bytes = withUnsafeBytes(of: header.littleEndian) { Array($0) }
    var inputs = [
        controller.rid,
        UInt64(0), // AppleHPMSOPType: SOP (the port partner).
        UInt64(bytes.count),
        UInt64(0), // Replaced with the live buffer address below.
        UInt64(0),
    ]
    print("HPM RID=\(controller.rid) SOP VDM \(arguments[1]) header=0x\(String(header, radix: 16))")
    // AppleHPMLibPriv::sendVDM on this macOS build opens connection type 42
    // and invokes entry 3 with [RID, SOPType, byteCount, dataPointer, 0].
    result = bytes.withUnsafeMutableBytes { rawBuffer in
        inputs[3] = UInt64(UInt(bitPattern: rawBuffer.baseAddress))
        return IOConnectCallScalarMethod(connection, 3, &inputs, UInt32(inputs.count), nil, nil)
    }
    print("AppleHPMUserClient sendVDM: \(code(result))")
}

for target in targets { IOObjectRelease(target.service) }
