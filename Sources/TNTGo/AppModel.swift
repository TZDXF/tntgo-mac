import Combine
import CoreGraphics
import Foundation
import ServiceManagement
import TNTCore

struct PenInputSample: Equatable {
    enum Phase: Equatable {
        case hover
        case drawing
        case ended
    }

    let id: UInt64
    let point: InputPoint
    let pressure: UInt16
    let x: UInt16
    let y: UInt16
    let phase: Phase
}

@MainActor
final class AppModel: ObservableObject {
    private enum TrackpadDebugMode {
        case off
        case debugging
        case waitingForRelease
    }

    let media = MediaDeviceModel()
    let pencil = PencilBluetoothModel()
    /// Software-volume route: the system default output can be the app's own
    /// virtual device, whose PCM is played to the physical TNT go speaker.
    let virtualAudio = VirtualAudioRouter()
    /// Live digitizer-pen status for the settings page, isolated so pen
    /// reports never re-render the rest of the settings window.
    let penStatus = PenStatusModel()
    let trackpadContactPreview = TrackpadContactPreviewModel()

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
    @Published var penEnabled: Bool {
        didSet {
            defaults.set(penEnabled, forKey: "penEnabled")
            if !penEnabled {
                penInProgress = false
                penStatus.barrelClickSent = false
                poster.releaseAll()
            }
        }
    }
    @Published var pencilBarrelClickAction: PencilButtonAction {
        didSet { defaults.set(pencilBarrelClickAction.rawValue, forKey: "pencilBarrelClickAction") }
    }
    @Published var pencilBarrelDoubleClickAction: PencilButtonAction {
        didSet { defaults.set(pencilBarrelDoubleClickAction.rawValue, forKey: "pencilBarrelDoubleClickAction") }
    }
    @Published var pencilTopClickAction: PencilButtonAction {
        didSet { defaults.set(pencilTopClickAction.rawValue, forKey: "pencilTopClickAction") }
    }
    @Published var pencilTopDoubleClickAction: PencilButtonAction {
        didSet { defaults.set(pencilTopDoubleClickAction.rawValue, forKey: "pencilTopDoubleClickAction") }
    }
    @Published var pencilTopLongPressAction: PencilButtonAction {
        didSet { defaults.set(pencilTopLongPressAction.rawValue, forKey: "pencilTopLongPressAction") }
    }
    @Published var trackpadEnabled: Bool {
        didSet {
            defaults.set(trackpadEnabled, forKey: "trackpadEnabled")
            if !trackpadEnabled { resetTrackpad() }
        }
    }
    @Published var keyboardShortcutsEnabled: Bool {
        didSet {
            defaults.set(keyboardShortcutsEnabled, forKey: "keyboardShortcutsEnabled")
            resetKeyboard()
            hid.keyboardEventPostingGranted = eventPostingGranted && keyboardShortcutsEnabled
            refreshDeviceState()
        }
    }
    @Published var keyboardDictationHoldToTalk: Bool {
        didSet {
            defaults.set(keyboardDictationHoldToTalk, forKey: "keyboardDictationHoldToTalk")
            poster.keyboardDictationHoldToTalk = keyboardDictationHoldToTalk
        }
    }
    @Published var inputBindings: [String: String] {
        didSet {
            defaults.set(inputBindings, forKey: "inputBindings")
            poster.inputBindings = inputBindings
            if TrackpadBindingOption.options.contains(where: { inputBindings[$0.gesture.rawValue] != oldValue[$0.gesture.rawValue] }) {
                applyTrackpadMapping()
            }
        }
    }

