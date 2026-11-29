import Darwin
import Foundation
import IOKit
import TNTCore

/// Reads the battery notifications exposed by TNT go's USB CDC serial interface.
/// No input permission is required; discovery never opens an unrelated serial device.
final class BatteryMonitor {
    var onUpdate: (BatteryStatus?, Bool) -> Void = { _, _ in }

    private let queue = DispatchQueue(label: "dev.tntgo.mac.battery", qos: .utility)
    private let lock = NSLock()
    private var running = false
    // Bumped on every start/stop transition so an in-flight monitor loop that
    // is stuck in `sleep(2)` cannot survive a stop() + quick start() pair and
    // end up reading the same serial port as the new loop.
    private var generation = 0

    private func isActive(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && generation == self.generation
    }

    func start() {
        lock.lock()
        guard !running else {
            lock.unlock()
            return
        }
        running = true
        generation += 1
        let gen = generation
        lock.unlock()
        queue.async { self.monitor(generation: gen) }
    }

    func stop() {
        lock.lock()
        running = false
        generation += 1
        lock.unlock()
        onUpdate(nil, false)
    }

    private func monitor(generation: Int) {
        var lastReport: (status: BatteryStatus?, connected: Bool) = (nil, false)
        while isActive(generation) {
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
            while isActive(generation) {
                let now = Date()
                if now >= nextQuery {
                    _ = Self.write(Data("at+adb\r\n".utf8), to: descriptor)
                    nextQuery = now.addingTimeInterval(30)
                }

                // select() cannot watch fds >= FD_SETSIZE; fall back to polling
                // the nonblocking descriptor instead of corrupting the fd_set.
                let pollable = descriptor < FD_SETSIZE
                var readSet = fd_set()
                if pollable { Self.fdSet(descriptor, &readSet) }
                var timeout = timeval(tv_sec: 0, tv_usec: 250_000)
                let result = pollable
                    ? select(descriptor + 1, &readSet, nil, nil, &timeout)
                    : 1
                if result > 0 {
                    var bytes = [UInt8](repeating: 0, count: 1024)
                    let count = read(descriptor, &bytes, bytes.count)
                    if count < 0 {
                        // Nonblocking: EAGAIN just means nothing new; EINTR is
                        // a signal pause. Anything else tears the session down.
                        if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
                        break
                    }
                    if count == 0 { break }
                    buffer.append(contentsOf: bytes.prefix(count))
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        let lineData = buffer.prefix(upTo: newline)
                        buffer.removeSubrange(...newline)
                        guard let line = String(data: Data(lineData), encoding: .utf8),
                              let status = BatteryReport.status(in: line) else { continue }
                        if lastReport != (status, true) { onUpdate(status, true) }
                        lastReport = (status, true)
                    }
                    if buffer.count > 4096 { buffer.removeAll(keepingCapacity: true) }
                } else if result < 0 && errno != EINTR {
                    break
                }
            }
            close(descriptor)
            if lastReport != (nil, false) { onUpdate(nil, false) }
            lastReport = (nil, false)
            if isActive(generation) { sleep(2) }
        }
    }

    private static func findTNTGoSerialPort() -> String? {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let path = property("IOCalloutDevice", service) as? String, path.hasPrefix("/dev/cu.") else { continue }
            // Walk serial client → interface → USB device, where idVendor and
            // idProduct live. Every acquired parent must outlive its last
            // registry call: releasing a handle *before* GetParentEntry (the
            // old order) destroyed the caller's port right and silently
            // stopped traversal past the first hop, and the break path leaked
            // the last parent. `owned` is released on every exit here.
            var entry = service
            var owned: io_registry_entry_t?
            defer { if let owned { IOObjectRelease(owned) } }
            while true {
                let vendorID = property("idVendor", entry) as? Int
                let productID = property("idProduct", entry) as? Int
                if vendorID == TNTGoUSB.vendorID, productID == TNTGoUSB.productID { return path }
                var parent = io_registry_entry_t()
                guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == kIOReturnSuccess else { break }
                if let owned { IOObjectRelease(owned) }
                entry = parent
                owned = parent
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
        // TIOCEXCL (unlike O_EXCL) actually keeps other openers from stealing
        // bytes from this callout port.
        if ioctl(descriptor, TIOCEXCL) != 0 {
            close(descriptor)
            return nil
        }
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
        // Guarded bit-set (Swift does not import the FD_SET macro): an fd
        // beyond FD_SETSIZE must never scribble past the fixed 1024-bit
        // structure. Callers fall back to polling such descriptors.
        guard descriptor >= 0, descriptor < FD_SETSIZE else { return }
        let index = Int(descriptor) / 32
        let bit = Int32(1) << Int32(Int(descriptor) % 32)
        withUnsafeMutablePointer(to: &set) { pointer in
            pointer.withMemoryRebound(to: Int32.self, capacity: 32) { words in
                words[index] |= bit
            }
        }
    }
}
