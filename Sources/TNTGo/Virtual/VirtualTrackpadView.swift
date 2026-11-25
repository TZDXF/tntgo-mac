import AppKit
import TNTCore

/// Draws the virtual trackpad: drag handle on top, pointer surface, then the
/// left/right button row. All geometry comes from `VirtualTrackpadLayout`, so
/// what is drawn and what is hit tested cannot drift apart.
final class VirtualTrackpadView: NSView {
    var pressedZone: VirtualPanelZone = .none {
        didSet { if pressedZone != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    var layout: VirtualTrackpadLayout {
        VirtualTrackpadLayout(bounds: bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        let layout = self.layout
        VirtualPanelDrawing.fillPanel(in: bounds)
        VirtualPanelDrawing.drawHandle(layout.handleIndicatorRect)

        NSColor.virtualSurface.setFill()
        let surface = NSBezierPath(roundedRect: layout.moveRect.insetBy(dx: 6, dy: 4), xRadius: 10, yRadius: 10)
        surface.fill()

        drawButton(layout.leftButtonRect, title: "左键", pressed: pressedZone == .leftButton)
        drawButton(layout.rightButtonRect, title: "右键", pressed: pressedZone == .rightButton)

        // Resize grips are drawn only where they actually resize: left, right
        // and bottom. The top strip is the drag handle.
        NSColor.virtualPanelHandle.setFill()
        let gripSize = min(4, VirtualTrackpadLayout.resizeGrip)
        let leftGrip = CGRect(
            x: bounds.minX + 2,
            y: bounds.midY - 16,
            width: gripSize,
            height: 32
        )
        let rightGrip = CGRect(
            x: bounds.maxX - 2 - gripSize,
            y: bounds.midY - 16,
            width: gripSize,
            height: 32
        )
        NSBezierPath(roundedRect: leftGrip, xRadius: 2, yRadius: 2).fill()
        NSBezierPath(roundedRect: rightGrip, xRadius: 2, yRadius: 2).fill()
        NSBezierPath(
            roundedRect: CGRect(x: layout.bottomGripRect.midX - 26, y: layout.bottomGripRect.midY - 1.5, width: 52, height: 3),
            xRadius: 1.5,
            yRadius: 1.5
        ).fill()
    }

    private func drawButton(_ rect: CGRect, title: String, pressed: Bool) {
        (pressed ? NSColor.virtualButtonPressedFill : NSColor.virtualButtonFill).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
        VirtualPanelDrawing.drawLabel(title, in: rect, size: 13, weight: .medium)
    }
}
