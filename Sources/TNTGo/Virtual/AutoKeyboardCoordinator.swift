import AppKit
import CoreGraphics
import Foundation
import TNTCore

/// Drives the "focused text field shows the virtual keyboard" behaviour.
///
/// Focus detection uses a light timer rather than an `AXObserver`. Reasons:
/// an observer must be created per application and be re-attached every time
/// the frontmost app changes (activation, launch, crash), which is a lot of
/// bookkeeping for a feature that only needs to react within a fraction of a
/// second. A timer that fires only while the feature is enabled costs one short
/// AX round trip per tick and is trivially cancellable. The AX work itself runs
/// on a background queue (see `FocusedTextInputProbe`), so the main thread only
/// receives the finished snapshot.
@MainActor
final class AutoKeyboardCoordinator {
    /// Probes are cheap but not free; half a second is fast enough to feel
    /// immediate and slow enough to leave the CPU alone.
    static let pollInterval: TimeInterval = 0.5

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            trigger.isEnabled = isEnabled
            if isEnabled { start() } else { stop() }
        }
    }
    var hidesOnFocusLoss = false {
        didSet { trigger.hidesOnFocusLoss = hidesOnFocusLoss }
    }

    /// Called when the keyboard must appear, with the frame to place it at.
    var onShow: (CGRect) -> Void = { _ in }
    /// Called when the keyboard must disappear.
    var onHide: () -> Void = {}
    /// Reports whether the panel is currently visible, so the trigger knows
    /// whether it owns the shown state.
    var isKeyboardVisible: () -> Bool = { false }
    /// Keyboard size to place, and the displays to place it among.
    var keyboardSize: () -> CGSize = { VirtualKeyboardLayout.defaultSize }
    var displayBounds: () -> [CGRect] = { [CGDisplayBounds(CGMainDisplayID())] }
    var fallbackDisplay: () -> CGRect = { CGDisplayBounds(CGMainDisplayID()) }
    /// Explanation for the settings pane: why nothing happens right now.
    var onStatusChange: (String?) -> Void = { _ in }

    private var trigger = AutoKeyboardTrigger()
    private let probe = FocusedTextInputProbe()
    private var timer: Timer?
    private var isProbeInFlight = false
    private var lastExternalKeyboardCheck: Date = .distantPast
    private var hasExternalKeyboard = false

    /// Result of the last probe, for settings diagnostics.
    private(set) var lastStatus: String?

    init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    deinit {
        timer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    func applyStoredSettings(touchEnabled: Bool) {
        // The panels need the touchscreen to be usable at all.
        guard touchEnabled, isEnabled else { return }
        start()
    }

    /// Called whenever the user toggles the keyboard by hand, so the auto logic
    /// stops fighting them.
    func noteManualKeyboardToggle(visible: Bool) {
        trigger.noteManualVisibility(visible)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        trigger.reset()
    }

    /// Periodic housekeeping: re-check the display layout, and (re)start the
    /// timer when the feature is on but could not start earlier because the
    /// accessibility permission had not been granted yet.
    func refreshStatus() {
        guard isEnabled else { return }
        if timer == nil, probe.isTrusted {
            start()
            return
        }
        probeOnce()
    }

    private func start() {
        guard timer == nil else { return }
        guard probe.isTrusted else {
            setStatus("自动弹出已开启，但应用没有辅助功能权限，功能不会生效。请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 TNT go。")
            return
        }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.probeOnce() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        probeOnce()
    }

    /// Runs one probe, at most one in flight at a time. A newer tick during a
    /// slow probe is skipped rather than queued, so a hung app cannot build a
    /// backlog of AX calls.
    private func probeOnce() {
        guard isEnabled, !isProbeInFlight else { return }
        guard probe.isTrusted else {
            setStatus("自动弹出已开启，但应用没有辅助功能权限，功能不会生效。请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 TNT go。")
            return
        }
        guard externalKeyboardAbsent() else {
            setStatus("检测到外接实体键盘，自动弹出不生效（内置键盘不计入，可在设置中忽略此检查）。")
            return
        }
        isProbeInFlight = true
        probe.probe(
            displays: displayBounds(),
            fallbackDisplay: fallbackDisplay()
        ) { [weak self] focus in
            guard let self else { return }
            self.isProbeInFlight = false
            self.handle(focus)
        }
    }

    private func handle(_ focus: AutoKeyboardFocus) {
        let decision = trigger.noteFocus(focus)
        switch decision {
        case .show:
            let placement = AutoKeyboardPlacement.solve(
                fieldFrame: focus.fieldFrame,
                keyboardSize: keyboardSize(),
                displayBounds: focus.displayBounds ?? fallbackDisplay()
            )
            onShow(placement.frame)
            setStatus(
                focus.fieldFrame == nil
                    ? "已聚焦文本输入框（未取到输入框位置），键盘放在屏幕底部。"
                    : "已聚焦文本输入框，键盘显示在输入框\(placement.side == .below ? "下方" : "上方")。"
            )
        case .hide:
            onHide()
            setStatus("焦点已移出文本输入框，虚拟键盘已隐藏。")
        case .none:
            if focus.isTextInput {
                setStatus("已聚焦文本输入框，但键盘被手动关闭，本次聚焦不再自动弹出。")
            } else if trigger.isSuppressed {
                setStatus("已聚焦文本输入框，但键盘被手动关闭，本次聚焦不再自动弹出。")
            } else {
                setStatus("当前聚焦的不是文本输入框。")
            }
        }
    }

    /// Cheap IORegistry scan, cached for a second: enumerating services on every
    /// tick would be wasteful and the device set rarely changes.
    private func externalKeyboardAbsent() -> Bool {
        let now = Date()
        if now.timeIntervalSince(lastExternalKeyboardCheck) > 1 {
            lastExternalKeyboardCheck = now
            hasExternalKeyboard = ExternalKeyboardMonitor.hasExternalKeyboard()
        }
        return !hasExternalKeyboard
    }

    private func setStatus(_ status: String?) {
        guard status != lastStatus else { return }
        lastStatus = status
        onStatusChange(status)
    }

    @objc private func applicationDidActivate(_ note: Notification) {
        // Switching apps changes focus immediately; probe once right away so the
        // keyboard does not wait up to a full poll interval.
        guard isEnabled else { return }
        probeOnce()
    }
}
