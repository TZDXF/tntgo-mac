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
        let surface = NSBezierPath(roundedRect: layout.moveRect.insetBy(dx: 8, dy: 6), xRadius: 14, yRadius: 14)
        surface.fill()

        // The two button halves are told apart by fill only: a neutral left
        // zone and a warmer right zone, each with a stronger press state. No
        // "左键"/"右键" text, so the whole strip stays a tappable surface.
        buttonFill(for: .left, pressed: pressedZone == .leftButton).setFill()
        NSBezierPath(roundedRect: layout.leftButtonRect, xRadius: 10, yRadius: 10).fill()

        buttonFill(for: .right, pressed: pressedZone == .rightButton).setFill()
        NSBezierPath(roundedRect: layout.rightButtonRect, xRadius: 10, yRadius: 10).fill()

        // Only the bottom strip is drawn as a resize hint. The left and right
        // grips still resize but stay invisible, so the surface reads as one
        // uninterrupted panel.
        NSColor.virtualPanelHandle.setFill()
        NSBezierPath(
            roundedRect: CGRect(
                x: layout.bottomGripRect.midX - 26,
                y: layout.bottomGripRect.midY - 1.5,
                width: 52,
                height: 3
            ),
            xRadius: 1.5,
            yRadius: 1.5
        ).fill()
    }

    private func buttonFill(for button: VirtualPointerButton, pressed: Bool) -> NSColor {
        switch (button, pressed) {
        case (.left, false): return .virtualButtonFill
        case (.left, true): return .virtualButtonPressedFill
        case (.right, false): return .virtualButtonSecondaryFill
        case (.right, true): return .virtualButtonSecondaryPressedFill
        }
    }
}
