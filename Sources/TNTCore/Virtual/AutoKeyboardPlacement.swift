import CoreGraphics

/// Pure placement solver for the auto-shown keyboard: given the focused text
/// field's frame and the keyboard's size, decide where the keyboard goes.
///
/// Rules, in order:
/// 1. prefer directly *below* the field, horizontally centred on it;
/// 2. if the below slot does not fit inside the field's display, use *above*;
/// 3. if neither fits, take the side with more room and clamp into the display
///    anyway - the panel must never end up half off-screen;
/// 4. if the chosen side would cover the field, move to the free side.
///
/// All frames are Quartz global coordinates (y down), the space the touch
/// mapper and `CGEvent.location` use.
public struct AutoKeyboardPlacement: Equatable, Sendable {
    /// Clearance kept between the field and the keyboard.
    public static let gap: CGFloat = 10
    /// Clearance kept between the keyboard and the display edge.
    public static let margin: CGFloat = 8

    public enum Side: Equatable, Sendable {
        case below
        case above
    }

    public let frame: CGRect
    public let side: Side
    public let displayBounds: CGRect

    public init(frame: CGRect, side: Side, displayBounds: CGRect) {
        self.frame = frame
        self.side = side
        self.displayBounds = displayBounds
    }

    /// Solves the placement. `fieldFrame` is the focused input's frame; pass
    /// `nil` when only the display is known, and the keyboard goes to the
    /// bottom of that display.
    public static func solve(
        fieldFrame: CGRect?,
        keyboardSize: CGSize,
        displayBounds: CGRect,
        gap: CGFloat = AutoKeyboardPlacement.gap,
        margin: CGFloat = AutoKeyboardPlacement.margin
    ) -> AutoKeyboardPlacement {
        guard !displayBounds.isNull, !displayBounds.isEmpty else {
            return AutoKeyboardPlacement(
                frame: CGRect(origin: .zero, size: keyboardSize),
                side: .below,
                displayBounds: displayBounds
            )
        }

        let usable = displayBounds.insetBy(dx: margin, dy: margin)
        let width = min(keyboardSize.width, max(0, usable.width))
        let height = min(keyboardSize.height, max(0, usable.height))
        let maxY = max(usable.minY, usable.maxY - height)
        let maxX = max(usable.minX, usable.maxX - width)

        // No field frame: shelf position at the bottom of the display.
        guard let fieldFrame, fieldFrame.width > 0, fieldFrame.height > 0 else {
            return AutoKeyboardPlacement(
                frame: CGRect(x: usable.midX - width / 2, y: maxY, width: width, height: height),
                side: .below,
                displayBounds: displayBounds
            )
        }

        let belowY = fieldFrame.maxY + gap
        let aboveY = fieldFrame.minY - gap - height
        let fitsBelow = belowY + height <= usable.maxY
        let fitsAbove = aboveY >= usable.minY

        let side: Side
        if fitsBelow {
            side = .below
        } else if fitsAbove {
            side = .above
        } else {
            // Neither side fits: pick the roomier one, then clamp.
            side = (usable.maxY - fieldFrame.maxY) >= (fieldFrame.minY - usable.minY) ? .below : .above
        }

        let x = min(max(fieldFrame.midX - width / 2, usable.minX), maxX)
        let y = min(max(side == .below ? belowY : aboveY, usable.minY), maxY)
        let frame = CGRect(x: x, y: y, width: width, height: height)

        // A keyboard covering the field it serves is useless: switch sides if
        // the other side can hold it without overlapping.
        if frame.intersects(fieldFrame) {
            let otherY = min(max(side == .below ? aboveY : belowY, usable.minY), maxY)
            let other = CGRect(x: x, y: otherY, width: width, height: height)
            if !other.intersects(fieldFrame) {
                return AutoKeyboardPlacement(
                    frame: other,
                    side: side == .below ? .above : .below,
                    displayBounds: displayBounds
                )
            }
        }
        return AutoKeyboardPlacement(frame: frame, side: side, displayBounds: displayBounds)
    }

    /// Which display a frame belongs to: the one with the largest overlap, or
    /// `fallback` when the frame overlaps no display at all.
    public static func display(containing frame: CGRect, among displays: [CGRect], fallback: CGRect) -> CGRect {
        let best = displays.max { left, right in
            overlap(frame, left) < overlap(frame, right)
        }
        if let best, overlap(frame, best) > 0 { return best }
        return fallback
    }

    private static func overlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        return intersection.width * intersection.height
    }
}
