import Darwin
import Foundation
import IOKit
import TNTCore

/// Reads the battery notifications exposed by TNT go's USB CDC serial interface.
/// No input permission is required; discovery never opens an unrelated serial device.
final class BatteryMonitor {
    var onUpdate: (Int?, Bool) -> Void = { _, _ in }

    private let queue = DispatchQueue(label: "dev.tntgo.mac.battery", qos: .utility)
    private let lock = NSLock()
    private var running = false
    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    func start() {
        lock.lock()
        guard !running else {
            lock.unlock()
            return
        }
        running = true
        lock.unlock()
        queue.async { self.monitor() }
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        onUpdate(nil, false)
    }

    private func monitor() {
        var lastReport: (percentage: Int?, connected: Bool) = (nil, false)
        while isRunning {
            guard let path = Self.findTNTGoSerialPort(),
                  let descriptor = Self.open(path: path) else {
                if lastReport != (nil, false) { onUpdate(nil, false) }
                lastReport = (nil, false)
                sleep(2)
                continue
            }

            onUpdate(nil, true)
            lastReport = (nil, true)
            var buffer = Data()
            var nextQuery = Date.distantPast
            while isRunning {
                let now = Date()
                if now >= nextQuery {
                    _ = Self.write(Data("at+adb\r\n".utf8), to: descriptor)
                    nextQuery = now.addingTimeInterval(30)
                }

                var readSet = fd_set()
                Self.fdSet(descriptor, &readSet)
                var timeout = timeval(tv_sec: 0, tv_usec: 250_000)
                let result = select(descriptor + 1, &readSet, nil, nil, &timeout)
                if result > 0 {
                    var bytes = [UInt8](repeating: 0, count: 1024)
                    let count = read(descriptor, &bytes, bytes.count)
                    if count <= 0 { break }
                    buffer.append(contentsOf: bytes.prefix(count))
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        let lineData = buffer.prefix(upTo: newline)
                        buffer.removeSubrange(...newline)
                        guard let line = String(data: Data(lineData), encoding: .utf8),
                              let percentage = BatteryReport.percentage(in: line) else { continue }
                        if lastReport != (percentage, true) { onUpdate(percentage, true) }
                        lastReport = (percentage, true)
                    }
                    if buffer.count > 4096 { buffer.removeAll(keepingCapacity: true) }
                } else if result < 0 && errno != EINTR {
                    break
                }
            }
            close(descriptor)
            if lastReport != (nil, false) { onUpdate(nil, false) }
            lastReport = (nil, false)
            if isRunning { sleep(2) }
        }
    }

    private static func findTNTGoSerialPort() -> String? {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let path = property("IOCalloutDevice", service) as? String, path.hasPrefix("/dev/cu.") else { continue }
            var entry = service
            var retainEntry = false
            while entry != 0 {
                let vendorID = property("idVendor", entry) as? Int
                let productID = property("idProduct", entry) as? Int
                if retainEntry { IOObjectRelease(entry) }
                if vendorID == TNTGoUSB.vendorID, productID == TNTGoUSB.productID { return path }
                var parent = io_registry_entry_t()
                guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == kIOReturnSuccess else { break }
                entry = parent
                retainEntry = true
            }
        }
        return nil
    }

    private static func property(_ key: String, _ entry: io_registry_entry_t) -> Any? {
        guard let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
        return value
    }

    private static func open(path: String) -> Int32? {
        let descriptor = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_EXCL)
        guard descriptor >= 0 else { return nil }
        var settings = termios()
        guard tcgetattr(descriptor, &settings) == 0 else {
            close(descriptor)
            return nil
        }
        cfmakeraw(&settings)
        settings.c_cflag = tcflag_t(CS8 | CREAD | CLOCAL)
        settings.c_ispeed = speed_t(B115200)
        settings.c_ospeed = speed_t(B115200)
        guard tcsetattr(descriptor, TCSANOW, &settings) == 0 else {
            close(descriptor)
            return nil
        }
        tcflush(descriptor, TCIOFLUSH)
        return descriptor
    }

    private static func write(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress else { return false }
            return Darwin.write(descriptor, address, bytes.count) == bytes.count
        }
    }

    private static func fdSet(_ descriptor: Int32, _ set: inout fd_set) {
        let index = Int(descriptor) / 32
        let bit = Int32(1) << Int32(Int(descriptor) % 32)
        withUnsafeMutablePointer(to: &set) { pointer in
            pointer.withMemoryRebound(to: Int32.self, capacity: 32) { words in
                words[index] |= bit
            }
        }
    }
}
