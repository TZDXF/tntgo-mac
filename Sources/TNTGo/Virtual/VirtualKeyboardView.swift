import AppKit
import TNTCore

/// Draws the on-screen keyboard from `VirtualKeyboardLayout`.
final class VirtualKeyboardView: VirtualPanelTouchBlockingView {
    var onHide: () -> Void = {}
    var onDrag: (CGSize) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    /// Mouse path for candidate chips; touch taps are handled by the controller.
    var onSelectCandidate: (Int) -> Void = { _ in }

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
    /// The layer previewed while the finger holds a mode key (`123`/`#+=`).
    /// Display-only: `mode` still follows the state machine.
    var displayModeOverride: VirtualKeyboardMode? {
        didSet { if displayModeOverride != oldValue { needsDisplay = true } }
    }
    /// Input-method candidates mirrored into the top bar; non-empty turns the
    /// drag strip into the candidate bar.
    var candidates: [String] = [] {
        didSet { if candidates != oldValue { needsDisplay = true } }
    }
    /// The long-press variant popup, drawn above everything.
    var activePopup: VirtualKeyPopup? {
        didSet { if activePopup != oldValue { needsDisplay = true } }
    }
    /// The variant chip currently under the finger.
    var popupHighlighted: Character? {
        didSet { if popupHighlighted != oldValue { needsDisplay = true } }
    }
    private var isHideButtonPressed = false {
        didSet { if isHideButtonPressed != oldValue { needsDisplay = true } }
    }
    private var mouseInteraction: MouseInteraction?

    private enum MouseInteraction {
        case dragging(lastScreenLocation: CGPoint)
        case hiding
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    var layout: VirtualKeyboardLayout {
        VirtualKeyboardLayout(
            bounds: bounds,
            mode: displayModeOverride ?? mode,
            isShifted: isShifted,
            isCapsLocked: isCapsLocked,
            modifiers: modifiers,
            lastArmedModifierSide: lastArmedModifierSide
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let layout = self.layout
        VirtualPanelDrawing.fillPanel(in: bounds)
        drawTopStrip(in: layout)
        drawKeys(in: layout)
        if let popup = activePopup {
            drawPopup(popup)
        }
    }

    private func drawTopStrip(in layout: VirtualKeyboardLayout) {
        drawHideButton(in: layout.hideButtonRect)
        guard !candidates.isEmpty else {
            VirtualPanelDrawing.drawHandle(layout.handleIndicatorRect)
            return
        }
        for chip in layout.candidateChips(for: candidates) {
            NSColor.virtualButtonFill.setFill()
            NSBezierPath(
                roundedRect: chip.frame,
                xRadius: 7, yRadius: 7
            ).fill()
            let textRect = chip.frame.insetBy(dx: 6, dy: 3)
            VirtualPanelDrawing.drawLabel(
                candidates[chip.index],
                in: textRect,
                size: max(10, min(textRect.height * 0.55, textRect.width / 6)),
                weight: .medium
            )
            // The digit that would commit this candidate through the IME.
            let badge = CGRect(
                x: chip.frame.maxX - 13,
                y: chip.frame.minY + 2,
                width: 11,
                height: 11
            )
            VirtualPanelDrawing.drawLabel("\(chip.index + 1)", in: badge, size: 8)
        }
    }

    private func drawKeys(in layout: VirtualKeyboardLayout) {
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
            drawKeyCell(label: label, frame: frame, fill: fill, secondary: layout.isSecondary(key))
        }
    }

    private func drawPopup(_ popup: VirtualKeyPopup) {
        let strip = popup.stripFrame.insetBy(dx: -6, dy: -5)
        NSColor.virtualPanelBackground.setFill()
        NSBezierPath(roundedRect: strip, xRadius: 12, yRadius: 12).fill()
        NSColor.virtualPanelBorder.setStroke()
        let border = NSBezierPath(roundedRect: strip, xRadius: 12, yRadius: 12)
        border.lineWidth = 1
        border.stroke()
        for chip in popup.chips {
            let fill: NSColor
            if chip.isBaseKey {
                fill = .virtualKeyPressedFill
            } else if popupHighlighted == chip.character {
                fill = NSColor.controlAccentColor.withAlphaComponent(0.55)
            } else {
                fill = .virtualKeyFill
            }
            drawKeyCell(
                label: String(chip.character),
                frame: chip.frame,
                fill: fill,
                secondary: false
            )
        }
    }

    private func drawKeyCell(label: String, frame: CGRect, fill: NSColor, secondary: Bool) {
        fill.setFill()
        let cornerRadius = min(5, frame.height * 0.12)
        NSBezierPath(roundedRect: frame, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        let byHeight = min(frame.height * 0.42, 18)
        let characterCount = max(1, CGFloat(label.count))
        let byWidth = max(1, frame.width - 6) / max(1, characterCount * 0.68)
        let size = secondary ? max(8, min(byHeight, byWidth, 13)) : max(9, min(byHeight, byWidth))
        VirtualPanelDrawing.drawLabel(label, in: frame, size: size, weight: secondary ? .medium : .regular)
    }

    // MARK: - Mouse chrome

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(layout.dragHandleRect, cursor: .openHand)
        addCursorRect(layout.hideButtonRect, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        mouseInteraction = nil
        isHideButtonPressed = false
        if layout.hideButtonRect.contains(point) {
            mouseInteraction = .hiding
            isHideButtonPressed = true
        } else if let chip = layout.candidateChip(at: point, candidates: candidates) {
            // A chip shadows the drag strip while composing; a mouse click on
            // it selects the candidate instead of moving the keyboard.
            onSelectCandidate(chip)
        } else if layout.dragHandleRect.contains(point) {
            mouseInteraction = .dragging(lastScreenLocation: NSEvent.mouseLocation)
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        switch mouseInteraction {
        case .dragging(let previous):
            let current = NSEvent.mouseLocation
            mouseInteraction = .dragging(lastScreenLocation: current)
            // AppKit screen coordinates grow upwards; panel frames use Quartz
            // coordinates (y down). Global locations remain stable while the
            // window itself moves, unlike `event.locationInWindow`.
            let delta = CGSize(width: current.x - previous.x, height: previous.y - current.y)
            if delta != .zero { onDrag(delta) }
            NSCursor.closedHand.set()
        case .hiding:
            isHideButtonPressed = layout.hideButtonRect.contains(convert(event.locationInWindow, from: nil))
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseInteraction = nil }
        switch mouseInteraction {
        case .dragging:
            onDragEnd()
            NSCursor.openHand.set()
        case .hiding:
            let shouldHide = isHideButtonPressed
                && layout.hideButtonRect.contains(convert(event.locationInWindow, from: nil))
            isHideButtonPressed = false
            if shouldHide { onHide() }
        case .none:
            break
        }
    }

    private func drawHideButton(in rect: CGRect) {
        (isHideButtonPressed ? NSColor.virtualButtonPressedFill : NSColor.virtualButtonFill).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        VirtualPanelDrawing.drawLabel("×", in: rect, size: max(10, rect.height * 0.85), weight: .medium)
    }
}
