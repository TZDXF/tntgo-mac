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
    var pressedKey: VirtualKey? {
        didSet { if pressedKey != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    var layout: VirtualKeyboardLayout {
        VirtualKeyboardLayout(bounds: bounds, mode: mode, isShifted: isShifted)
    }

    override func draw(_ dirtyRect: NSRect) {
        let layout = self.layout
        VirtualPanelDrawing.fillPanel(in: bounds)
        VirtualPanelDrawing.drawHandle(layout.handleIndicatorRect)

        for (key, frame) in layout.keys {
            let label = layout.label(for: key)
            let pressed = key == pressedKey
            let isModifier = isModifierKey(key)
            let fill: NSColor
            if pressed {
                fill = .virtualKeyPressedFill
            } else if key == .shift && isShifted {
                fill = NSColor.controlAccentColor.withAlphaComponent(0.55)
            } else {
                fill = isModifier ? .virtualKeyModifierFill : .virtualKeyFill
            }
            fill.setFill()
            NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
            let size = labelSize(for: key, in: frame)
            VirtualPanelDrawing.drawLabel(label, in: frame, size: size, weight: isModifier ? .medium : .regular)
        }
    }

    private func isModifierKey(_ key: VirtualKey) -> Bool {
        switch key {
        case .shift, .delete, .returnKey, .mode: return true
        case .letter, .digit, .symbol, .space: return false
        }
    }

    private func labelSize(for key: VirtualKey, in frame: CGRect) -> CGFloat {
        let base = min(frame.height * 0.42, 17)
        switch key {
        case .shift, .delete, .returnKey, .mode: return min(base, 12)
        case .space: return min(base, 12)
        default: return base
        }
    }
}
