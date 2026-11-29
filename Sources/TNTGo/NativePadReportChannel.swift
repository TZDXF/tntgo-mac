import CoreFoundation
import Darwin
import Foundation
import IOKit
import TNTGoRingC

/// Receives the TNT go composite interface's pointer reports (touchpad report
/// 2, relative mouse report 10) from the native touch dext.
///
/// The dext claims the composite interface exclusively, so HIDController's
/// IOHIDManager open fails while native touch runs; the dext also filters
/// those reports from WindowServer by design, leaving them to this app. The
/// dext's user client (IOServiceOpen type 0) maps a shared ring that this
/// channel drains and feeds into AppModel's report pipeline.
///
/// The ring layout mirrors PadReportRingHeader / PadReportEntry in
/// Experiments/DriverKitTouch/Driver/TNTGoTouchDriver.cpp — keep in lockstep.
final class NativePadReportChannel {
    private enum RingLayout {
        static let magicOffset = 0
        static let headOffset = 12
        static let tailOffset = 16
        static let entriesOffset = 24
        static let entrySize = 32
        static let entryLengthOffset = 4
        static let entryDataOffset = 16
        static let magic: UInt32 = 0x52504731  // '1GPR'
        static let entryCapacityMask: UInt32 = 2047
    }

    private enum Constants {
        static let vendorID: UInt32 = 0x31CE
        static let productID: UInt32 = 0x5101
        static let pollInterval: UInt64 = 8_000_000  // 8 ms
        static let retryInterval: UInt64 = 3_000_000_000
    }

    /// Delivered on the channel's queue: (reportID, payload bytes).
    var onReports: (([(UInt32, [UInt8])]) -> Void)?
    var onStateChange: ((Bool) -> Void)?

    private(set) var isConnected = false

    private let queue = DispatchQueue(label: "dev.tntgo.mac.padreport", qos: .userInitiated)
    private var connect: io_connect_t = IO_OBJECT_NULL
    private var ringBase: UnsafeMutableRawPointer?
    private var ringSize = 0
    private var tail: UInt32 = 0
    private var pollTimer: DispatchSourceTimer?
    private var retryTimer: DispatchSourceTimer?
    private var running = false

    func start() {
        queue.async { [weak self] in
            guard let self, !self.running else { return }
            self.running = true
            self.openChannel()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.running = false
            self.closeChannel()
        }
    }

    // MARK: - Connection

    private func openChannel() {
        guard connect == IO_OBJECT_NULL else { return }
        NSLog("TNT go pad channel: scanning for the composite driver")
        let service = findCompositeDriverService()
        guard service != IO_OBJECT_NULL else {
            NSLog("TNT go pad channel: composite driver service not found yet")
            scheduleRetry()
            return
        }
        defer { IOObjectRelease(service) }

        var opened: io_connect_t = IO_OBJECT_NULL
        let openResult = IOServiceOpen(service, mach_task_self_, 0, &opened)
        guard openResult == KERN_SUCCESS else {
            NSLog("TNT go pad channel: IOServiceOpen failed 0x%08x", openResult)
            scheduleRetry()
            return
        }
        connect = opened

        var address: mach_vm_address_t = 0
        var mappedSize: mach_vm_size_t = 0
        let mapResult = IOConnectMapMemory64(
            connect, 0, mach_task_self_, &address, &mappedSize, kIOMapAnywhere)
        guard mapResult == KERN_SUCCESS, let base = UnsafeMutableRawPointer(bitPattern: UInt(address)),
              mappedSize >= RingLayout.entriesOffset
        else {
            NSLog("TNT go pad channel: IOConnectMapMemory64 failed 0x%08x", mapResult)
            IOServiceClose(connect)
            connect = IO_OBJECT_NULL
            scheduleRetry()
            return
        }
        let magic = base.load(fromByteOffset: RingLayout.magicOffset, as: UInt32.self)
        guard magic == RingLayout.magic else {
            NSLog("TNT go pad channel: ring magic mismatch 0x%08x", magic)
            IOServiceClose(connect)
            connect = IO_OBJECT_NULL
            scheduleRetry()
            return
        }

        ringBase = base
        ringSize = Int(mappedSize)
        tail = TNTGoPadRingLoadTail(base)
        startPolling()
        setConnected(true)
        NSLog("TNT go pad channel connected, ring %llu bytes", mappedSize)
    }

