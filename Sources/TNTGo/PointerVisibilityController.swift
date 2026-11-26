import CoreGraphics
import CoreFoundation
import Darwin
import OSLog

/// Balances the WindowServer cursor hide count for each physical touch session.
/// A real pointer device takes precedence until that touch session ends.
final class PointerVisibilityController {
    private let scope: String
    private let logger = Logger(subsystem: "dev.tntgo.mac", category: "PointerVisibility")
    private var hiddenForTouch = false
    private var touchActive = false
    private var pointerDeviceOverride = false
    private var lastHideRefresh = CFAbsoluteTimeGetCurrent()

    init(scope: String = "compatibility", enableBackgroundCursorChanges: Bool = false) {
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
        guard !pointerDeviceOverride else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let refreshNativeHide = !pointerDeviceCanOverride && hiddenForTouch && now - lastHideRefresh >= 0.05
        guard !hiddenForTouch || refreshNativeHide else { return }

        // Balance the previous request before reasserting it. There is no
        // rendered frame between these calls, and the hide count remains one.
        if refreshNativeHide {
            CGDisplayShowCursor(CGMainDisplayID())
            hiddenForTouch = false
        }
        let result = CGDisplayHideCursor(CGMainDisplayID())
        lastHideRefresh = now
        if result != .success {
            logger.error("hide failed: \(self.scope, privacy: .public), result=\(result.rawValue, privacy: .public)")
        }
        if result == .success {
            hiddenForTouch = true
        }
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

    func restore() {
        guard hiddenForTouch else { return }
        let result = CGDisplayShowCursor(CGMainDisplayID())
        if result != .success {
            logger.error("show failed: \(self.scope, privacy: .public), result=\(result.rawValue, privacy: .public)")
        }
        hiddenForTouch = false
    }

    /// Whether this controller is currently holding the cursor hidden. Read-only:
    /// the counter must only be changed through the methods above, so a caller
    /// (or a probe) can verify that some unrelated code path did not touch it.
    var isHiddenForTouch: Bool { hiddenForTouch }

    private func reassertHiddenAfterTouchEnd() {
        guard hiddenForTouch, !touchActive else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        let result = CGDisplayHideCursor(CGMainDisplayID())
        if result != .success {
            logger.error("post-touch hide failed: \(self.scope, privacy: .public), result=\(result.rawValue, privacy: .public)")
        }
        hiddenForTouch = result == .success
    }

    deinit {
        if hiddenForTouch {
            CGDisplayShowCursor(CGMainDisplayID())
        }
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
