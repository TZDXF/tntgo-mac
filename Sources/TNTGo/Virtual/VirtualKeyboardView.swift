import AppKit
import TNTCore

/// Draws the on-screen keyboard from `VirtualKeyboardLayout`.
final class VirtualKeyboardView: VirtualPanelTouchBlockingView {
    var mode: VirtualKeyboardMode = .letters {
        didSet { if mode != oldValue { needsDisplay = true } }
    }
    var isShifted = false {
        didSet { if isShifted != oldValue { needsDisplay = true } }
    }
    var isCapsLocked = false {
        didSet { if isCapsLocked != oldValue { needsDisplay = true } }
    }
    var modifiers: VirtualModifiers = [] {
        didSet { if modifiers != oldValue { needsDisplay = true } }
    }
    /// Which `⌘`/`⌥` key was tapped last; only that one is drawn as pressed and
    /// its mirror key gets a weaker "same modifier is armed" hint.
    var lastArmedModifierSide: VirtualModifierSide? {
        didSet { if lastArmedModifierSide != oldValue { needsDisplay = true } }
    }
    var pressedKey: VirtualKey? {
        didSet { if pressedKey != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    var layout: VirtualKeyboardLayout {
        VirtualKeyboardLayout(
            bounds: bounds,
            mode: mode,
            isShifted: isShifted,
            isCapsLocked: isCapsLocked,
            modifiers: modifiers,
            lastArmedModifierSide: lastArmedModifierSide
        )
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
            } else if layout.isArmedHint(key) {
                // The mirror `⌘`/`⌥` key: same modifier, not the one tapped.
                fill = NSColor.controlAccentColor.withAlphaComponent(0.2)
            } else {
                fill = layout.isSecondary(key) ? .virtualKeyModifierFill : .virtualKeyFill
            }
            fill.setFill()
            let cornerRadius = min(5, frame.height * 0.12)
            NSBezierPath(roundedRect: frame, xRadius: cornerRadius, yRadius: cornerRadius).fill()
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
        let label = layout.label(for: key)
        let byHeight = min(frame.height * 0.42, 18)
        let characterCount = max(1, CGFloat(label.count))
        let byWidth = max(1, frame.width - 6) / max(1, characterCount * 0.68)
        switch key {
        case .shift, .rightShift, .capsLock, .tab, .delete, .returnKey, .modifier, .mode, .inputSource, .space:
            return max(8, min(byHeight, byWidth, 13))
        default:
            return max(9, min(byHeight, byWidth))
        }
    }
}
