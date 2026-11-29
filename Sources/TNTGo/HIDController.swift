import CoreFoundation
import CoreGraphics
import Foundation
import IOKit.hid
import OSLog
import TNTCore

final class HIDController {
    enum InterfaceKind {
        case touchScreen
        case touchpad
    }

    private final class Peer {
        weak var owner: HIDController?
        let device: IOHIDDevice
        let kind: InterfaceKind
        let buffer: UnsafeMutablePointer<UInt8>
        let capacity: Int
        var isOpen = false
        var isKeyboardExclusive = false
        var isTouchScreenExclusive = false
        var hasCompletedInitialOpen = false
        var deferredTouchScreenSeize: DispatchWorkItem?

        init(device: IOHIDDevice, kind: InterfaceKind) {
            self.device = device
            self.kind = kind
            let size = (HIDController.property(device, kIOHIDMaxInputReportSizeKey) as Int? ?? 64) + 1
            capacity = max(size, 64)
            buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            buffer.initialize(repeating: 0, count: capacity)
        }

        deinit { buffer.deallocate() }
    }

    var onReport: (InterfaceKind, UInt32, UnsafePointer<UInt8>, Int) -> Void = { _, _, _, _ in }
    /// Exclusive mode replays a complete keyboard. Otherwise this stream drives
    /// only unsupported Fn actions while macOS keeps ordinary typing and volume.
    var onKeyboardReport: (UInt32, UnsafePointer<UInt8>, Int) -> Void = { _, _, _ in }
    var onKeyboardReset: () -> Void = {}
    var onChange: () -> Void = {}
    var onError: (String) -> Void = { _ in }

    /// Changing this after authorization reopens the composite interface so a
    /// running app never leaves a seized keyboard without event-posting access.
    var keyboardEventPostingGranted = false {
        didSet {
            guard keyboardEventPostingGranted != oldValue else { return }
            reconfigureKeyboardCapture()
        }
    }

    /// Floating panels must stop the WindowServer from receiving the same HID
    /// contacts. Dropping events in `AppModel` is not sufficient: a nonexclusive
    /// IOHIDDevice still delivers them to macOS's own digitizer pipeline.
    var touchScreenExclusive = false {
        didSet {
            guard touchScreenExclusive != oldValue else { return }
            reconfigureTouchScreenCapture()
        }
    }

    private static let initialTouchScreenSeizeDelay: TimeInterval = 3

    private var manager: IOHIDManager?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var retryTimer: Timer?

    /// Contract: the IOKit callbacks above hold `passUnretained(self)`, so the
    /// controller must be stopped before its memory disappears. `AppModel`
    /// keeps this object for the whole process lifetime and calls `stop()` from
    /// `shutdown()`; the deinit is the last-resort guard so an ownership change
    /// can never leave scheduled callbacks pointing at freed memory.
    deinit { stop() }

