import AppKit
import TNTCore

/// Draws the on-screen keyboard from `VirtualKeyboardLayout`.
final class VirtualKeyboardView: NSView {
    var mode: VirtualKeyboardMode = .letters {
        didSet { if mode != oldValue { needsDisplay = true } }
    }
    var isShifted = false {
        didSet { if isShifted != oldValue { needsDisplay = true } }
    }
    var modifiers: VirtualModifiers = [] {
        didSet { if modifiers != oldValue { needsDisplay = true } }
    }
    var pressedKey: VirtualKey? {
        didSet { if pressedKey != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    var layout: VirtualKeyboardLayout {
        VirtualKeyboardLayout(bounds: bounds, mode: mode, isShifted: isShifted, modifiers: modifiers)
    }

    override func draw(_ dirtyRect: NSRect) {
        let layout = self.layout
        VirtualPanelDrawing.fillPanel(in: bounds)
        VirtualPanelDrawing.drawHandle(layout.handleIndicatorRect)

        for (key, frame) in layout.keys {
            let label = layout.label(for: key)
            let fill: NSColor
            if key == pressedKey {
                fill = .virtualKeyPressedFill
            } else if layout.isHighlighted(key) {
                fill = NSColor.controlAccentColor.withAlphaComponent(0.55)
            } else {
                fill = layout.isSecondary(key) ? .virtualKeyModifierFill : .virtualKeyFill
            }
            fill.setFill()
            NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
            let size = labelSize(for: key, in: frame)
            VirtualPanelDrawing.drawLabel(
                label,
                in: frame,
                size: size,
                weight: layout.isSecondary(key) ? .medium : .regular
            )
        }
    }

    private func labelSize(for key: VirtualKey, in frame: CGRect) -> CGFloat {
        let base = min(frame.height * 0.5, 19)
        switch key {
        case .shift, .delete, .returnKey, .modifier, .mode: return min(base, 13)
        case .space: return min(base, 13)
        default: return base
        }
    }
}
