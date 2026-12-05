import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import TNTCore

/// Shows, hides and positions macOS's Accessibility Keyboard (辅助功能键盘).
///
/// The keyboard is not drawn by this app. Turning the system preference
/// `virtualKeyboardOnOff` in `com.apple.universalaccess` on/off and relaunching
/// the `com.apple.AssistiveControl` agent is the supported way to make the
/// system panel appear or disappear; the panel itself exposes an AX window
/// (`AXAssistiveControlPanel`) whose size and position are settable, which is
/// how the auto-show logic follows a focused text field.
@MainActor
final class SystemKeyboardController {
    nonisolated static let bundleIdentifier = "com.apple.inputmethod.AssistiveControl"
    nonisolated static let panelSubrole = "AXAssistiveControlPanel"

    /// The touch driver reserves this fraction of the display at the bottom for
    /// Dock reveal (it withholds the whole gesture from WindowServer). The
    /// system keyboard must stay clear of that band or its bottom row would be
    /// swallowed before the keyboard ever sees the touch.
    static let dockBandFraction: CGFloat = 0.06
    static let dockBandGap: CGFloat = 8

    /// Display bounds in Quartz coordinates of the touch target display.
    var placementBounds: () -> CGRect = { .null }

    private(set) var isVisible = false

    /// Size the auto-placement solver should work from.
    var preferredSize: CGSize { SystemKeyboardMetrics.defaultSize }

    private var generation = 0
    private var applyTask: Task<Void, Never>?

    // MARK: - Visibility

    /// Shows or hides the system keyboard, optionally at `frame` (Quartz global
    /// coordinates). A nil frame uses the default bottom shelf when opening and
    /// leaves the panel where it is when it is already visible.
    func setVisible(_ visible: Bool, frame: CGRect?) {
        if visible {
            let bounds = activeBounds()
            let target = resolvedFrame(frame, in: bounds)
            if isVisible {
                if frame != nil { apply(target, in: bounds) }
                return
            }
            isVisible = true
            writeEnabledPreference(true)
            restartAgent()
            generation += 1
            scheduleApply(target, bounds: bounds, generation: generation)
            return
        }

        // Never touch the global switch when this app never showed the panel:
        // that would turn off an Accessibility Keyboard the user enabled for
        // their own reasons just because the TNT go connected or the app quit.
        guard isVisible else { return }
        isVisible = false
        generation += 1
        applyTask?.cancel()
        applyTask = nil
        writeEnabledPreference(false)
        restartAgent()
    }

    /// Hide without changing the app's saved "show keyboard" preference:
    /// used when the touchscreen disappears, so reconnecting restores it.
    func hideForDisconnectedDevice() {
        guard isVisible else { return }
        isVisible = false
        generation += 1
        applyTask?.cancel()
        applyTask = nil
        writeEnabledPreference(false)
        restartAgent()
    }

    /// Puts the panel back at the default bottom shelf of the touch display.
    func resetPosition() {
        guard isVisible else { return }
        let bounds = activeBounds()
        apply(resolvedFrame(nil, in: bounds), in: bounds)
    }

    // MARK: - Frame

    private func activeBounds() -> CGRect {
        let bounds = placementBounds()
        if bounds.isNull || bounds.isEmpty {
            return CGDisplayBounds(CGMainDisplayID())
        }
        return bounds
    }

    private func dockReserve(in bounds: CGRect) -> CGFloat {
        bounds.height * Self.dockBandFraction + Self.dockBandGap
    }

    private func resolvedFrame(_ frame: CGRect?, in bounds: CGRect) -> CGRect {
        var rect = frame ?? CGRect(
            x: bounds.midX - preferredSize.width / 2,
            y: bounds.maxY - dockReserve(in: bounds) - preferredSize.height,
            width: preferredSize.width,
            height: preferredSize.height
        )
        // Keep the bottom row above the driver's Dock-reveal band.
        let bottomLimit = bounds.maxY - dockReserve(in: bounds)
        if rect.maxY > bottomLimit {
            rect.origin.y = bottomLimit - rect.height
        }
        rect.origin.y = max(bounds.minY, rect.origin.y)
        rect.origin.x = min(max(rect.origin.x, bounds.minX), max(bounds.minX, bounds.maxX - rect.width))
        return rect
    }

