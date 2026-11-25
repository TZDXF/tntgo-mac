import AppKit
import CoreGraphics
import Foundation
import TNTCore

/// Non-activating, borderless floating window used by both virtual panels.
///
/// Touches reach the panels through `TNTGo`'s own HID touch pipeline, not
/// through AppKit, so the window ignores real mouse events: a physical mouse
/// click passes straight through to whatever is underneath, and only a finger
/// on the TNT go screen drives the panel.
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
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.ignoresMouseEvents = true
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
