import Combine
import CoreGraphics
import Foundation
import ServiceManagement
import TNTCore

@MainActor
final class AppModel: ObservableObject {
    let media = MediaDeviceModel()

    @Published var touchEnabled: Bool {
        didSet {
            defaults.set(touchEnabled, forKey: "touchEnabled")
            if !touchEnabled { resetTouch() }
        }
    }
    @Published var trackpadEnabled: Bool {
        didSet {
            defaults.set(trackpadEnabled, forKey: "trackpadEnabled")
            if !trackpadEnabled { resetTrackpad() }
        }
    }
    @Published var tapToClick: Bool {
        didSet {
            defaults.set(tapToClick, forKey: "tapToClick")
            poster.tapToClick = tapToClick
        }
    }
    @Published var gesturesEnabled: Bool {
        didSet {
            defaults.set(gesturesEnabled, forKey: "gesturesEnabled")
            poster.gesturesEnabled = gesturesEnabled
        }
    }
    @Published var pointerSpeed: Double {
        didSet {
            defaults.set(pointerSpeed, forKey: "pointerSpeed")
            poster.pointerSpeed = pointerSpeed
        }
    }
    @Published var scrollSpeed: Double {
        didSet {
            defaults.set(scrollSpeed, forKey: "scrollSpeed")
            poster.scrollSpeed = scrollSpeed
        }
    }
    @Published var reverseScroll: Bool {
        didSet {
            defaults.set(reverseScroll, forKey: "reverseScroll")
            poster.reverseScroll = reverseScroll
        }
    }
    @Published var touchReverseScroll: Bool {
        didSet {
            defaults.set(touchReverseScroll, forKey: "touchReverseScroll")
            poster.touchReverseScroll = touchReverseScroll
        }
    }
    @Published var selectedDisplayID: CGDirectDisplayID {
        didSet {
            defaults.set(selectedDisplayID, forKey: "selectedDisplayID")
            mapper.selectedDisplayID = selectedDisplayID
            resetTouch()
        }
    }
    @Published var touchDragMode: Int {
        didSet {
            defaults.set(touchDragMode, forKey: "touchDragMode")
            resetTouch()
        }
    }

    @Published private(set) var touchConnected = false
    @Published private(set) var touchActive = false
    @Published private(set) var trackpadConnected = false
    @Published private(set) var trackpadActive = false
    @Published private(set) var inputMonitoringGranted = false
    @Published private(set) var eventPostingGranted = false
    @Published private(set) var displays: [DisplayInfo] = []
    @Published private(set) var loginItemEnabled = false
    @Published private(set) var batteryPercentage: Int?
    @Published private(set) var batteryConnected = false
    @Published var lastError: String?

    private let defaults = UserDefaults.standard
    private let permissions = PermissionManager()
    private let hid = HIDController()
    private let battery = BatteryMonitor()
    private let poster = EventPoster()
    private let pointerActivityMonitor = PointerActivityMonitor()
    private let mapper = DisplayMapper()
    private let touchClassifier = TouchInteractionClassifier()
    private var touchEngine = TouchGestureEngine()
    private var trackpadEngine = TrackpadGestureEngine()
    private var touchDragDecision: Bool?
    private var touchOffset = InputPoint.zero
    private var touchInProgress = false
    private var refreshTimer: Timer?

    init() {
        touchEnabled = defaults.object(forKey: "touchEnabled") as? Bool ?? true
        trackpadEnabled = defaults.object(forKey: "trackpadEnabled") as? Bool ?? true
        tapToClick = defaults.object(forKey: "tapToClick") as? Bool ?? true
        gesturesEnabled = defaults.object(forKey: "gesturesEnabled") as? Bool ?? true
        pointerSpeed = defaults.object(forKey: "pointerSpeed") as? Double ?? 1.0
        scrollSpeed = defaults.object(forKey: "scrollSpeed") as? Double ?? 1.0
        reverseScroll = defaults.bool(forKey: "reverseScroll")
        touchReverseScroll = defaults.bool(forKey: "touchReverseScroll")
        selectedDisplayID = CGDirectDisplayID(defaults.integer(forKey: "selectedDisplayID"))
        touchDragMode = defaults.integer(forKey: "touchDragMode")
        loginItemEnabled = SMAppService.mainApp.status == .enabled

        mapper.selectedDisplayID = selectedDisplayID
        poster.pointerSpeed = pointerSpeed
        poster.scrollSpeed = scrollSpeed
        poster.reverseScroll = reverseScroll
        poster.touchReverseScroll = touchReverseScroll
        poster.tapToClick = tapToClick
        poster.gesturesEnabled = gesturesEnabled
        poster.displayBounds = { [weak self] in self?.mapper.unitedBounds ?? .null }

        hid.onReport = { [weak self] kind, reportID, report, length in
            self?.handleReport(kind: kind, reportID: reportID, report: report, length: length)
        }
        hid.onChange = { [weak self] in self?.refreshDeviceState() }
        hid.onError = { [weak self] error in self?.lastError = error }
        pointerActivityMonitor.onPointerActivity = { [weak self] in
            self?.poster.externalPointerActivity()
        }
        battery.onUpdate = { [weak self] percentage, connected in
            Task { @MainActor in
                self?.batteryPercentage = percentage
                self?.batteryConnected = connected
            }
        }

        refresh()
        hid.start()
        pointerActivityMonitor.start()
        battery.start()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func shutdown() {
        refreshTimer?.invalidate()
        hid.stop()
        pointerActivityMonitor.stop()
        battery.stop()
        media.shutdown()
        resetTouch()
        resetTrackpad()
    }

    func refresh() {
        mapper.refresh()
        displays = mapper.displays
        inputMonitoringGranted = permissions.inputMonitoringGranted
        eventPostingGranted = permissions.eventPostingGranted
        if inputMonitoringGranted { pointerActivityMonitor.start() }
        loginItemEnabled = SMAppService.mainApp.status == .enabled
        media.refresh()
        refreshDeviceState()
    }

    func requestInputMonitoring() {
        permissions.requestInputMonitoring()
    }

    func requestEventPosting() {
        permissions.requestEventPosting()
    }

    func setLoginItem(enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lastError = nil
        } catch {
            lastError = "登录项设置失败：\(error.localizedDescription)"
        }
        loginItemEnabled = SMAppService.mainApp.status == .enabled
    }

