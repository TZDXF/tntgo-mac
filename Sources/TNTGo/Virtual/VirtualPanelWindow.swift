import AppKit
import CoreGraphics
import Foundation
import TNTCore

/// Non-activating, borderless floating window used by both virtual panels.
///
/// Touches drive the panels through `TNTGo`'s own HID pipeline. The window also
/// accepts AppKit hit testing so a loaded native-touch driver cannot deliver a
/// second copy of the same contact to the app underneath. The content view
/// swallows those native NSTouch events without turning them into mouse input.
@MainActor
final class VirtualPanelWindow {
    let kind: VirtualPanelKind
    let panel: NSPanel
    private(set) var frame: CGRect

    var onFrameChange: () -> Void = {}

    init(kind: VirtualPanelKind, frame: CGRect, contentView: NSView) {
        self.kind = kind
        self.frame = frame
        let panel = BorderlessVirtualPanel(
            contentRect: CGRect(origin: .zero, size: frame.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // popUpMenu 级：盖过聚焦搜索等系统浮层与应用模态窗（.floating 会被
        // Spotlight 整个挡住）。与弹出的菜单同级，后弹者在上，互不遮挡输入。
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.contentView = contentView
        self.panel = panel
        apply()
    }

    func setFrame(_ rect: CGRect) {
        guard rect != frame else { return }
        frame = rect
        apply()
        onFrameChange()
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }

    func bringToFront() {
        panel.orderFrontRegardless()
    }

    private func apply() {
        panel.setFrame(flippedFrame, display: true)
    }

    /// Quartz global coordinates (y down from the primary display's top) into
    /// the AppKit screen coordinates a window frame needs.
    private var flippedFrame: CGRect {
        ScreenCoordinateSpace.cocoaRect(
            fromQuartz: frame,
            primaryHeight: CGDisplayBounds(CGMainDisplayID()).height
        )
    }
}

private final class BorderlessVirtualPanel: NSPanel {
    // The app is an accessory and must stay in the background while the panel
    // is used with a finger; never take key or main-window status.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Native direct touches are already represented by the HID report that drives
/// `VirtualInputController`. Do not call `super`: no second AppKit touch/gesture
/// pipeline should run for the same finger. Other mouse events stay inert
/// unless a subclass implements panel chrome; the virtual pointer itself is
/// posted at HID level.
class VirtualPanelTouchBlockingView: NSView {
    override func touchesBegan(with event: NSEvent) {}
    override func touchesMoved(with event: NSEvent) {}
    override func touchesEnded(with event: NSEvent) {}
    override func touchesCancelled(with event: NSEvent) {}
}