    /// Shared by the TNT go screenshot key and the pencil's screenshot action.
    @Published var screenshotMode: ScreenshotMode {
        didSet {
            defaults.set(screenshotMode.rawValue, forKey: "screenshotMode")
            poster.screenshotMode = screenshotMode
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
            if gesturesEnabled != oldValue {
                resetNativePinch(suppressUntilRelease: nativeTouchContactActive)
            }
        }
    }
    @Published var nativeTouchZoomEnabled: Bool {
        didSet {
            defaults.set(nativeTouchZoomEnabled, forKey: "nativeTouchZoomEnabled")
            if nativeTouchZoomEnabled != oldValue {
                resetNativePinch(suppressUntilRelease: nativeTouchContactActive)
            }
        }
    }
    @Published var nativeTouchSystemPinchEnabled: Bool {
        didSet {
            defaults.set(nativeTouchSystemPinchEnabled, forKey: "nativeTouchSystemPinchEnabled")
            if nativeTouchSystemPinchEnabled != oldValue {
                resetNativePinch(suppressUntilRelease: nativeTouchContactActive)
            }
        }
    }
    @Published var trackpadRotationEnabled: Bool {
        didSet {
            defaults.set(trackpadRotationEnabled, forKey: "trackpadRotationEnabled")
            applyTwoFingerOptions()
        }
    }
    @Published var trackpadAxisLockEnabled: Bool {
        didSet {
            defaults.set(trackpadAxisLockEnabled, forKey: "trackpadAxisLockEnabled")
            applyTwoFingerOptions()
        }
    }
    /// macOS 辅助功能式三指拖移。默认关；开启时三指轻扫族整体让位
    /// （`TrackpadGesture.mutuallyExclusiveWith`），与 macOS 行为一致。
    @Published var trackpadThreeFingerDrag: Bool {
        didSet {
            defaults.set(trackpadThreeFingerDrag, forKey: "trackpadThreeFingerDrag")
            applyTrackpadMapping()
        }
    }
    /// 双指横滑切换空间（快甩+强水平轴仲裁）。默认开，对齐 MacBook 默认值；
    /// 横向滚动误触发时可关闭。
    @Published var trackpadTwoFingerSpaceSwitch: Bool {
        didSet {
            defaults.set(trackpadTwoFingerSpaceSwitch, forKey: "trackpadTwoFingerSpaceSwitch")
            applyTrackpadMapping()
        }
    }
    /// 双指右缘滑入通知中心。默认开，对齐 MacBook。
    @Published var trackpadEdgeSwipe: Bool {
        didSet {
            defaults.set(trackpadEdgeSwipe, forKey: "trackpadEdgeSwipe")
            applyTrackpadMapping()
        }
    }
    /// 双指双击智能缩放。依赖的合成字段尚未在本机验证（探针 `--gesture-fields`），
    /// 验证通过前保持关闭。
    @Published var trackpadSmartZoom: Bool {
        didSet {
            defaults.set(trackpadSmartZoom, forKey: "trackpadSmartZoom")
            applyTrackpadMapping()
        }
    }
    /// 三指轻点的动作：MacBook 上的「查找/数据检测器」没有公开触发方式，
    /// 所以默认无动作；想要的话可以绑回 Spotlight。取值 "none"/"spotlight"。
    @Published var threeFingerTapAction: String {
        didSet {
            defaults.set(threeFingerTapAction, forKey: "threeFingerTapAction")
            applyTrackpadMapping()
        }
    }
    /// 四指轻点的动作。MacBook 没有这个手势，默认无动作；可绑回通知中心。
    /// 取值 "none"/"notificationCenter"。
    @Published var fourFingerTapAction: String {
        didSet {
            defaults.set(fourFingerTapAction, forKey: "fourFingerTapAction")
            applyTrackpadMapping()
        }
    }
    @Published var pointerSpeed: Double {
        didSet {
            defaults.set(pointerSpeed, forKey: "pointerSpeed")
            poster.pointerSpeed = pointerSpeed
        }
    }
    @Published var virtualTrackpadSpeed: Double {
        didSet {
            defaults.set(virtualTrackpadSpeed, forKey: "virtualTrackpadSpeed")
            poster.virtualTrackpadSpeed = virtualTrackpadSpeed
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

    /// 触摸时在指尖位置显示圆点提示。兼容模式与原生直接触控都生效；悬浮
    /// 面板触控自带反馈，不显示。默认关闭。
    @Published var touchHintEnabled: Bool {
        didSet {
            defaults.set(touchHintEnabled, forKey: "touchHintEnabled")
            if !touchHintEnabled { touchHint.hideAll() }
        }
    }

    @Published var virtualTrackpadVisible: Bool {
        didSet {
            guard virtualTrackpadVisible != oldValue else { return }
            virtual.setTrackpadVisible(virtualTrackpadVisible)
            updateTouchScreenCapture()
            resetTouch()
        }
    }
    @Published var virtualKeyboardVisible: Bool {
        didSet {
            guard virtualKeyboardVisible != oldValue else { return }
            virtual.setKeyboardVisible(virtualKeyboardVisible)
            updateTouchScreenCapture()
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
    /// 无法区分，所以把最终决定权交给用户。打开后只忽略下方设备列表中勾选的
    /// 键盘，未勾选的实体键盘仍会阻止自动弹出。默认关闭。
    @Published var autoKeyboardIgnoresExternalKeyboards: Bool {
        didSet {
            defaults.set(autoKeyboardIgnoresExternalKeyboards, forKey: "autoKeyboardIgnoresExternalKeyboards")
            autoKeyboard.ignoresExternalKeyboards = autoKeyboardIgnoresExternalKeyboards
        }
    }

    /// 自动弹出当前为何不生效（权限、外接键盘等），显示在设置页。
    @Published private(set) var autoKeyboardStatus: String?

    /// External physical keyboards currently visible to IORegistry. This drives
    /// the per-device list in the virtual-keyboard settings pane.
    @Published private(set) var externalKeyboards: [KeyboardDeviceInfo] = []

    @Published private(set) var touchConnected = false
    @Published private(set) var touchActive = false
    @Published private(set) var trackpadConnected = false
    @Published private(set) var trackpadActive = false
    @Published private var trackpadDebugMode = TrackpadDebugMode.off
    var trackpadDebugging: Bool { trackpadDebugMode == .debugging }
    @Published private(set) var keyboardShortcutsActive = false
    @Published private(set) var keyboardShortcutsExclusive = false
    @Published private(set) var inputMonitoringGranted = false
    @Published private(set) var eventPostingGranted = false
    @Published private(set) var displays: [DisplayInfo] = []
    @Published private(set) var loginItemEnabled = false
    @Published private(set) var batteryStatus: BatteryStatus?
    @Published private(set) var batteryConnected = false
    @Published private(set) var nativeTouchState = NativeTouchDriverManager.State()
    @Published private(set) var nativeTouchActive = false
    @Published var lastError: String?

    private let defaults = UserDefaults.standard
    private let permissions = PermissionManager()
    private let hid = HIDController()
    private let battery = BatteryMonitor()
    private let nativeDriver = NativeTouchDriverManager()
    private let nativePointerVisibility = PointerVisibilityController(
        scope: "native", enableBackgroundCursorChanges: true)
    private let poster = EventPoster()
    private let pointerButtonLatch = PointerButtonLatch()
    private lazy var pointerActivityMonitor = PointerActivityMonitor(buttonLatch: pointerButtonLatch)
    private lazy var hoverRepair = PointerHoverRepair(buttonLatch: pointerButtonLatch)
    private let mapper = DisplayMapper()
    private let touchClassifier = TouchInteractionClassifier()
    private let touchHint = TouchHintOverlay()
    private let virtual = VirtualInputController()
    private let autoKeyboard = AutoKeyboardCoordinator()
    /// True while the auto-show path is driving `virtualKeyboardVisible`, so the
    /// manual-override bookkeeping does not mistake it for a user action.
    private var isApplyingAutoKeyboard = false
    private var autoKeyboardHideSuppression = false
    private var autoKeyboardIgnoredExternalKeyboardIdentifiers: Set<String> = []
    private var touchEngine = TouchGestureEngine()
    private var nativeEdgeGesture = NativeTouchEdgeGestureTracker()
    private var nativeBottomTouch = NativeBottomTouchTracker()
    private var nativePinch = NativeTouchPinchTracker()
    private var touchScreenReportsActive = false
    /// The pointer must remain at the bottom edge until the reveal stroke has
    /// finished. The following touch cancels that edge session before it can
    /// make an auto-hidden Dock reopen after an outside tap.
    private var nativeDockRevealTouchActive = false
    private var nativeDockRevealAwaitingNextTouch = false
    private var trackpadEngine = TrackpadGestureEngine()
    private var waitingForRelativeMouseRelease = false
    /// Throttle for the multi-finger frame diagnostics below.
    private var lastMultiFingerLogAt: TimeInterval = 0
    /// 触控 dext 独占复合接口期间的触控板报文通道：dext 把 report 2/10 从系统
    /// 路径过滤掉并转发到共享环，本 App 通过它的用户客户端取回后走原有管线。
    private let padChannel = NativePadReportChannel()
    private var keyboardTranslator = TNTGoKeyboardTranslator()
    private var touchDragDecision: Bool?
    private var touchOffset = InputPoint.zero
    private var touchInProgress = false
    /// Whether the last native touchscreen report still had a finger down.
    /// Used to avoid clearing digitizer buttons during a live direct-touch drag.
    private var nativeTouchContactActive = false
    /// Remember the pointer owner for the whole contact, even if a panel hides
    /// before release. Compat touches beside a panel stay hidden after release.
    private var touchUsesNativePointerVisibility = false
    /// Tracks panel ownership and contacts waiting for their final lift.
    private var touchRouting = TouchRouting.State.idle
    private var penInProgress = false
    private var penSampleID: UInt64 = 0
    private var refreshTimer: Timer?

    var batteryPercentage: Int? { batteryStatus?.percentage }

    var batteryStateText: String {
        guard batteryConnected else { return "未连接" }
        guard let status = batteryStatus else { return "读取中…" }
        switch status.chargingState {
        case .charging: return "正在充电"
        case .discharging: return "正在放电"
        case .notCharging: return "未充电"
        }
    }

    var batterySymbolName: String {
        guard let status = batteryStatus else { return "battery.0" }
        if status.chargingState == .charging { return "battery.100.bolt" }
        switch status.percentage {
        case 0...25: return "battery.25"
        case 26...50: return "battery.50"
        case 51...75: return "battery.75"
        default: return "battery.100"
        }
    }

    var nativeTouchStatusText: String { nativeDriver.statusText }
    var nativeTouchDetailText: String { nativeDriver.detailText }
    var nativeTouchBusy: Bool { nativeDriver.isBusy }
    var nativeTouchNeedsApproval: Bool { nativeDriver.needsUserApproval }
    var nativeTouchCanRequest: Bool { nativeDriver.canManageDriver }
    var nativeTouchActionTitle: String { nativeDriver.actionTitle }

    func openNativeTouchApprovalSettings() {
        nativeDriver.openApprovalSettings()
    }

    init() {
        // A retired virtual device may still be the system default output from
        // an earlier installation; detach it before anything else touches
        // audio defaults.
        LegacyVirtualAudioRepair.restoreIfNeeded()
        let storedAutoKeyboard = defaults.object(forKey: "autoKeyboardEnabled") as? Bool ?? false
        let storedAutoHide = defaults.bool(forKey: "autoKeyboardHideOnFocusLoss")
        let storedIgnoreKeyboards = defaults.bool(forKey: "autoKeyboardIgnoresExternalKeyboards")
        let storedIgnoredKeyboardObjects = defaults.object(
            forKey: "autoKeyboardIgnoredExternalKeyboardIdentifiers"
        )
        let storedIgnoredKeyboardIdentifiers = Set(
            defaults.stringArray(forKey: "autoKeyboardIgnoredExternalKeyboardIdentifiers") ?? []
        )
        autoKeyboardEnabled = storedAutoKeyboard
        autoKeyboardHideOnFocusLoss = storedAutoHide
        autoKeyboardIgnoresExternalKeyboards = storedIgnoreKeyboards
        if storedIgnoreKeyboards, storedIgnoredKeyboardObjects == nil {
            // Migrate the old all-or-nothing switch to the new per-device
            // model by selecting the keyboards connected at upgrade time.
            let connectedIdentifiers = Set(
                ExternalKeyboardPresence.externalDevices(ExternalKeyboardMonitor.devices())
                    .map(\.persistentIdentifier)
            )
            autoKeyboardIgnoredExternalKeyboardIdentifiers = connectedIdentifiers
            defaults.set(Array(connectedIdentifiers).sorted(), forKey: "autoKeyboardIgnoredExternalKeyboardIdentifiers")
        } else {
            autoKeyboardIgnoredExternalKeyboardIdentifiers = storedIgnoredKeyboardIdentifiers
        }
        touchEnabled = defaults.object(forKey: "touchEnabled") as? Bool ?? true
        penEnabled = defaults.object(forKey: "penEnabled") as? Bool ?? true
        pencilBarrelClickAction = Self.pencilAction(forKey: "pencilBarrelClickAction", defaults: defaults)
        pencilBarrelDoubleClickAction = Self.pencilAction(forKey: "pencilBarrelDoubleClickAction", defaults: defaults)
        pencilTopClickAction = Self.pencilAction(forKey: "pencilTopClickAction", defaults: defaults)
        pencilTopDoubleClickAction = Self.pencilAction(forKey: "pencilTopDoubleClickAction", defaults: defaults)
        pencilTopLongPressAction = Self.pencilAction(forKey: "pencilTopLongPressAction", defaults: defaults)
        trackpadEnabled = defaults.object(forKey: "trackpadEnabled") as? Bool ?? true
        keyboardShortcutsEnabled = defaults.object(forKey: "keyboardShortcutsEnabled") as? Bool ?? true
        keyboardDictationHoldToTalk = defaults.bool(forKey: "keyboardDictationHoldToTalk")
        inputBindings = defaults.dictionary(forKey: "inputBindings") as? [String: String] ?? [:]
        screenshotMode = defaults.string(forKey: "screenshotMode")
            .flatMap(ScreenshotMode.init(rawValue:)) ?? .selection
        tapToClick = defaults.object(forKey: "tapToClick") as? Bool ?? true
        // S2 features stay off until the pad's real geometry is measured (S0).
        trackpadRotationEnabled = defaults.bool(forKey: "trackpadRotationEnabled")
        trackpadAxisLockEnabled = defaults.bool(forKey: "trackpadAxisLockEnabled")
        // MacBook 对齐的手势开关默认值跟随 `macBookReference` 预设。
        trackpadThreeFingerDrag = defaults.bool(forKey: "trackpadThreeFingerDrag")
        trackpadTwoFingerSpaceSwitch = defaults.object(forKey: "trackpadTwoFingerSpaceSwitch") as? Bool ?? true
        trackpadEdgeSwipe = defaults.object(forKey: "trackpadEdgeSwipe") as? Bool ?? true
        // 智能缩放的合成字段尚未验证，验证通过前默认关。
        trackpadSmartZoom = defaults.bool(forKey: "trackpadSmartZoom")
        threeFingerTapAction = defaults.string(forKey: "threeFingerTapAction") ?? "none"
        fourFingerTapAction = defaults.string(forKey: "fourFingerTapAction") ?? "none"
        gesturesEnabled = defaults.object(forKey: "gesturesEnabled") as? Bool ?? true
        nativeTouchZoomEnabled = defaults.bool(forKey: "nativeTouchZoomEnabled")
        nativeTouchSystemPinchEnabled = defaults.object(forKey: "nativeTouchSystemPinchEnabled") as? Bool ?? true
        pointerSpeed = defaults.object(forKey: "pointerSpeed") as? Double ?? 1.0
        virtualTrackpadSpeed = defaults.object(forKey: "virtualTrackpadSpeed") as? Double ?? 1.0
        scrollSpeed = defaults.object(forKey: "scrollSpeed") as? Double ?? 1.0
        reverseScroll = defaults.bool(forKey: "reverseScroll")
        touchReverseScroll = defaults.bool(forKey: "touchReverseScroll")
        selectedDisplayID = CGDirectDisplayID(defaults.integer(forKey: "selectedDisplayID"))
        touchDragMode = defaults.integer(forKey: "touchDragMode")
        touchHintEnabled = defaults.object(forKey: "touchHintEnabled") as? Bool ?? false
        // The panels are driven by the touchscreen only, so they stay hidden
        // while touch processing is disabled.
        let touchOn = defaults.object(forKey: "touchEnabled") as? Bool ?? true
        virtualTrackpadVisible = touchOn && defaults.bool(forKey: "virtualTrackpadVisible")
        virtualKeyboardVisible = touchOn && defaults.bool(forKey: "virtualKeyboardVisible")
        loginItemEnabled = SMAppService.mainApp.status == .enabled

        mapper.selectedDisplayID = selectedDisplayID
        poster.pointerSpeed = pointerSpeed
        poster.virtualTrackpadSpeed = virtualTrackpadSpeed
        poster.scrollSpeed = scrollSpeed
        poster.reverseScroll = reverseScroll
        poster.touchReverseScroll = touchReverseScroll
        poster.tapToClick = tapToClick
        poster.gesturesEnabled = gesturesEnabled
        applyTwoFingerOptions()
        applyTrackpadMapping()
        poster.keyboardDictationHoldToTalk = keyboardDictationHoldToTalk
        poster.inputBindings = inputBindings
        poster.screenshotMode = screenshotMode
        hid.touchScreenExclusive = TouchRouting.shouldSeizeTouchScreen(
            virtualPanelVisible: virtualTrackpadVisible || virtualKeyboardVisible,
            nativeTouchActive: nativeTouchActive
        )
        poster.displayBounds = { [weak self] in self?.mapper.unitedBounds ?? .null }
        virtual.onPointerAction = { [weak self] action in
            self?.poster.postVirtualPointer(action)
        }
        virtual.onPanelHitAreasChanged = { [weak self] in self?.updateNativePanelRouting() }
        virtual.onKeyStroke = { [weak self] stroke in self?.poster.postVirtualKey(stroke) }
        virtual.onKeyboardHideRequest = { [weak self] in self?.virtualKeyboardVisible = false }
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
        autoKeyboard.ignoredExternalKeyboardIdentifiers = autoKeyboardIgnoredExternalKeyboardIdentifiers
        pencil.onButtonGesture = { [weak self] gesture in
            self?.handlePencilButtonGesture(gesture)
        }

        hid.onReport = { [weak self] kind, reportID, report, length in
            self?.handleReport(kind: kind, reportID: reportID, report: report, length: length)
        }
        hid.onKeyboardReport = { [weak self] reportID, report, length in
            self?.handleKeyboardReport(reportID: reportID, report: report, length: length)
        }
        hid.onKeyboardReset = { [weak self] in self?.resetKeyboard() }
        hid.onChange = { [weak self] in self?.refreshDeviceState() }
        hid.onError = { [weak self] error in
            guard let self else { return }
            // dext 独占复合接口时 HIDController 的触控板打开必然失败，报文已由
            // padChannel 供给，这个错误对用户没有意义，不再置顶显示。
            if !(self.padChannel.isConnected && error.contains("触控板")) {
                self.lastError = error
            }
        }
        padChannel.onReports = { [weak self] reports in
            DispatchQueue.main.async {
                self?.consumeNativePadReports(reports)
            }
        }
        padChannel.onStateChange = { [weak self] connected in
            DispatchQueue.main.async {
                guard let self, connected, self.lastError?.contains("触控板") == true else { return }
                self.lastError = nil
            }
        }
        padChannel.start()
        nativeTouchState = nativeDriver.state
        nativeTouchActive = nativeDriver.isActive
        updateTouchScreenCapture()
        nativeDriver.onChange = { [weak self] state in
            guard let self else { return }
            let runtimeChanged = self.nativeTouchState.runtime != state.runtime
            self.nativeTouchState = state
            guard runtimeChanged else { return }
            self.nativeTouchActive = self.nativeDriver.isActive
            self.updateTouchScreenCapture()
            self.resetTouch()
            self.refreshDeviceState()
            self.updateHoverRepair()
        }
        pointerActivityMonitor.onPointerActivity = { [weak self] kind in
            self?.handleExternalPointerActivity(kind: kind)
        }
        pointerActivityMonitor.onHIDButtonChange = { [weak self] button, down in
            self?.hoverRepair.physicalButtonChanged(button: button, down: down)
        }
        battery.onUpdate = { [weak self] status, connected in
            Task { @MainActor in
                self?.batteryStatus = status
                self?.batteryConnected = connected
            }
        }

        refresh()
        hid.start()
        pointerActivityMonitor.start()
        updateHoverRepair()
        battery.start()
        if touchEnabled { virtual.restoreVisibility() }
        autoKeyboard.applyStoredSettings(touchEnabled: touchEnabled)
        if PencilBluetoothModel.hasRememberedPeripheral { pencil.start() }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func shutdown() {
        refreshTimer?.invalidate()
        // Restore the physical speaker as the default output before quitting;
        // leaving the system pointed at a virtual device with no consumer would
        // silence all audio.
        virtualAudio.shutdown()
        autoKeyboard.stop()
        resetKeyboard()
        padChannel.stop()
        hid.stop()
        pointerActivityMonitor.stop()
        hoverRepair.stop()
        battery.stop()
        pencil.stop()
        media.shutdown()
        virtual.hideAll()
        resetTouch()
        resetTrackpad()
    }

    func refresh() {
        let previousDisplay = mapper.targetDisplay
        mapper.refresh()
        if mapper.targetDisplay != previousDisplay {
            resetNativePinch(suppressUntilRelease: nativeTouchContactActive)
        }
        virtualAudio.refresh()
        refreshExternalKeyboards()
        if autoKeyboardEnabled { autoKeyboard.refreshStatus() }
        // Only publish what actually changed: the 2 s poll runs even when the
        // machine is idle, and unconditional writes to @Published properties
        // re-render the settings window on every tick.
        if displays != mapper.displays { displays = mapper.displays }
        let wasEventPostingGranted = eventPostingGranted
        let nextInputMonitoring = permissions.inputMonitoringGranted
        let nextEventPosting = permissions.eventPostingGranted
        if nextInputMonitoring != inputMonitoringGranted { inputMonitoringGranted = nextInputMonitoring }
        if nextEventPosting != eventPostingGranted { eventPostingGranted = nextEventPosting }
        if wasEventPostingGranted != eventPostingGranted {
            resetKeyboard()
            resetNativePinch(suppressUntilRelease: nativeTouchContactActive)
        }
        hid.keyboardEventPostingGranted = eventPostingGranted && keyboardShortcutsEnabled
        if inputMonitoringGranted { pointerActivityMonitor.start() }
        updateHoverRepair()
        let nextLoginItem = SMAppService.mainApp.status == .enabled
        if nextLoginItem != loginItemEnabled { loginItemEnabled = nextLoginItem }
        nativeDriver.refresh()
        media.refresh()
        virtual.clampToVisibleBounds()
        refreshDeviceState()
    }

    func isExternalKeyboardIgnored(_ device: KeyboardDeviceInfo) -> Bool {
        autoKeyboardIgnoredExternalKeyboardIdentifiers.contains(device.persistentIdentifier)
    }

    func setExternalKeyboard(_ device: KeyboardDeviceInfo, ignored: Bool) {
        var identifiers = autoKeyboardIgnoredExternalKeyboardIdentifiers
        if ignored {
            identifiers.insert(device.persistentIdentifier)
        } else {
            identifiers.remove(device.persistentIdentifier)
        }
        guard identifiers != autoKeyboardIgnoredExternalKeyboardIdentifiers else { return }
        autoKeyboardIgnoredExternalKeyboardIdentifiers = identifiers
        defaults.set(Array(identifiers).sorted(), forKey: "autoKeyboardIgnoredExternalKeyboardIdentifiers")
        autoKeyboard.ignoredExternalKeyboardIdentifiers = identifiers
    }

    private func refreshExternalKeyboards() {
        let next = ExternalKeyboardPresence.externalDevices(ExternalKeyboardMonitor.devices())
        if next != externalKeyboards { externalKeyboards = next }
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

    /// Keeps the engine's two-finger options and the poster's posting switches
    /// in step. Every S2 feature defaults to off.
    private func applyTwoFingerOptions() {
        let options = TrackpadTwoFingerOptions(
            rotationEnabled: trackpadRotationEnabled,
            axisLockEnabled: trackpadAxisLockEnabled
        )
        // Turning the switches off mid-rotation returns the `ended` phase so the
        // target app is told the rotation stopped instead of staying stuck.
        let actions = trackpadEngine.updateTwoFingerOptions(options)
        if trackpadDebugMode == .off {
            for action in actions { poster.post(action) }
        }
        poster.rotationEnabled = trackpadRotationEnabled
    }

    /// The mapping the engine actually runs: `macBookReference`（MacBook 对齐
    /// 基线）加上设置页的用户覆盖。互斥由 `withEnabled` 自动处理——开启三指
    /// 拖移会关掉三指轻扫族，与 macOS 的做法一致。
    private func currentTrackpadMapping() -> TrackpadGestureMapping {
        var mapping = TrackpadGestureMapping.macBookReference
        for option in TrackpadBindingOption.options {
            guard let value = inputBindings[option.gesture.rawValue], let command = InputCommand(rawValue: value) else { continue }
            mapping = mapping.withBinding(command.binding, for: option.gesture)
                .withEnabled(command != .none, for: option.gesture)
        }
        mapping = mapping.withEnabled(trackpadThreeFingerDrag, for: .threeFingerDrag)
        mapping = mapping.withEnabled(trackpadTwoFingerSpaceSwitch, for: .twoFingerHorizontalSwipe)
        mapping = mapping.withEnabled(trackpadEdgeSwipe, for: .twoFingerRightEdgeSwipe)
        mapping = mapping.withEnabled(trackpadSmartZoom, for: .smartZoom)
        for (gesture, value) in [(TrackpadGesture.threeFingerTap, threeFingerTapAction),
                                 (.fourFingerTap, fourFingerTapAction)] {
            if let command = InputCommand(rawValue: value), command != .none {
                mapping = mapping.withBinding(command.binding, for: gesture).withEnabled(true, for: gesture)
            }
        }
        return mapping
    }

    /// Pushes the composed mapping and the matching posting gates into the
    /// engine and poster. Called from init and from every gesture setting's
    /// `didSet`, so a toggle takes effect without restarting.
    private func applyTrackpadMapping() {
        trackpadEngine.updateMapping(currentTrackpadMapping())
        poster.smartZoomEnabled = trackpadSmartZoom
        // 网页翻页走同一个双指横滑识别器，验证通过前保持关（无设置入口，
        // 见探针 `--gesture-fields` 的验证流程）。
        poster.syntheticSwipeEnabled = false
    }

    func resetGestures() {
        resetTouch()
        resetTrackpad()
        resetKeyboard()
    }

    func setTrackpadDebugging(_ enabled: Bool) {
        guard enabled != trackpadDebugging else { return }
        if enabled {
            guard trackpadEnabled else { return }
            let endings = trackpadDebugMode == .off ? trackpadEngine.endActiveGestures() : []
            if !trackpadEngine.hasActiveInput { trackpadEngine.reset() }
            waitingForRelativeMouseRelease = waitingForRelativeMouseRelease || poster.hasRelativeMouseButtonDown
            poster.stopTrackpadOutput(ending: endings)
            trackpadDebugMode = .debugging
        } else if trackpadEngine.hasActiveInput {
            // A gesture started in the demo must finish there, including its release.
            trackpadDebugMode = .waitingForRelease
        } else {
            resumeTrackpadOutput()
        }
    }

    private func resumeTrackpadOutput() {
        trackpadEngine.reset()
        trackpadDebugMode = .off
    }

    func toggleNativeTouchDriver() {
        setNativeTouchEnabled(!nativeDriver.hasLoadedDriver)
    }

    func setNativeTouchEnabled(_ enabled: Bool) {
        nativeDriver.setEnabled(enabled)
    }

    private func refreshDeviceState() {
        let wasTouchActive = touchActive
        let wasTrackpadConnected = trackpadConnected
        let wasTrackpadActive = trackpadActive
        let hadTouchScreenReports = touchScreenReportsActive
        touchScreenReportsActive = hid.isActive(.touchScreen)
        let nextTouchConnected = nativeTouchActive || hid.isConnected(.touchScreen)
        let nextTouchActive = nativeTouchActive || touchScreenReportsActive
        let nextTrackpadConnected = hid.isConnected(.touchpad)
        let nextTrackpadActive = hid.isActive(.touchpad)
        let nextKeyboardExclusive = hid.keyboardShortcutsActive
        let nextKeyboardActive = nextKeyboardExclusive
            || (nextTrackpadActive && keyboardShortcutsEnabled && eventPostingGranted)
        // Value changes only: this runs on the 2 s poll and each untouched
        // @Published write would invalidate the whole window.
        if nextTouchConnected != touchConnected { touchConnected = nextTouchConnected }
        if nextTouchActive != touchActive { touchActive = nextTouchActive }
        if nextTrackpadConnected != trackpadConnected { trackpadConnected = nextTrackpadConnected }
        if nextTrackpadActive != trackpadActive { trackpadActive = nextTrackpadActive }
        if nextKeyboardExclusive != keyboardShortcutsExclusive { keyboardShortcutsExclusive = nextKeyboardExclusive }
        if nextKeyboardActive != keyboardShortcutsActive { keyboardShortcutsActive = nextKeyboardActive }
        if (wasTouchActive && !touchActive) || (hadTouchScreenReports && !touchScreenReportsActive) {
            resetTouch()
        }
        if wasTrackpadActive && !trackpadActive {
            resetTrackpad()
        } else if wasTrackpadConnected && !trackpadConnected {
            if trackpadDebugMode != .off { resumeTrackpadOutput() }
            waitingForRelativeMouseRelease = false
            trackpadContactPreview.reset()
        }
        if touchActive && trackpadActive { lastError = nil }
        updateNativePanelRouting()
        updateHoverRepair()
    }

    /// Native direct touch owns the pointer path through the DriverKit
    /// extension. Keeping the compatibility hover-repair tap alive in that
    /// mode leaves an unnecessary active filter in WindowServer and can interfere
    /// with AppKit's title-bar tracking in third-party apps. Use the repair filter
    /// only when the native driver is not active and event posting is permitted.
    private func updateHoverRepair() {
        if nativeDriver.hasLoadedDriver || !eventPostingGranted {
            hoverRepair.stop()
        } else {
            hoverRepair.start()
        }
    }

    /// The hint marks the physical finger, so it tracks the raw mapped points —
    /// not the touch-resolution offset the compat pipeline adds to land clicks
    /// exactly on target. Only the two direct-touch pipelines show it: panel
    /// contacts have their own feedback, and a suppressed touch drives nothing,
    /// so any other decision hides the hint instead of stranding it on screen.
    private func updateTouchHint(decision: TouchRouting.Decision, contacts: [TouchRouting.Contact]) {
        guard touchHintEnabled else { return }
        switch decision {
        case .native, .pipeline:
            touchHint.update(contacts: contacts.map { (id: $0.id, point: $0.point.cgPoint) })
        case .ignored, .panelBegin, .panelContinue, .panelRelease, .panelDrain, .suppressed, .suppressedRelease:
            touchHint.hideAll()
        }
    }

    private func resetTouch() {
        let panelOwnsContacts = touchRouting.owner.id != nil || touchRouting.panelAwaitingRelease
        if let id = touchRouting.owner.id { virtual.endTouch(id: id) }
        touchRouting = TouchRouting.State(panelAwaitingRelease: panelOwnsContacts && hid.isActive(.touchScreen))
        nativePointerVisibility.restore()
        nativeEdgeGesture.reset()
        nativeBottomTouch.reset()
        resetNativePinch()
        nativeDockRevealTouchActive = false
        nativeDockRevealAwaitingNextTouch = false
        if !hid.isActive(.touchScreen) { nativeTouchContactActive = false }
        touchEngine.reset()
        touchDragDecision = nil
        touchOffset = .zero
        touchInProgress = false
        touchUsesNativePointerVisibility = false
        penInProgress = false
        penStatus.reset()
        touchHint.hideAll()
        poster.releaseAll()
    }

    private func resetNativePinch(suppressUntilRelease: Bool = false) {
        if let end = nativePinch.reset(suppressUntilRelease: suppressUntilRelease) {
            poster.postNativeTouchGesture(end)
        }
    }

    private func updateTouchScreenCapture() {
        hid.touchScreenExclusive = TouchRouting.shouldSeizeTouchScreen(
            virtualPanelVisible: virtualTrackpadVisible || virtualKeyboardVisible,
            nativeTouchActive: nativeTouchActive
        )
        updateNativePanelRouting()
    }

    private func updateNativePanelRouting() {
        guard nativeTouchActive, touchEnabled, eventPostingGranted, hid.isActive(.touchScreen) else {
            nativeDriver.closePanelRouting()
            return
        }
        nativeDriver.updatePanelRouting(panels: virtual.panelFrames, display: mapper.targetDisplay)
    }

    private func handleKeyboardReport(reportID: UInt32, report: UnsafePointer<UInt8>, length: Int) {
        guard keyboardShortcutsEnabled, eventPostingGranted || keyboardShortcutsExclusive else { return }
        var bytes = Array(UnsafeBufferPointer(start: report, count: length))
        let id = UInt8(truncatingIfNeeded: reportID)
        let payloadLength = id == UInt8(TNTGoKeyboardTranslator.bootReportID) ? 8 : 2
        if bytes.count == payloadLength || (id != 0 && bytes.first != id) {
            bytes.insert(id, at: 0)
        }

        switch reportID {
        case TNTGoKeyboardTranslator.bootReportID:
            guard bytes.count >= 9 else { return }
            let events = keyboardTranslator.process(
                modifiers: bytes[1],
                keys: Array(bytes[3...8])
            )
            postKeyboardEventsForCurrentMode(events, isConsumerControl: false)
        case TNTGoKeyboardTranslator.consumerReportID:
            guard bytes.count >= 3 else { return }
            let usage = UInt16(bytes[1]) | (UInt16(bytes[2]) << 8)
            guard usage != 0 else { return }
            postKeyboardEventsForCurrentMode(keyboardTranslator.processConsumerUsage(usage), isConsumerControl: true)
        default:
            return
        }
    }

    private func postKeyboardEventsForCurrentMode(_ events: [TNTGoKeyboardOutput], isConsumerControl: Bool) {
        poster.postKeyboardEvents(
            events,
            forwardingKeys: keyboardShortcutsExclusive,
            // Native Consumer Control actions must not be emitted twice in
            // compatibility mode, where macOS also handles the original report.
            includeNativeMedia: keyboardShortcutsExclusive || !isConsumerControl
        )
    }

    private func resetKeyboard() {
        poster.postKeyboardEvents(
            keyboardTranslator.reset(),
            forwardingKeys: keyboardShortcutsExclusive
        )
    }

    /// dext 用户客户端转发来的触控板/相对鼠标原始报文，走与 HIDController 完全
    /// 相同的处理管线。
    private func consumeNativePadReports(_ reports: [(UInt32, [UInt8])]) {
        for (reportID, bytes) in reports {
            bytes.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                handleReport(kind: .touchpad, reportID: reportID, report: base, length: bytes.count)
            }
        }
    }

    private func logMultiFingerTickIfDue(_ tick: TrackpadTick) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastMultiFingerLogAt >= 0.5 else { return }
        lastMultiFingerLogAt = now
        NSLog("TNT go multi-finger \(TrackpadProbeLog.tickLine(index: tick.index, tick: tick))")
    }

    private func resetTrackpad() {
        let actions = trackpadEngine.reset()
        if trackpadDebugMode == .off {
            for action in actions { poster.post(action) }
        } else {
            trackpadDebugMode = .off
        }
        waitingForRelativeMouseRelease = false
        trackpadContactPreview.reset()
        poster.releaseAll()
    }

    private func handleExternalPointerActivity(kind: PointerActivityKind) {
        if nativeTouchActive {
            // The dext bypasses the app's mouse-event bookkeeping. If its last
            // contact ended without a matching WindowServer button-up, using a
            // real mouse/trackpad is a safe point to clear that stranded bit.
            if !nativeTouchContactActive {
                poster.recoverStrandedDigitizerButtons()
            }
            if kind == .movement {
                nativePointerVisibility.pointerDeviceUsed()
            }
            return
        }
        if touchInProgress {
            // Do not let the old touch session emit a delayed tap or drag-ended
            // event at its stale absolute coordinates after the mouse takes over.
            touchRouting.suppressedUntilRelease = true
            touchEngine.reset()
            touchDragDecision = nil
            touchOffset = .zero
            touchInProgress = false
        }
        if penInProgress {
            penInProgress = false
            penStatus.endContact()
            let cursor = CGEvent(source: nil)?.location ?? .zero
            poster.penEnded(at: InputPoint(x: Double(cursor.x), y: Double(cursor.y)))
        }
        if penStatus.barrelClickSent {
            penStatus.barrelClickSent = false
            penStatus.endContact()
            poster.touchEnded()
        }
        poster.externalPointerActivity()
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
            if kind == .touchScreen, id == PenReport.reportID,
               let pen = PenReport(bytes: base, count: buffer.count) {
                handlePenReport(pen)
                return
            }
            switch kind {
            case .touchScreen:
                guard let touch = TouchScreenReport(bytes: base, count: buffer.count) else { return }
                let activeContacts = touch.contacts.filter(\.isActive)
                let hasActiveContacts = !activeContacts.isEmpty
                let nativeTouchInProgress = nativeTouchActive && nativeTouchContactActive
                nativeTouchContactActive = hasActiveContacts
                if hasActiveContacts, nativeDockRevealAwaitingNextTouch {
                    poster.cancelDockReveal()
                    nativeDockRevealAwaitingNextTouch = false
                }
                if !hasActiveContacts, nativeDockRevealTouchActive {
                    nativeDockRevealTouchActive = false
                    nativeDockRevealAwaitingNextTouch = true
                }
                // Routing is decided from pure logic in `TNTCore.TouchRouting`: the
                // panel hit test, the native driver branch and the compat
                // suppression flag all compete for this report, and the order
                // between them is the thing that matters. Two rules come out of
                // it that a reader would not guess from the code below:
                //
                // 1. A contact that lands on a visible panel owns the whole
                //    stream, and the owning frame must run **no** native side
                //    effect at all. The auto-shown keyboard's bottom row sits in
                //    the Dock reveal band on the device's own 1080×720 screen,
                //    so feeding that contact to the native edge tracker drags the
                //    Dock out instead of moving the panel.
                // 2. `touchEnabled` is checked before the native branch: turning
                //    the touchscreen feature off must silence revealDock even
                //    while a native driver is still active.
                let rawContacts = activeContacts.compactMap { contact -> TouchRouting.Contact? in
                    guard let point = mapper.point(for: contact) else { return nil }
                    return TouchRouting.Contact(id: contact.id, point: point)
                }
                let routed = TouchRouting.decide(
                    contacts: rawContacts,
                    panels: virtual.panelFrames,
                    touchEnabled: touchEnabled,
                    nativeTouchActive: nativeTouchActive,
                    pipelineInProgress: touchInProgress || nativeTouchInProgress,
                    state: touchRouting
                )
                touchRouting = routed.state
                updateTouchHint(decision: routed.decision, contacts: rawContacts)

                switch routed.decision {
                case .ignored:
                    return
                case .native:
                    let bottomSamples = activeContacts.compactMap { contact -> NativeBottomTouchTracker.Sample? in
                        guard let point = mapper.point(for: contact) else { return nil }
                        return NativeBottomTouchTracker.Sample(contact: contact, point: point)
                    }
                    if let tap = nativeBottomTouch.process(samples: bottomSamples) {
                        poster.post(.tap(tap, clickCount: 1))
                    }
                    if nativeEdgeGesture.process(contacts: activeContacts) {
                        NSLog("TNT go native bottom-edge swipe recognized")
                        nativeDockRevealTouchActive = true
                        nativeDockRevealAwaitingNextTouch = false
                        poster.revealDock(in: mapper.targetDisplay?.bounds ?? CGDisplayBounds(CGMainDisplayID()))
                    }
                    if !activeContacts.isEmpty {
                        nativePointerVisibility.touchBeganOrContinued(pointerDeviceCanOverride: false)
                    } else {
                        nativePointerVisibility.touchEnded(restorePointer: false)
                        // Native direct touch is delivered by the dext rather
                        // than EventPoster, so WindowServer owns the button
                        // transition. Clear a dropped release as soon as the
                        // final contact disappears instead of waiting for app
                        // teardown; otherwise physical-mouse window drags stay
                        // blocked for the rest of the session.
                        poster.recoverStrandedDigitizerButtons()
                    }
                    if rawContacts.count != activeContacts.count || nativeBottomTouch.isReserved {
                        resetNativePinch(suppressUntilRelease: hasActiveContacts)
                    } else if gesturesEnabled, eventPostingGranted {
                        for action in nativePinch.process(
                            contacts: rawContacts,
                            timestamp: ProcessInfo.processInfo.systemUptime,
                            zoomEnabled: nativeTouchZoomEnabled,
                            systemPinchEnabled: nativeTouchSystemPinchEnabled
                        ) {
                            poster.postNativeTouchGesture(action)
                        }
                    } else if !hasActiveContacts {
                        resetNativePinch()
                    }
                    return
                case .panelContinue(let id):
                    if rawContacts.count > 1 {
                        virtual.secondaryTouch()
                    } else {
                        virtual.secondaryTouchEnded()
                    }
                    guard let contact = rawContacts.first(where: { $0.id == id }) else { return }
                    virtual.continueTouch(id: id, at: contact.point)
                    return
                case .panelBegin(let id, let panel):
                    if nativeTouchActive {
                        resetNativePinch(suppressUntilRelease: true)
                        nativeBottomTouch.reset()
                        nativeEdgeGesture.reset()
                    }
                    poster.releaseInputs()
                    if panel == .trackpad {
                        nativePointerVisibility.touchEnded()
                        poster.touchEnded()
                    }
                    touchEngine.reset()
                    touchDragDecision = nil
                    touchOffset = .zero
                    touchInProgress = false
                    touchUsesNativePointerVisibility = false
                    virtual.beginTouch(id: id, panel: panel, at: rawContacts.first(where: { $0.id == id })?.point ?? .zero)
                    if panel == .trackpad, rawContacts.count > 1 { virtual.secondaryTouch() }
                    return
                case .panelRelease(let id):
                    if nativeTouchActive, !hasActiveContacts { resetNativePinch() }
                    virtual.endTouch(id: id)
                    return
                case .panelDrain:
                    if nativeTouchActive, !hasActiveContacts { resetNativePinch() }
                    return
                case .suppressed:
                    return
                case .suppressedRelease:
                    if touchUsesNativePointerVisibility || nativeTouchActive || !virtual.panelFrames.isEmpty {
                        nativePointerVisibility.touchEnded(restorePointer: false)
                    } else {
                        poster.touchEnded()
                    }
                    touchUsesNativePointerVisibility = false
                    return
                case .pipeline:
                    break
                }

                let keepTouchPointerHidden = touchUsesNativePointerVisibility || (!nativeTouchActive && !virtual.panelFrames.isEmpty)
                if rawContacts.isEmpty {
                    // A visible floating panel makes every outside contact a
                    // direct touch in both native and compat display modes.
                    // Keep its pointer hidden after release; only a real
                    // pointer device should make the cursor visible again.
                    if touchUsesNativePointerVisibility {
                        nativePointerVisibility.touchEnded(restorePointer: false)
                    } else {
                        // Ordinary compat touch retains its existing behavior.
                        poster.touchEnded()
                    }
                    touchUsesNativePointerVisibility = false
                    touchDragDecision = nil
                    touchOffset = .zero
                    touchInProgress = false
                } else {
                    if !touchInProgress {
                        touchUsesNativePointerVisibility = !nativeTouchActive && !virtual.panelFrames.isEmpty
                    }
                    if touchUsesNativePointerVisibility {
                        nativePointerVisibility.touchBeganOrContinued(pointerDeviceCanOverride: false)
                    } else {
                        poster.touchBeganOrContinued()
                    }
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
                if keepTouchPointerHidden {
                    // Mouse emulation (including the tap's delayed mouse-up)
                    // can undo the earlier hide. Reassert after posting and once
                    // more after that delayed event has reached WindowServer.
                    nativePointerVisibility.reassertHiddenForTouch()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                        self?.nativePointerVisibility.reassertHiddenForTouch()
                    }
                }

            case .touchpad:
                guard trackpadEnabled else { return }
                if id == TouchpadReport.reportID, let pad = TouchpadReport(bytes: base, count: buffer.count) {
                    let actions = trackpadEngine.process(report: pad, timestamp: ProcessInfo.processInfo.systemUptime)
                    if trackpadDebugMode == .off {
                        for action in actions {
                            if nativeTouchActive, case .relativeMove(let delta) = action, delta != .zero {
                                nativePointerVisibility.pointerDeviceUsed()
                            }
                            poster.post(action)
                        }
                    }
                    trackpadContactPreview.update(
                        positions: trackpadEngine.activeContactPositions,
                        recognizedGesture: trackpadEngine.recognizedGestureThisReport
                    )
                    // 多指帧诊断：识别器推理的正是这些帧，而触控 dext 接管复合
                    // 接口后探针打不开它，统一日志是观察真机每帧触点数的唯一
                    // 途径（0.5 s 节流）。
                    if let tick = trackpadEngine.lastClosedTickEvent, tick.peakContactCount >= 3 {
                        logMultiFingerTickIfDue(tick)
                    }
                    if trackpadDebugMode == .waitingForRelease, !trackpadEngine.hasActiveInput {
                        resumeTrackpadOutput()
                    }
                } else if id == RelativeMouseReport.reportID, let mouse = RelativeMouseReport(bytes: base, count: buffer.count) {
                    if trackpadDebugging || waitingForRelativeMouseRelease {
                        waitingForRelativeMouseRelease = mouse.buttons != 0
                        return
                    }
                    if nativeTouchActive && (mouse.deltaX != 0 || mouse.deltaY != 0) {
                        nativePointerVisibility.pointerDeviceUsed()
                    }
                    poster.post(mouse: mouse)
                }
            }
        }
    }

    private func handlePenReport(_ pen: PenReport) {
        // Native touch owns finger contacts, not the stylus HID report. Keep
        // decoding report 45 in native mode so pressure, hover and the drawing
        // board continue to work while DriverKit direct touch is active.
        guard penEnabled, let point = mapper.point(x: pen.x, y: pen.y) else { return }

        let wasInProgress = penInProgress
        let tiltX = pen.normalizedTiltX
        let tiltY = pen.normalizedTiltY

        if pen.isContact {
            if pen.barrelSwitch || penStatus.barrelClickSent {
                if penInProgress {
                    penInProgress = false
                    poster.penEnded(at: point)
                }
                if !penStatus.barrelClickSent {
                    penStatus.barrelClickSent = true
                    poster.touchBeganOrContinued()
                    poster.penBarrelClick(at: point)
                }
            } else if penInProgress {
                poster.penDragged(
                    at: point,
                    tabletX: Int(pen.x),
                    tabletY: Int(pen.y),
                    pressure: pen.normalizedPressure,
                    tiltX: tiltX,
                    tiltY: tiltY
                )
            } else {
                penInProgress = true
                poster.penBegan(
                    at: point,
                    tabletX: Int(pen.x),
                    tabletY: Int(pen.y),
                    pressure: pen.normalizedPressure,
                    tiltX: tiltX,
                    tiltY: tiltY
                )
            }
        } else {
            if penInProgress {
                penInProgress = false
                poster.penEnded(at: point)
            }
            if penStatus.barrelClickSent {
                penStatus.barrelClickSent = false
                poster.touchEnded()
            }
            if pen.inRange {
                poster.penHover(
                    at: point,
                    tabletX: Int(pen.x),
                    tabletY: Int(pen.y),
                    tiltX: tiltX,
                    tiltY: tiltY
                )
            }
        }

        penSampleID &+= 1
        let sample = PenInputSample(
            id: penSampleID,
            point: point,
            pressure: pen.pressure,
            x: pen.x,
            y: pen.y,
            phase: pen.isContact
                ? (penStatus.barrelClickSent ? .hover : .drawing)
                : (wasInProgress ? .ended : .hover)
        )
        penStatus.update(pen: pen, sample: sample)
    }

    private func handlePencilButtonGesture(_ event: PencilButtonGestureEvent) {
        guard penEnabled else { return }
        switch (event.button, event.gesture) {
        case (.barrel, .singleClick): poster.performPencilAction(pencilBarrelClickAction)
        case (.barrel, .doubleClick): poster.performPencilAction(pencilBarrelDoubleClickAction)
        case (.top, .singleClick): poster.performPencilAction(pencilTopClickAction)
        case (.top, .doubleClick): poster.performPencilAction(pencilTopDoubleClickAction)
        case (.top, .longPress): poster.performPencilAction(pencilTopLongPressAction)
        case (.barrel, .longPress):
            // The barrel button sends identical reports for short and long
            // presses, so this gesture is intentionally never synthesized.
            break
        }
    }

    private static func pencilAction(forKey key: String, defaults: UserDefaults) -> PencilButtonAction {
        defaults.string(forKey: key).flatMap(PencilButtonAction.init(rawValue:)) ?? .none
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