    private func closeChannel() {
        stopPolling()
        if connect != IO_OBJECT_NULL {
            IOServiceClose(connect)
            connect = IO_OBJECT_NULL
        }
        ringBase = nil
        ringSize = 0
        setConnected(false)
    }

    private func setConnected(_ value: Bool) {
        guard isConnected != value else { return }
        isConnected = value
        onStateChange?(value)
    }

    /// The composite instance of the touch dext: same enumeration contract as
    /// NativeTouchDriverManager's, keyed by the primary usage 1/6.
    /// Returns the composite dext service with +1 ownership, or IO_OBJECT_NULL.
    private func findCompositeDriverService() -> io_service_t {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("AppleUserHIDEventService"), &iterator
        ) == KERN_SUCCESS else { return IO_OBJECT_NULL }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            if service == IO_OBJECT_NULL { break }
            guard let userClass = IORegistryEntryCreateCFProperty(
                service, "IOUserClass" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? String, userClass == "TNTGoTouchDriver",
                let vendorID = IORegistryEntryCreateCFProperty(
                    service, "VendorID" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? NSNumber, vendorID.uint32Value == Constants.vendorID,
                let productID = IORegistryEntryCreateCFProperty(
                    service, "ProductID" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? NSNumber, productID.uint32Value == Constants.productID,
                let usagePage = IORegistryEntryCreateCFProperty(
                    service, "PrimaryUsagePage" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? NSNumber, usagePage.uint32Value == 1,
                let usage = IORegistryEntryCreateCFProperty(
                    service, "PrimaryUsage" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? NSNumber, usage.uint32Value == 6
            else {
                IOObjectRelease(service)
                continue
            }
            return service  // +1 ownership handed to the caller
        }
        return IO_OBJECT_NULL
    }

    // MARK: - Polling

    private func startPolling() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .nanoseconds(Int(Constants.pollInterval)),
                       repeating: .nanoseconds(Int(Constants.pollInterval)))
        timer.setEventHandler { [weak self] in
            self?.drain()
        }
        timer.resume()
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .nanoseconds(Int(Constants.retryInterval)),
                       repeating: .nanoseconds(Int(Constants.retryInterval)))
        timer.setEventHandler { [weak self] in
            guard let self, self.running else { return }
            self.retryTimer?.cancel()
            self.retryTimer = nil
            self.openChannel()
        }
        timer.resume()
        retryTimer = timer
    }

    private func drain() {
        guard let base = ringBase else { return }
        let head = TNTGoPadRingLoadHead(base)
        guard tail != head else { return }

        var batch: [(UInt32, [UInt8])] = []
        batch.reserveCapacity(Int(head &- tail))
        while tail != head {
            let entry = RingLayout.entriesOffset + Int(tail & RingLayout.entryCapacityMask) * RingLayout.entrySize
            let reportID = base.load(fromByteOffset: entry, as: UInt32.self)
            let length = Int(base.load(fromByteOffset: entry + RingLayout.entryLengthOffset, as: UInt32.self))
            guard length >= 0, length <= 16 else {
                // Corrupt entry: resynchronize at the producer instead of
                // feeding the pipeline garbage.
                tail = head
                break
            }
            var payload = [UInt8](repeating: 0, count: length)
            for index in 0..<length {
                payload[index] = base.load(fromByteOffset: entry + RingLayout.entryDataOffset + index, as: UInt8.self)
            }
            batch.append((reportID, payload))
            tail &+= 1
        }
        TNTGoPadRingStoreTail(base, tail)

        guard !batch.isEmpty else { return }
        onReports?(batch)
    }
}
