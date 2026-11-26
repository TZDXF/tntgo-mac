import AppKit

/// Shared drawing helpers for the floating panels. Both surfaces use flipped
/// local coordinates (y down) so Core layout math in `TNTCore` and AppKit
/// drawing agree without extra conversion.
extension NSColor {
    static let virtualPanelBackground = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.86)
    static let virtualPanelBorder = NSColor(white: 1, alpha: 0.16)
    static let virtualPanelHandle = NSColor(white: 1, alpha: 0.55)
    static let virtualKeyFill = NSColor(white: 1, alpha: 0.16)
    static let virtualKeyPressedFill = NSColor(white: 1, alpha: 0.38)
    static let virtualKeyModifierFill = NSColor(white: 1, alpha: 0.09)
    static let virtualKeyLabel = NSColor(white: 1, alpha: 0.92)
    static let virtualSurface = NSColor(white: 1, alpha: 0.07)
    static let virtualButtonFill = NSColor(white: 1, alpha: 0.14)
    static let virtualButtonPressedFill = NSColor(white: 1, alpha: 0.32)
    static let virtualButtonSecondaryFill = NSColor(srgbRed: 0.42, green: 0.55, blue: 0.95, alpha: 0.22)
    static let virtualButtonSecondaryPressedFill = NSColor(srgbRed: 0.45, green: 0.60, blue: 1.0, alpha: 0.5)
    static let virtualButtonLabel = NSColor(white: 1, alpha: 0.9)
}

enum VirtualPanelDrawing {
    static let cornerRadius: CGFloat = 14

    static func fillPanel(in bounds: CGRect) {
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: cornerRadius,
            yRadius: cornerRadius
        )
        NSColor.virtualPanelBackground.setFill()
        path.fill()
        NSColor.virtualPanelBorder.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    /// The small white strip used to drag the panel.
    static func drawHandle(_ rect: CGRect) {
        NSColor.virtualPanelHandle.setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
    }

    static func drawLabel(_ text: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight = .regular) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor.virtualKeyLabel,
            .paragraphStyle: paragraph,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let height = attributed.size().height
        let target = CGRect(
            x: rect.minX,
            y: rect.midY - height / 2,
            width: rect.width,
            height: height
        )
        attributed.draw(in: target)
    }
}