    func resetGestures() {
        resetTouch()
        resetTrackpad()
    }

    private func refreshDeviceState() {
        let wasTouchActive = touchActive
        let wasTrackpadActive = trackpadActive
        touchConnected = hid.isConnected(.touchScreen)
        touchActive = hid.isActive(.touchScreen)
        trackpadConnected = hid.isConnected(.touchpad)
        trackpadActive = hid.isActive(.touchpad)
        if wasTouchActive && !touchActive { resetTouch() }
        if wasTrackpadActive && !trackpadActive { resetTrackpad() }
        if touchActive && trackpadActive { lastError = nil }
    }

    private func resetTouch() {
        touchEngine.reset()
        touchDragDecision = nil
        touchOffset = .zero
        touchInProgress = false
        poster.releaseAll()
    }

    private func resetTrackpad() {
        trackpadEngine.reset()
        poster.releaseAll()
    }

    private func handleReport(kind: HIDController.InterfaceKind, reportID: UInt32, report: UnsafePointer<UInt8>, length: Int) {
        var bytes = Array(UnsafeBufferPointer(start: report, count: length))
        let id = UInt8(truncatingIfNeeded: reportID)
        let withoutIDLengths: [UInt8: Int] = [
            TouchScreenReport.reportID: TouchScreenReport.byteCount - 1,
            TouchpadReport.reportID: TouchpadReport.byteCount - 1,
            RelativeMouseReport.reportID: RelativeMouseReport.byteCount - 1,
        ]
        if bytes.count == withoutIDLengths[id] || (id != 0 && bytes.first != id) {
            bytes.insert(id, at: 0)
        }

        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            switch kind {
            case .touchScreen:
                guard touchEnabled, let touch = TouchScreenReport(bytes: base, count: buffer.count) else { return }
                let rawContacts = touch.contacts.filter(\.isActive).compactMap { contact -> (id: UInt8, point: InputPoint)? in
                    guard let point = mapper.point(for: contact) else { return nil }
                    return (contact.id, point)
                }
                if rawContacts.isEmpty {
                    // Release actions are posted below; showing the cursor here
                    // guarantees tap/drag completion cannot leave it hidden.
                    poster.touchEnded()
                    touchDragDecision = nil
                    touchOffset = .zero
                    touchInProgress = false
                } else {
                    poster.touchBeganOrContinued()
                    if !touchInProgress {
                        touchInProgress = true
                        if rawContacts.count == 1, let first = rawContacts.first {
                            let target = touchClassifier.resolveTouchPoint(at: first.point)
                            touchOffset = target.point - first.point
                            touchDragDecision = target.allowsDirectDrag
                        }
                    }
                }
                let contacts = rawContacts.map { (id: $0.id, point: $0.point + touchOffset) }
                let actions = touchEngine.process(
                    contacts: contacts,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    directDragAllowed: allowsDirectDrag(contacts: contacts)
                )
                for action in actions { poster.post(action) }

            case .touchpad:
                guard trackpadEnabled else { return }
                if id == TouchpadReport.reportID, let pad = TouchpadReport(bytes: base, count: buffer.count) {
                    let actions = trackpadEngine.process(report: pad, timestamp: ProcessInfo.processInfo.systemUptime)
                    for action in actions { poster.post(action) }
                } else if id == RelativeMouseReport.reportID, let mouse = RelativeMouseReport(bytes: base, count: buffer.count) {
                    poster.post(mouse: mouse)
                }
            }
        }
    }

    private func allowsDirectDrag(contacts: [(id: UInt8, point: InputPoint)]) -> Bool {
        guard touchDragMode != 1, let point = contacts.first?.point else { return false }
        if touchDragMode == 2 { return true }
        guard contacts.count == 1 else { return false }
        if let touchDragDecision { return touchDragDecision }
        let decision = touchClassifier.allowsDirectDrag(at: point)
        touchDragDecision = decision
        return decision
    }
}