    private func apply(_ frame: CGRect, in bounds: CGRect) {
        generation += 1
        scheduleApply(frame, bounds: bounds, generation: generation)
    }

    private func scheduleApply(_ frame: CGRect, bounds: CGRect, generation: Int) {
        applyTask?.cancel()
        applyTask = Task { [weak self] in
            let positioned = await SystemKeyboardAX.positionPanel(
                frame: frame,
                bounds: bounds
            )
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            if !positioned {
                NSLog("TNT go: system keyboard window was not available for placement")
            }
        }
    }

    // MARK: - System preference and agent

    private func writeEnabledPreference(_ enabled: Bool) {
        let domain = "com.apple.universalaccess" as CFString
        let key = "virtualKeyboardOnOff" as CFString
        CFPreferencesSetValue(
            key,
            enabled ? kCFBooleanTrue : kCFBooleanFalse,
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesAppSynchronize(domain)
    }

    /// The Accessibility Keyboard agent only reads its preference at launch,
    /// so a restart is how both showing and hiding take effect immediately.
    private func restartAgent() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = [
            "kickstart", "-k", "gui/\(getuid())/com.apple.AssistiveControl",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            NSLog("TNT go: could not restart the Accessibility Keyboard agent: \(error)")
        }
    }
}

/// AX access to the system panel, kept off the main actor because
/// accessibility queries are synchronous IPC.
private enum SystemKeyboardAX {
    private static let queue = DispatchQueue(
        label: "dev.tntgo.mac.system-keyboard-ax",
        qos: .utility
    )

    static func positionPanel(frame: CGRect, bounds: CGRect) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: position(frame: frame, bounds: bounds))
            }
        }
    }

    private static func position(frame: CGRect, bounds: CGRect) -> Bool {
        guard AXIsProcessTrusted() else { return false }

        let deadline = Date().addingTimeInterval(2.5)
        var panel: AXUIElement?
        while Date() < deadline {
            if let found = panelElement() {
                panel = found
                break
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        guard let panel else { return false }

        var requested = frame.size
        if let value = AXValueCreate(.cgSize, &requested) {
            AXUIElementSetAttributeValue(panel, kAXSizeAttribute as CFString, value)
        }
        // The system enforces its own aspect ratio and min/max size. Position
        // using what it actually accepted, otherwise the right edge can push
        // past the display or the panel stops being centred on the field.
        let actualSize = size(of: panel) ?? frame.size
        var origin = CGPoint(x: frame.midX - actualSize.width / 2, y: frame.minY)
        let maxX = max(bounds.minX, bounds.maxX - actualSize.width)
        origin.x = min(max(origin.x, bounds.minX), maxX)
        let maxY = max(bounds.minY, bounds.maxY - actualSize.height)
        origin.y = min(max(origin.y, bounds.minY), maxY)

        if let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(panel, kAXPositionAttribute as CFString, value)
        }
        return true
    }

    private static func panelElement() -> AXUIElement? {
        guard let app = NSRunningApplication
            .runningApplications(withBundleIdentifier: SystemKeyboardController.bundleIdentifier)
            .first else { return nil }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.5)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application,
            kAXWindowsAttribute as CFString,
            &windowsValue
        ) == .success, let windows = windowsValue as? [AXUIElement] else {
            return nil
        }
        for window in windows {
            if string(kAXSubroleAttribute, of: window) == SystemKeyboardController.panelSubrole {
                return window
            }
            if string("AXIdentifier", of: window) == "Assistive Control Panel" {
                return window
            }
        }
        return nil
    }

    private static func string(_ name: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            name as CFString,
            &value
        ) == .success else { return nil }
        return value as? String
    }

    private static func size(of element: AXUIElement) -> CGSize? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSizeAttribute as CFString,
            &raw
        ) == .success, let raw, CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        var value = CGSize.zero
        guard AXValueGetValue(raw as! AXValue, .cgSize, &value) else { return nil }
        return value
    }
}
