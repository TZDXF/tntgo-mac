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
            // The panels are touch-driven, so the auto-show logic is inert
            // without the touchscreen.
            autoKeyboard.isEnabled = autoKeyboardEnabled && touchEnabled
            if !touchEnabled, virtualKeyboardVisible {
                autoKeyboard.noteManualKeyboardToggle(visible: false)
            }
            if !touchEnabled {
                // Floating panels are driven by the touchscreen, so they are
                // useless while touch processing is off; hide them instead of
                // leaving an inert panel on screen.
                virtualTrackpadVisible = false
                virtualKeyboardVisible = false
                resetTouch()
            }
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
            virtual.clampToVisibleBounds()
        }
    }
    @Published var touchDragMode: Int {
        didSet {
            defaults.set(touchDragMode, forKey: "touchDragMode")
            resetTouch()
        }
    }

    @Published var virtualTrackpadVisible: Bool {
        didSet {
            guard virtualTrackpadVisible != oldValue else { return }
            virtual.setTrackpadVisible(virtualTrackpadVisible)
            resetTouch()
        }
    }
    @Published var virtualKeyboardVisible: Bool {
        didSet {
            guard virtualKeyboardVisible != oldValue else { return }
            virtual.setKeyboardVisible(virtualKeyboardVisible)
            resetTouch()
            if !isApplyingAutoKeyboard {
                autoKeyboard.noteManualKeyboardToggle(visible: virtualKeyboardVisible)
            }
            if virtualKeyboardVisible {
                autoKeyboardHideSuppression = false
            }
        }
    }

    /// 聚焦文本输入框时自动弹出虚拟键盘。默认关闭。
    @Published var autoKeyboardEnabled: Bool {
        didSet {
            defaults.set(autoKeyboardEnabled, forKey: "autoKeyboardEnabled")
            autoKeyboard.isEnabled = autoKeyboardEnabled && touchEnabled
            if !autoKeyboardEnabled { autoKeyboardStatus = nil }
        }
    }

    /// 失焦后自动隐藏（仅当键盘是自动弹出的时候）。默认关闭。
    @Published var autoKeyboardHideOnFocusLoss: Bool {
        didSet {
            defaults.set(autoKeyboardHideOnFocusLoss, forKey: "autoKeyboardHideOnFocusLoss")
            autoKeyboard.hidesOnFocusLoss = autoKeyboardHideOnFocusLoss
        }
    }

    /// 忽略「有外接实体键盘」检查。接收器还在、键盘已关机是常见状态，系统
    /// 无法区分，所以把最终决定权交给用户。默认关闭。
    @Published var autoKeyboardIgnoresExternalKeyboards: Bool {
        didSet {
            defaults.set(autoKeyboardIgnoresExternalKeyboards, forKey: "autoKeyboardIgnoresExternalKeyboards")
            autoKeyboard.ignoresExternalKeyboards = autoKeyboardIgnoresExternalKeyboards
        }
    }

    /// 自动弹出当前为何不生效（权限、外接键盘等），显示在设置页。
    @Published private(set) var autoKeyboardStatus: String?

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
    private let virtual = VirtualInputController()
    private let autoKeyboard = AutoKeyboardCoordinator()
    /// True while the auto-show path is driving `virtualKeyboardVisible`, so the
    /// manual-override bookkeeping does not mistake it for a user action.
    private var isApplyingAutoKeyboard = false
    private var autoKeyboardHideSuppression = false
    private var touchEngine = TouchGestureEngine()
    private var trackpadEngine = TrackpadGestureEngine()
    private var touchDragDecision: Bool?
    private var touchOffset = InputPoint.zero
    private var touchInProgress = false
    /// Contact currently driving a floating virtual panel. While set, every
    /// other contact is ignored so a second finger cannot interleave with a
    /// panel drag or key press.
    private var virtualTouch: (id: UInt8, panel: VirtualPanelKind)?
    private var refreshTimer: Timer?

    init() {
        let storedAutoKeyboard = defaults.object(forKey: "autoKeyboardEnabled") as? Bool ?? false
        let storedAutoHide = defaults.bool(forKey: "autoKeyboardHideOnFocusLoss")
        let storedIgnoreKeyboards = defaults.bool(forKey: "autoKeyboardIgnoresExternalKeyboards")
        autoKeyboardEnabled = storedAutoKeyboard
        autoKeyboardHideOnFocusLoss = storedAutoHide
        autoKeyboardIgnoresExternalKeyboards = storedIgnoreKeyboards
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
        // The panels are driven by the touchscreen only, so they stay hidden
        // while touch processing is disabled.
        let touchOn = defaults.object(forKey: "touchEnabled") as? Bool ?? true
        virtualTrackpadVisible = touchOn && defaults.bool(forKey: "virtualTrackpadVisible")
        virtualKeyboardVisible = touchOn && defaults.bool(forKey: "virtualKeyboardVisible")
        loginItemEnabled = SMAppService.mainApp.status == .enabled

        mapper.selectedDisplayID = selectedDisplayID
        poster.pointerSpeed = pointerSpeed
        poster.scrollSpeed = scrollSpeed
        poster.reverseScroll = reverseScroll
        poster.touchReverseScroll = touchReverseScroll
        poster.tapToClick = tapToClick
        poster.gesturesEnabled = gesturesEnabled
        poster.displayBounds = { [weak self] in self?.mapper.unitedBounds ?? .null }
        virtual.onPointerAction = { [weak self] action in self?.poster.postVirtualPointer(action) }
        virtual.onKeyStroke = { [weak self] stroke in self?.poster.postVirtualKey(stroke) }
        virtual.placementBounds = { [weak self] in
            guard let self else { return .null }
            return mapper.targetDisplay?.bounds
                ?? mapper.displays.first?.bounds
                ?? CGDisplayBounds(CGMainDisplayID())
        }

        autoKeyboard.onShow = { [weak self] frame in
            guard let self else { return }
            // Only a frame that actually moved the panel may drop the user's
            // in-flight touch. Without this guard every 0.5 s probe on a field
            // with no AX frame released a drag mid-gesture.
            let moved = self.virtual.keyboardFrame != frame
            self.isApplyingAutoKeyboard = true
            self.virtual.setKeyboardVisible(true, frame: frame)
            self.virtualKeyboardVisible = true
            self.isApplyingAutoKeyboard = false
            if moved { self.resetTouch() }
        }
        autoKeyboard.onHide = { [weak self] in
            guard let self, self.virtualKeyboardVisible else { return }
            self.isApplyingAutoKeyboard = true
            self.virtualKeyboardVisible = false
            self.isApplyingAutoKeyboard = false
            self.resetTouch()
        }
        autoKeyboard.isKeyboardVisible = { [weak self] in self?.virtualKeyboardVisible ?? false }
        autoKeyboard.keyboardSize = { [weak self] in
            // Solve against the *user's* preferred size, not whatever the panel
            // currently shows: an auto-shrunk panel would otherwise feed its
            // shrunken size back in and keep shrinking on every field change.
            guard let self else { return VirtualKeyboardLayout.defaultSize }
            return self.virtual.preferredKeyboardSize
        }
        autoKeyboard.displayBounds = { [weak self] in
            guard let self else { return [] }
            return self.mapper.displays.map(\.bounds)
        }
        autoKeyboard.fallbackDisplay = { [weak self] in
            guard let self else { return CGDisplayBounds(CGMainDisplayID()) }
            return self.mapper.targetDisplay?.bounds
                ?? self.mapper.displays.first?.bounds
                ?? CGDisplayBounds(CGMainDisplayID())
        }
        autoKeyboard.onStatusChange = { [weak self] status in
            self?.autoKeyboardStatus = status
        }
        virtual.onUserMovedPanels = { [weak self] panel in
            // Dragging the keyboard is a manual placement decision; dragging the
            // trackpad is unrelated to the auto-popup logic.
            guard panel == .keyboard else { return }
            self?.autoKeyboard.noteUserMovedKeyboard()
        }
        autoKeyboard.isEnabled = autoKeyboardEnabled
        autoKeyboard.hidesOnFocusLoss = autoKeyboardHideOnFocusLoss
        autoKeyboard.ignoresExternalKeyboards = autoKeyboardIgnoresExternalKeyboards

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
        if touchEnabled { virtual.restoreVisibility() }
        autoKeyboard.applyStoredSettings(touchEnabled: touchEnabled)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func shutdown() {
        refreshTimer?.invalidate()
        autoKeyboard.stop()
        hid.stop()
        pointerActivityMonitor.stop()
        battery.stop()
        media.shutdown()
        virtual.hideAll()
        resetTouch()
        resetTrackpad()
    }

    func refresh() {
        mapper.refresh()
        if autoKeyboardEnabled { autoKeyboard.refreshStatus() }
        displays = mapper.displays
        inputMonitoringGranted = permissions.inputMonitoringGranted
        eventPostingGranted = permissions.eventPostingGranted
        if inputMonitoringGranted { pointerActivityMonitor.start() }
        loginItemEnabled = SMAppService.mainApp.status == .enabled
        media.refresh()
        virtual.clampToVisibleBounds()
        refreshDeviceState()
    }

    /// Restores both panels to their default size and position.
    func resetVirtualPanels() {
        virtual.resetFrames()
        resetTouch()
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
        endVirtualTouch()
        touchEngine.reset()
        touchDragDecision = nil
        touchOffset = .zero
        touchInProgress = false
        poster.releaseAll()
    }

    private func endVirtualTouch() {
        guard let virtualTouch else { return }
        self.virtualTouch = nil
        virtual.endTouch(id: virtualTouch.id)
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

                // A floating panel owns the whole touch stream while a finger is
                // on it: moving that one contact drives the panel, and every other
                // contact is dropped so a stray finger cannot type or drag too.
                if let owned = virtualTouch {
                    if let contact = rawContacts.first(where: { $0.id == owned.id }) {
                        virtual.continueTouch(id: owned.id, at: contact.point)
                    } else {
                        // The owning finger lifted or was lost: release the panel
                        // and return the touch pipeline to a clean state.
                        resetTouch()
                    }
                    return
                }

                if rawContacts.isEmpty {
                    // Release actions are posted below; showing the cursor here
                    // guarantees tap/drag completion cannot leave it hidden.
                    poster.touchEnded()
                    touchDragDecision = nil
                    touchOffset = .zero
                    touchInProgress = false
                } else {
                    // Panel ownership is decided once, on the report that starts
                    // the contact. A finger that begins elsewhere and slides onto
                    // a panel keeps driving the app underneath, exactly like a
                    // real overlay would not be touched by accident.
                    if !touchInProgress, rawContacts.count == 1, let first = rawContacts.first,
                       let panel = virtual.panel(at: first.point) {
                        virtualTouch = (first.id, panel)
                        // Anything the touch pipeline already started (a direct
                        // drag, a pan, inertia) must end before the panel takes
                        // over, otherwise it would be left hanging.
                        poster.releaseAll()
                        touchEngine.reset()
                        touchDragDecision = nil
                        touchOffset = .zero
                        virtual.beginTouch(id: first.id, panel: panel, at: first.point)
                        return
                    }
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
