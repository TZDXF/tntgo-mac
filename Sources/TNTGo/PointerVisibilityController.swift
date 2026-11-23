import CoreGraphics

/// Balances the WindowServer cursor hide count for each physical touch session.
/// A real pointer device takes precedence until that touch session ends.
final class PointerVisibilityController {
    private var hiddenForTouch = false
    private var touchActive = false
    private var pointerDeviceOverride = false

    func touchBeganOrContinued() {
        if !touchActive {
            touchActive = true
            pointerDeviceOverride = false
        }
        guard !hiddenForTouch, !pointerDeviceOverride else { return }
        if CGDisplayHideCursor(CGMainDisplayID()) == .success {
            hiddenForTouch = true
        }
    }

    func touchEnded() {
        touchActive = false
        pointerDeviceOverride = false
        restore()
    }

    func pointerDeviceUsed() {
        if touchActive { pointerDeviceOverride = true }
        restore()
    }

    func restore() {
        guard hiddenForTouch else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        hiddenForTouch = false
    }

    deinit {
        if hiddenForTouch {
            CGDisplayShowCursor(CGMainDisplayID())
        }
    }
}
