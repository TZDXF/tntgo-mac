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
    /// User override for the "a physical keyboard is attached" check: a receiver
    /// whose keyboard is switched off is indistinguishable from one in use, so
    /// the user gets the last word. Persisted by the caller and applied
    /// immediately (the next probe re-reads it).
    var ignoresExternalKeyboards = false {
        didSet {
            guard ignoresExternalKeyboards != oldValue else { return }
            // Re-evaluate now, not on the next tick, so toggling the switch
            // visibly takes effect.
            lastExternalKeyboardCheck = .distantPast
            probeOnce()
        }
    }
    /// Persistent identifiers of the connected keyboards the user selected to
    /// ignore. This only takes effect while `ignoresExternalKeyboards` is on;
    /// otherwise every detected external keyboard continues to suppress the
    /// automatic keyboard.
    var ignoredExternalKeyboardIdentifiers: Set<String> = [] {
        didSet {
            guard ignoredExternalKeyboardIdentifiers != oldValue else { return }
            lastExternalKeyboardCheck = .distantPast
            probeOnce()
        }
    }

    /// Called when the keyboard must appear, with the frame to place it at.
    var onShow: (CGRect) -> Void = { _ in }
    /// Called when the keyboard must disappear.
    var onHide: () -> Void = {}
    /// Reports whether the panel is currently visible, so the trigger knows
    /// whether it owns the shown state.
    var isKeyboardVisible: () -> Bool = { false }
    /// Keyboard size to place. `displayBounds` identifies which display owns
    /// the focused field; `fallbackDisplay` is the touch target on which the
    /// panel itself must remain, even when the field is on another display.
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
    private var blockingKeyboards: [KeyboardDeviceInfo] = []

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

    /// Called when the user drags or resizes the keyboard panel. While a text
    /// field is focused this pins the panel where they put it: the next probe
    /// must not re-place it.
    func noteUserMovedKeyboard() {
        trigger.noteUserMovedKeyboard()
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
            setStatus(AutoKeyboardStatus.suppressedMessage(devices: blockingKeyboards))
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
        // The decision is taken before the trigger's bookkeeping settles, so
        // snapshot the two flags it just produced.
        let autoShown = trigger.autoShown
        let suppressed = trigger.isSuppressed
        let userPositioned = trigger.isUserPositioned

        let placement: AutoKeyboardPlacement?
        if decision == .show {
            let placementResult = AutoKeyboardPlacement.solve(
                fieldFrame: focus.fieldFrame,
                keyboardSize: keyboardSize(),
                // The panel is driven by the TNT go touchscreen, so it must not
                // follow a text field onto a different, non-touch display.
                displayBounds: fallbackDisplay()
            )
            onShow(placementResult.frame)
            placement = placementResult
        } else {
            placement = nil
            if decision == .hide { onHide() }
        }

        // The wording follows what actually happened: "already shown" is not
        // "hidden by hand".
        let reason = AutoKeyboardStatus.reason(
            decision: decision,
            focus: focus,
            autoShown: autoShown,
            isSuppressed: suppressed,
            isUserPositioned: userPositioned,
            placement: placement
        )
        setStatus(AutoKeyboardStatus.message(for: reason))
    }

    /// Cheap IORegistry scan, cached for a second: enumerating services on every
    /// tick would be wasteful and the device set rarely changes. Only the
    /// keyboards selected in Settings are ignored after the master switch is on.
    private func externalKeyboardAbsent() -> Bool {
        let now = Date()
        if now.timeIntervalSince(lastExternalKeyboardCheck) > 1 {
            lastExternalKeyboardCheck = now
            let ignored = ignoresExternalKeyboards
                ? ignoredExternalKeyboardIdentifiers
                : []
            blockingKeyboards = ExternalKeyboardMonitor.blockingDevices(ignoring: ignored)
        }
        return blockingKeyboards.isEmpty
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
