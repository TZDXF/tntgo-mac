import AppKit
import CoreGraphics
import Foundation
import TNTCore

/// Non-activating, borderless floating window used by both virtual panels.
///
/// Touches drive the panels through `TNTGo`'s own HID pipeline. The window also
/// accepts direct touches so the native driver does not deliver a second copy
/// to the app underneath. The touch origin lets mouse input pass through.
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
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.contentView = contentView
        self.panel = panel
        apply()
        configureTrackpadHitTesting()
    }

    func setFrame(_ rect: CGRect) {
        guard rect != frame else { return }
        let sizeChanged = rect.size != frame.size
        frame = rect
        apply()
        if sizeChanged { configureTrackpadHitTesting() }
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

    private func configureTrackpadHitTesting() {
        guard kind == .trackpad else { return }
        let bounds = CGRect(origin: .zero, size: panel.frame.size)
        // Keep mouse passthrough available if SkyLight cannot set both regions.
        panel.ignoresMouseEvents = !WindowServerEventShapes.makeTouchOnly(panel.windowNumber, bounds: bounds)
    }

    /// Quartz global coordinates (y down from the primary display's top) into
    /// the AppKit screen coordinates a window frame needs.
    private var flippedFrame: CGRect {
        ScreenCoordinateSpace.cocoaRect(
            fromQuartz: kind == .trackpad ? frame.insetBy(
                dx: -VirtualTrackpadLayout.touchHitSlop, dy: -VirtualTrackpadLayout.touchHitSlop
            ) : frame,
            primaryHeight: CGDisplayBounds(CGMainDisplayID()).height
        )
    }
}

/// AppKit's ignoresMouseEvents also bypasses direct touch. SkyLight lets the
/// WindowServer keep a separate hit-test region for each kind of input.
@MainActor
private enum WindowServerEventShapes {
    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias CreateTransaction = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    private typealias SetEventShape = @convention(c) (CFTypeRef, UInt32, CGPath) -> Void
    private typealias CommitTransaction = @convention(c) (CFTypeRef, Bool) -> Void

    private static let setShapes: ((UInt32, CGRect) -> Bool)? = {
        guard let framework = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight",
            RTLD_LAZY
        ), let connectionSymbol = dlsym(framework, "SLSMainConnectionID"),
           let createSymbol = dlsym(framework, "SLSTransactionCreate"),
           let mouseSymbol = dlsym(framework, "SLSTransactionSetWindowEventShapePath"),
           let touchSymbol = dlsym(framework, "SLSTransactionSetWindowDirectTouchEventShapePath"),
           let commitSymbol = dlsym(framework, "SLSTransactionCommit") else { return nil }

        let mainConnection = unsafeBitCast(connectionSymbol, to: MainConnectionID.self)
        let create = unsafeBitCast(createSymbol, to: CreateTransaction.self)
        let setMouseShape = unsafeBitCast(mouseSymbol, to: SetEventShape.self)
        let setTouchShape = unsafeBitCast(touchSymbol, to: SetEventShape.self)
        let commit = unsafeBitCast(commitSymbol, to: CommitTransaction.self)
        // An empty path resets the default region. A zero-area rect instead
        // defines an explicit region with no hittable points.
        let mouseShape = CGPath(rect: .zero, transform: nil)

        return { window, bounds in
            guard let transaction = create(mainConnection())?.takeRetainedValue() else { return false }
            setTouchShape(transaction, window, CGPath(ellipseIn: bounds, transform: nil))
            setMouseShape(transaction, window, mouseShape)
            commit(transaction, true)
            return true
        }
    }()

    static func makeTouchOnly(_ windowNumber: Int, bounds: CGRect) -> Bool {
        guard windowNumber > 0, let window = UInt32(exactly: windowNumber) else { return false }
        return setShapes?(window, bounds) ?? false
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
