import AppKit
import CoreGraphics
import Foundation
import TNTCore

/// Translucent circles marking every finger position while a touch is down
/// (the「触摸提示」setting). Purely visual: the windows ignore all mouse and
/// touch events, so a hint never intercepts the contact it describes — both
/// the compat pipeline's synthetic clicks and the native driver's direct
/// touches land underneath. Panel contacts get no hints: the keyboard and the
/// touch origin show their own contact feedback.
@MainActor
final class TouchHintOverlay {
    /// One hint window per active contact, keyed by the digitizer contact id
    /// so multi-finger reports reposition instead of flickering.
    private var windows: [UInt8: NSPanel] = [:]
    /// Square window side, including the margin around the visible circle.
    private let windowSide: CGFloat = 48

    func update(contacts: [(id: UInt8, point: CGPoint)]) {
        var live = Set<UInt8>()
        for contact in contacts {
            live.insert(contact.id)
            let window = window(for: contact.id)
            window.setFrame(flippedFrame(centeredOn: contact.point), display: true)
            window.orderFrontRegardless()
        }
        for (id, window) in windows where !live.contains(id) {
            window.orderOut(nil)
            windows[id] = nil
        }
    }

    func hideAll() {
        guard !windows.isEmpty else { return }
        for window in windows.values { window.orderOut(nil) }
        windows.removeAll()
    }

    private func window(for id: UInt8) -> NSPanel {
        if let window = windows[id] { return window }
        let panel = NSPanel(
            contentRect: CGRect(origin: .zero, size: CGSize(width: windowSide, height: windowSide)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // popUpMenu 级：与虚拟面板同级，盖过聚焦搜索等系统浮层。提示只在
        // 非面板触控时出现，两者不会同屏争层。
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.contentView = TouchHintView(frame: NSRect(origin: .zero, size: CGSize(width: windowSide, height: windowSide)))
        windows[id] = panel
        return panel
    }

    /// Quartz global coordinates (y down from the primary display's top) into
    /// the AppKit screen coordinates a window frame needs, centered on the
    /// finger so the hint stays under it while the window moves.
    private func flippedFrame(centeredOn point: CGPoint) -> CGRect {
        let quartz = CGRect(
            x: point.x - windowSide / 2,
            y: point.y - windowSide / 2,
            width: windowSide,
            height: windowSide
        )
        return ScreenCoordinateSpace.cocoaRect(
            fromQuartz: quartz,
            primaryHeight: CGDisplayBounds(CGMainDisplayID()).height
        )
    }
}

/// Radial gradient from a transparent center to a translucent edge.
private final class TouchHintView: NSView {
    private static let gradient = NSGradient(
        starting: NSColor(white: 0.5, alpha: 0),
        ending: NSColor(white: 0.5, alpha: 0.55)
    )

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let circle = bounds.insetBy(dx: 6, dy: 6)
        let center = NSPoint(x: circle.midX, y: circle.midY)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(ovalIn: circle).addClip()
        Self.gradient?.draw(
            fromCenter: center, radius: 0,
            toCenter: center, radius: circle.width / 2,
            options: .drawsAfterEndingLocation
        )
        NSGraphicsContext.restoreGraphicsState()
    }
}
