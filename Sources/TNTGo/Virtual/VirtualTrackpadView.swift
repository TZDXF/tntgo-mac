import AppKit
import TNTCore

/// The virtual trackpad is one compact origin. Its ring brightens on contact;
/// a filled accent ring shows that a long press or double-tap drag is holding
/// the left mouse button.
final class VirtualTrackpadView: VirtualPanelTouchBlockingView {
    var interaction: VirtualTrackpadInteraction = .idle {
        didSet {
            if interaction != oldValue { needsDisplay = true }
        }
    }

    var contactOffset: CGSize = .zero {
        didSet {
            if contactOffset != oldValue { needsDisplay = true }
        }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    private var ringBounds: CGRect {
        bounds.insetBy(dx: VirtualTrackpadLayout.touchHitSlop, dy: VirtualTrackpadLayout.touchHitSlop)
    }

    override func draw(_ dirtyRect: NSRect) {
        // WindowServer passes fully transparent pixels through to lower windows.
        NSColor(white: 0, alpha: 0.01).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let ringRect = ringBounds.insetBy(dx: 5, dy: 5)
        let ring = NSBezierPath(ovalIn: ringRect)
        let holding = interaction == .longPress || interaction == .doubleTapDrag
        let touching = interaction != .idle

        NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: touching ? 0.9 : 0.68).setFill()
        ring.fill()

        if holding {
            NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
            ring.lineWidth = 4
        } else {
            NSColor(white: 1, alpha: touching ? 0.85 : 0.42).setStroke()
            ring.lineWidth = touching ? 3 : 2
        }
        ring.stroke()

        let dotDiameter: CGFloat = holding ? 18 : (touching ? 14 : 10)
        let indicatorOffset = VirtualTrackpadLayout(bounds: ringBounds).indicatorOffset(for: contactOffset)
        let dotRect = CGRect(
            x: bounds.midX + indicatorOffset.width - dotDiameter / 2,
            y: bounds.midY + indicatorOffset.height - dotDiameter / 2,
            width: dotDiameter,
            height: dotDiameter
        )
        if holding {
            NSColor.controlAccentColor.setFill()
        } else {
            NSColor(white: 1, alpha: touching ? 1 : 0.82).setFill()
        }
        NSBezierPath(ovalIn: dotRect).fill()
    }
}
