import AppKit
import TNTCore

/// The virtual trackpad is one compact origin. Its ring brightens on contact;
/// an accent ring shows that the left mouse button is held, and a dashed ring
/// signals that the origin is ready to move.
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
        let ringRect = ringBounds.insetBy(dx: 5, dy: 5)
        let ring = NSBezierPath(ovalIn: ringRect)
        let holding = interaction == .longPress || interaction == .doubleTapDrag
        let repositioning = interaction == .repositioning
        let touching = interaction != .idle

        NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: touching ? 0.9 : 0.68).setFill()
        ring.fill()

        if repositioning {
            NSColor.systemOrange.setStroke()
            ring.lineWidth = 4
            ring.setLineDash([6, 4], count: 2, phase: 0)
        } else if holding {
            NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
            ring.lineWidth = 4
        } else {
            NSColor(white: 1, alpha: touching ? 0.85 : 0.42).setStroke()
            ring.lineWidth = touching ? 3 : 2
        }
        ring.stroke()

        let dotDiameter: CGFloat = holding ? 18 : (touching ? 14 : 10)
        let layout = VirtualTrackpadLayout(bounds: ringBounds)
        let indicatorOffset = repositioning ? .zero : layout.indicatorOffset(for: contactOffset)
        let dotRect = CGRect(
            x: bounds.midX + indicatorOffset.width - dotDiameter / 2,
            y: bounds.midY + indicatorOffset.height - dotDiameter / 2,
            width: dotDiameter,
            height: dotDiameter
        )
        if repositioning {
            NSColor.systemOrange.setFill()
        } else if holding {
            NSColor.controlAccentColor.setFill()
        } else {
            NSColor(white: 1, alpha: touching ? 1 : 0.82).setFill()
        }
        NSBezierPath(ovalIn: dotRect).fill()
    }
}
