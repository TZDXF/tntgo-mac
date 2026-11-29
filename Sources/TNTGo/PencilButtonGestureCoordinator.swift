import Foundation
import TNTCore

/// Button-gesture state machine shared by both pencil transports (the BLE
/// `2288`/`2088` characteristics and the classic RFCOMM channel report the
/// same event shapes).
///
/// Owns the per-button press trackers, the single-click expiration timers,
/// the top button's long-press latch and the auxiliary double-click
/// de-duplication. The model subscribes via `onGesture` (after updating its
/// published event bookkeeping) and `onLog` (which must append in call order —
/// the log texts are interleaved with the diagnostics the user reads).
@MainActor
final class PencilButtonGestureCoordinator {
    var onGesture: ((PencilButtonGestureEvent) -> Void)?
    var onLog: ((String) -> Void)?

    private var trackers: [PencilPhysicalButton: PencilButtonGestureTracker] = [
        .barrel: PencilButtonGestureTracker(),
        .top: PencilButtonGestureTracker(),
    ]
    private var singleClickTimers: [PencilPhysicalButton: Timer] = [:]
    private var topButtonLongPressActive = false
    private var lastDoubleClick: (button: PencilPhysicalButton, timestamp: TimeInterval)?

    /// `2288` report channel: physical press/release from either transport.
    func handleButtonEvent(_ event: PencilButtonEvent) {
        switch event {
        case .release:
            return
        case .press(let button):
            if button == .top && topButtonLongPressActive {
                log("忽略顶端长按期间的重复 2288:03")
                return
            }
            let gestures = trackers[button]?.handlePress(
                at: ProcessInfo.processInfo.systemUptime
            ) ?? []
            log(button == .barrel ? "识别到笔身按钮" : "识别到顶端按钮")
            emit(gestures, button: button)
            scheduleSingleClickExpirationIfNeeded(for: button)
        }
    }

    /// `2088` auxiliary channel: click confirmations, synthesized double
    /// clicks and the top button's long-press lifecycle.
    func handleAuxiliaryEvent(_ event: PencilAuxiliaryButtonEvent) {
        switch event {
        case .clickConfirmed:
            log("顶端按钮单击确认")
        case .barrelDoubleClick:
            handleAuxiliaryDoubleClick(button: .barrel, code: 0x80)
        case .topDoubleClick:
            handleAuxiliaryDoubleClick(button: .top, code: 0x91)
        case .longPressBegan:
            beginTopButtonLongPress()
        case .longPressEnded:
            topButtonLongPressActive = false
            log("顶端按钮长按结束")
        case .other(let code):
            log("顶端按钮辅助事件：\(String(format: "%02X", code))")
        }
    }

    /// Clears every pending tap, timer and latch (on disconnect/shutdown).
    func reset() {
        for timer in singleClickTimers.values { timer.invalidate() }
        singleClickTimers.removeAll()
        trackers[.barrel]?.reset()
        trackers[.top]?.reset()
        topButtonLongPressActive = false
        lastDoubleClick = nil
    }

    private func scheduleSingleClickExpirationIfNeeded(for button: PencilPhysicalButton) {
        singleClickTimers[button]?.invalidate()
        singleClickTimers.removeValue(forKey: button)
        guard let tracker = trackers[button], tracker.hasPendingSingleClick else { return }
        let timer = Timer(timeInterval: tracker.doubleClickInterval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.singleClickTimers.removeValue(forKey: button)
                let gestures = self.trackers[button]?.expirePendingSingleClick(
                    at: ProcessInfo.processInfo.systemUptime
                ) ?? []
                self.emit(gestures, button: button)
            }
        }
        singleClickTimers[button] = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func beginTopButtonLongPress() {
        guard !topButtonLongPressActive else { return }
        topButtonLongPressActive = true
        singleClickTimers[.top]?.invalidate()
        singleClickTimers.removeValue(forKey: .top)
        trackers[.top]?.reset()
        log("识别到顶端按钮长按")
        emit([.longPress], button: .top)
    }

    private func handleAuxiliaryDoubleClick(button: PencilPhysicalButton, code: UInt8) {
        let now = ProcessInfo.processInfo.systemUptime
        if let lastDoubleClick, now - lastDoubleClick.timestamp < 0.75 {
            log("确认 \(lastDoubleClick.button.rawValue) 双击（2088:\(String(format: "%02X", code))）")
            return
        }
        singleClickTimers[button]?.invalidate()
        singleClickTimers.removeValue(forKey: button)
        trackers[button]?.reset()
        log("识别到 \(button.rawValue) 双击（2088:\(String(format: "%02X", code))）")
        emit([.doubleClick], button: button)
    }

    private func emit(_ gestures: [PencilButtonGesture], button: PencilPhysicalButton) {
        for gesture in gestures {
            if gesture == .doubleClick {
                lastDoubleClick = (button, ProcessInfo.processInfo.systemUptime)
            }
            onGesture?(PencilButtonGestureEvent(button: button, gesture: gesture))
        }
    }

    private func log(_ line: String) {
        onLog?(line)
    }
}
