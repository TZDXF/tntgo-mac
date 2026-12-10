import CoreGraphics
import CoreFoundation
import Darwin
import OSLog

/// Balances the WindowServer cursor hide count for each physical touch session.
/// A real pointer device takes precedence until that touch session ends.
final class PointerVisibilityController {
    private let scope: String
    private let logger = Logger(subsystem: "dev.tntgo.mac", category: "PointerVisibility")
    private var hideCount = 0
    private var touchActive = false
    private var pointerDeviceOverride = false

    init(scope: String = "pen", enableBackgroundCursorChanges: Bool = false) {
        self.scope = scope
        if enableBackgroundCursorChanges {
            WindowServerCursorBridge.enableBackgroundCursorChanges()
        }
    }

    func touchBeganOrContinued(pointerDeviceCanOverride: Bool = true) {
        if !touchActive {
            touchActive = true
            pointerDeviceOverride = false
        }
        // In native mode, new touch input always takes precedence. Otherwise
        // a prior physical-pointer override can suppress hiding for every
        // subsequent report in the same contact stream.
        if !pointerDeviceCanOverride { pointerDeviceOverride = false }
        guard !pointerDeviceOverride, !hiddenForTouch else { return }
        hideCursor()
    }

    func touchEnded(restorePointer: Bool = true) {
        touchActive = false
        pointerDeviceOverride = false
        if restorePointer {
            restore()
        } else {
            // Native mouse emulation can arrive just after the final HID
            // report. Reassert once more unless a real pointer was used.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.reassertHiddenAfterTouchEnd()
            }
        }
    }

    func pointerDeviceUsed() {
        if touchActive { pointerDeviceOverride = true }
        restore()
    }

    /// WindowServer shows the pointer again when synthetic HID mouse events
    /// move it, so an Exposé gesture re-asserts the hide right after posting
    /// and once more after the event has been processed.
    func reassertHiddenForSyntheticPointer(after delay: TimeInterval = 0) {
        guard !pointerDeviceOverride else { return }
        reassertHidden()
        guard delay > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.pointerDeviceOverride else { return }
            self.reassertHidden()
        }
    }

    /// The show/hide pair cancels a show WindowServer did on its own while
    /// keeping this controller's count balanced, however often it runs.
    private func reassertHidden() {
        if hideCount > 0 {
            CGDisplayShowCursor(CGMainDisplayID())
            hideCount -= 1
        }
        hideCursor()
    }

    func restore() {
        // Every hide is paired with a show, but no show is emitted during an
        // active touch session. Repeated native reassertions therefore cannot
        // produce a visible cursor flash between mouse emulation reports.
        while hideCount > 0 {
            let result = CGDisplayShowCursor(CGMainDisplayID())
            if result != .success {
                logger.error("show failed: \(self.scope, privacy: .public), result=\(result.rawValue, privacy: .public)")
                return
            }
            hideCount -= 1
        }
    }

    private var hiddenForTouch: Bool { hideCount > 0 }

    private func hideCursor() {
        let result = CGDisplayHideCursor(CGMainDisplayID())
        if result != .success {
            logger.error("hide failed: \(self.scope, privacy: .public), result=\(result.rawValue, privacy: .public)")
            return
        }
        hideCount += 1
    }

    private func reassertHiddenAfterTouchEnd() {
        guard hiddenForTouch, !touchActive else { return }
        hideCursor()
    }

    deinit {
        restore()
    }
}

private enum WindowServerCursorBridge {
    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SetConnectionProperty = @convention(c) (
        Int32, Int32, CFString, CFTypeRef
    ) -> Int32

    private static let logger = Logger(subsystem: "dev.tntgo.mac", category: "PointerVisibility")

    static func enableBackgroundCursorChanges() {
        guard let framework = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight",
            RTLD_LAZY
        ), let mainSymbol = dlsym(framework, "CGSMainConnectionID"),
              let setSymbol = dlsym(framework, "CGSSetConnectionProperty") else {
            logger.error("WindowServer background cursor API is unavailable")
            return
        }
        let mainConnection = unsafeBitCast(mainSymbol, to: MainConnectionID.self)
        let setProperty = unsafeBitCast(setSymbol, to: SetConnectionProperty.self)
        let connection = mainConnection()
        let result = setProperty(
            connection, connection,
            "SetsCursorInBackground" as CFString,
            kCFBooleanTrue
        )
        logger.log("SetsCursorInBackground result=\(result, privacy: .public)")
    }
}