    func start() {
        guard manager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        let touch: [String: Any] = [
            kIOHIDVendorIDKey: TNTGoUSB.vendorID,
            kIOHIDProductIDKey: TNTGoUSB.productID,
            kIOHIDDeviceUsagePageKey: 0x0D,
            kIOHIDDeviceUsageKey: 0x04,
        ]
        let pad: [String: Any] = [
            kIOHIDVendorIDKey: TNTGoUSB.vendorID,
            kIOHIDProductIDKey: TNTGoUSB.productID,
            kIOHIDDeviceUsagePageKey: 0x01,
            kIOHIDDeviceUsageKey: 0x06,
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, [touch, pad] as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, result, _, device in
            guard let context, result == kIOReturnSuccess else { return }
            Unmanaged<HIDController>.fromOpaque(context).takeUnretainedValue().attach(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, result, _, device in
            guard let context, result == kIOReturnSuccess else { return }
            Unmanaged<HIDController>.fromOpaque(context).takeUnretainedValue().detach(device)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue as CFString)

        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.retryClosedPeers()
        }
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        for peer in peers.values { close(peer) }
        peers.removeAll()
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue as CFString)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
    }

    func isConnected(_ kind: InterfaceKind) -> Bool {
        peers.values.contains { $0.kind == kind }
    }

    func isActive(_ kind: InterfaceKind) -> Bool {
        peers.values.contains { $0.kind == kind && $0.isOpen }
    }

    var keyboardShortcutsActive: Bool {
        peers.values.contains { $0.kind == .touchpad && $0.isKeyboardExclusive }
    }

    private func attach(_ device: IOHIDDevice) {
        let key = ObjectIdentifier(device)
        guard peers[key] == nil,
              let usagePage = Self.property(device, kIOHIDPrimaryUsagePageKey) as Int?,
              let usage = Self.property(device, kIOHIDPrimaryUsageKey) as Int? else { return }
        let kind: InterfaceKind
        if usagePage == 0x0D && usage == 0x04 {
            kind = .touchScreen
        } else if usagePage == 0x01 && usage == 0x06 {
            kind = .touchpad
        } else {
            return
        }
        let peer = Peer(device: device, kind: kind)
        peer.owner = self
        peers[key] = peer
        open(peer)
        onChange()
    }

    private func detach(_ device: IOHIDDevice) {
        let key = ObjectIdentifier(device)
        guard let peer = peers.removeValue(forKey: key) else { return }
        close(peer)
        onChange()
    }

    private func open(_ peer: Peer) {
        guard !peer.isOpen else { return }
        peer.isKeyboardExclusive = false
        peer.isTouchScreenExclusive = false
        // At login the auto keyboard may already be visible when the USB touch
        // interface appears. Seizing it immediately prevents the native Dext
        // (and even Apple's fallback event driver) from opening the interface.
        // Open the first touch client nonexclusively so DriverKit can match;
        // AppModel's refresh observes native mode before this delay expires and
        // cancels the seize. Compat-only setups still seize after the delay.
        let deferTouchScreenSeize = peer.kind == .touchScreen
            && touchScreenExclusive && !peer.hasCompletedInitialOpen
        var status = kIOReturnError
        var seizeStatus = kIOReturnSuccess
        if peer.kind == .touchpad && keyboardEventPostingGranted {
            status = IOHIDDeviceOpen(peer.device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            seizeStatus = status
            peer.isKeyboardExclusive = status == kIOReturnSuccess
        } else if peer.kind == .touchScreen && touchScreenExclusive && !deferTouchScreenSeize {
            status = IOHIDDeviceOpen(peer.device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            seizeStatus = status
            peer.isTouchScreenExclusive = status == kIOReturnSuccess
        }
        // Seizing is optional for the keyboard. For a visible floating panel,
        // the nonexclusive fallback keeps the panel usable but macOS may still
        // deliver direct touches underneath it; surface that degraded state.
        if status != kIOReturnSuccess {
            status = IOHIDDeviceOpen(peer.device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        guard status == kIOReturnSuccess else {
            if peer.kind == .touchpad {
                onError("触控板接口暂时无法打开（0x\(String(UInt32(bitPattern: status), radix: 16))）。请检查“输入监控”权限；应用会自动重试。")
            } else {
                onError("触屏接口暂时无法打开（0x\(String(UInt32(bitPattern: status), radix: 16))），应用会自动重试。")
            }
            return
        }
        if peer.kind == .touchpad && keyboardEventPostingGranted {
            if peer.isKeyboardExclusive {
                os_log("TNT go keyboard shortcut capture enabled")
            } else {
                let code = UInt32(bitPattern: seizeStatus)
                os_log("TNT go keyboard capture unavailable: 0x%x; using non-exclusive shortcut fallback", code)
            }
        }
        if peer.kind == .touchScreen && touchScreenExclusive {
            if deferTouchScreenSeize {
                os_log("TNT go deferring initial touchscreen exclusive capture for native driver matching")
            } else if peer.isTouchScreenExclusive {
                os_log("TNT go touchscreen exclusive capture enabled for virtual panels")
            } else {
                let code = UInt32(bitPattern: seizeStatus)
                os_log("TNT go touchscreen capture unavailable: 0x%x; virtual panels may pass through", code)
                onError("无法独占触屏接口（0x\(String(code, radix: 16))），虚拟面板可能出现触控穿透。请检查输入监控权限后重试。")
            }
        }

        peer.isOpen = true
        peer.hasCompletedInitialOpen = true
        let context = Unmanaged.passUnretained(peer).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(peer.device, peer.buffer, peer.capacity, { context, result, _, _, reportID, report, length in
            guard let context, result == kIOReturnSuccess else { return }
            let peer = Unmanaged<Peer>.fromOpaque(context).takeUnretainedValue()
            guard let owner = peer.owner else { return }
            if peer.kind == .touchpad {
                owner.onKeyboardReport(reportID, UnsafePointer(report), length)
            }
            owner.onReport(peer.kind, reportID, UnsafePointer(report), length)
        }, context)
        IOHIDDeviceScheduleWithRunLoop(peer.device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue as CFString)
        if deferTouchScreenSeize { scheduleInitialTouchScreenSeize(peer) }
        onChange()
    }

    private func scheduleInitialTouchScreenSeize(_ peer: Peer) {
        peer.deferredTouchScreenSeize?.cancel()
        let key = ObjectIdentifier(peer)
        let work = DispatchWorkItem { [weak self, weak peer] in
            guard let self, let peer, self.peers[key] === peer else { return }
            peer.deferredTouchScreenSeize = nil
            guard peer.isOpen, self.touchScreenExclusive, !peer.isTouchScreenExclusive else { return }
            self.close(peer)
            self.open(peer)
            self.onChange()
        }
        peer.deferredTouchScreenSeize = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.initialTouchScreenSeizeDelay,
            execute: work
        )
    }

    private func close(_ peer: Peer) {
        peer.deferredTouchScreenSeize?.cancel()
        peer.deferredTouchScreenSeize = nil
        guard peer.isOpen else { return }
        let hadKeyboard = peer.kind == .touchpad
        IOHIDDeviceRegisterInputReportCallback(peer.device, peer.buffer, peer.capacity, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(peer.device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue as CFString)
        IOHIDDeviceClose(peer.device, IOOptionBits(kIOHIDOptionsTypeNone))
        peer.isOpen = false
        peer.isKeyboardExclusive = false
        peer.isTouchScreenExclusive = false
        if hadKeyboard { onKeyboardReset() }
    }

    private func retryClosedPeers() {
        for peer in peers.values where !peer.isOpen { open(peer) }
    }

    private func reconfigureKeyboardCapture() {
        for peer in peers.values where peer.kind == .touchpad {
            let shouldCapture = keyboardEventPostingGranted
            guard peer.isOpen, peer.isKeyboardExclusive != shouldCapture else { continue }
            close(peer)
            open(peer)
        }
        onChange()
    }

    private func reconfigureTouchScreenCapture() {
        for peer in peers.values where peer.kind == .touchScreen {
            close(peer)
            open(peer)
        }
        onChange()
    }

    private static func property<T>(_ device: IOHIDDevice, _ key: String) -> T? {
        IOHIDDeviceGetProperty(device, key as CFString) as? T
    }
}
