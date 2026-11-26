import CoreGraphics

/// Pure placement solver for the auto-shown keyboard: given the focused text
/// field's frame and the keyboard's size, decide where the keyboard goes.
///
/// Rules, in order:
/// 1. prefer directly *below* the field, horizontally centred on it;
/// 2. if the below slot cannot hold the full keyboard, use *above*;
/// 3. if neither side can hold the full keyboard, **shrink the height** (the
///    width follows the fixed aspect ratio, so keys stay square) until it fits
///    beside the field without covering it — never below `minimumHeight`;
/// 4. only if even the minimum height cannot fit (a field filling the display)
///    is the overlap accepted, and `overlapsField` records it so the UI can
///    explain why the caret is covered instead of hiding it silently.
///
/// All frames are Quartz global coordinates (y down), the space the touch
/// mapper and `CGEvent.location` use.
public struct AutoKeyboardPlacement: Equatable, Sendable {
    /// Clearance kept between the field and the keyboard.
    public static let gap: CGFloat = 10
    /// Clearance kept between the keyboard and the display edge.
    public static let margin: CGFloat = 8
    /// Hard floor for the shrink step, independent of the panel's manual
    /// minimum (`VirtualKeyboardLayout.minimumHeight`). Covering the caret is
    /// worse than a small keyboard, and on a 1080×720 screen a 260 pt panel does
    /// not fit beside a centred 180 pt field at all.
    ///
    /// The trade-off is deliberate and measured (see README): at 180 pt the
    /// panel is 360×180 and the narrowest key is ≈21.7 × 24.4 pt, below Apple's
    /// 44 pt guidance and even below the 30 pt floor used elsewhere in this
    /// project. Raising the floor to ≈240 pt (keys ≈30 pt) would put the panel
    /// back into overlap for fields taller than ~240 pt, reintroducing the bug
    /// this shrink step exists to fix — so the floor stays at 180 and the
    /// limitation is documented instead of hidden.
    public static let shrinkFloorHeight: CGFloat = 180

    public enum Side: Equatable, Sendable {
        case below
        case above
    }

    public let frame: CGRect
    public let side: Side
    public let displayBounds: CGRect
    /// The keyboard had to be made shorter than requested to stay clear of the
    /// focused field.
    public let isShrunk: Bool
    /// Even at `minimumHeight` no side had room, so the keyboard covers part of
    /// the field.
    public let overlapsField: Bool

    public init(
        frame: CGRect,
        side: Side,
        displayBounds: CGRect,
        isShrunk: Bool = false,
        overlapsField: Bool = false
    ) {
        self.frame = frame
        self.side = side
        self.displayBounds = displayBounds
        self.isShrunk = isShrunk
        self.overlapsField = overlapsField
    }

    /// Solves the placement. `fieldFrame` is the focused input's frame; pass
    /// `nil` when only the display is known, and the keyboard goes to the
    /// bottom of that display.
    public static func solve(
        fieldFrame: CGRect?,
        keyboardSize: CGSize,
        displayBounds: CGRect,
        minimumHeight: CGFloat = VirtualKeyboardLayout.minimumHeight,
        gap: CGFloat = AutoKeyboardPlacement.gap,
        margin: CGFloat = AutoKeyboardPlacement.margin
    ) -> AutoKeyboardPlacement {
        let aspect = keyboardSize.height > 0 ? keyboardSize.width / keyboardSize.height : 0

        guard !displayBounds.isNull, !displayBounds.isEmpty else {
            return AutoKeyboardPlacement(
                frame: CGRect(origin: .zero, size: keyboardSize),
                side: .below,
                displayBounds: displayBounds
            )
        }

        let usable = displayBounds.insetBy(dx: margin, dy: margin)
        let fullHeight = min(keyboardSize.height, max(0, usable.height))
        // The shrink step may go below the panel's own manual minimum, down to
        // `shrinkFloorHeight`, because a keyboard that covers the caret helps
        // nobody. It may never exceed the full height.
        let floor = min(max(min(minimumHeight, shrinkFloorHeight), 0), fullHeight)

        // Only the field's frame is needed; everything else follows from it.
        guard let fieldFrame, fieldFrame.width > 0, fieldFrame.height > 0 else {
            let width = min(keyboardSize.width, max(0, usable.width))
            return AutoKeyboardPlacement(
                frame: CGRect(
                    x: min(max(usable.midX - width / 2, usable.minX), max(usable.minX, usable.maxX - width)),
                    y: max(usable.minY, usable.maxY - fullHeight),
                    width: width,
                    height: fullHeight
                ),
                side: .below,
                displayBounds: displayBounds
            )
        }

        /// Builds the frame for one side at a given height.
        func layout(side: Side, height: CGFloat) -> CGRect {
            let width = aspect > 0
                ? min(height * aspect, usable.width)
                : min(keyboardSize.width, usable.width)
            let x = min(
                max(fieldFrame.midX - width / 2, usable.minX),
                max(usable.minX, usable.maxX - width)
            )
            let proposedY = side == .below
                ? fieldFrame.maxY + gap
                : fieldFrame.minY - gap - height
            let y = min(max(proposedY, usable.minY), max(usable.minY, usable.maxY - height))
            return CGRect(x: x, y: y, width: width, height: height)
        }

        /// Vertical room on a side for a keyboard of the given height.
        func room(_ side: Side, _ height: CGFloat) -> CGFloat {
            side == .below
                ? usable.maxY - (fieldFrame.maxY + gap)
                : (fieldFrame.minY - gap) - usable.minY
        }

        for side in [Side.below, .above] {
            guard room(side, fullHeight) >= fullHeight else { continue }
            let frame = layout(side: side, height: fullHeight)
            if !frame.intersects(fieldFrame), usable.contains(frame) {
                return AutoKeyboardPlacement(frame: frame, side: side, displayBounds: displayBounds)
            }
        }

        // Shrink: the roomier side first, then the other. Available room caps
        // the height; `floor` is the floor, and a fit at either the
        // capped or the minimum height is accepted.
        let roomier: Side = room(.below, fullHeight) >= room(.above, fullHeight) ? .below : .above
        for side in [roomier, roomier == .below ? Side.above : .below] {
            let available = room(side, fullHeight)
            guard available >= floor else { continue }
            let capped = min(fullHeight, available)
            var heights = [capped]
            if floor < capped { heights.append(floor) }
            for height in heights where height >= floor {
                let frame = layout(side: side, height: height)
                if !frame.intersects(fieldFrame), usable.contains(frame) {
                    return AutoKeyboardPlacement(
                        frame: frame,
                        side: side,
                        displayBounds: displayBounds,
                        isShrunk: height < fullHeight
                    )
                }
            }
        }

        // Truly no room: the minimum keyboard on the roomier side, overlap
        // recorded rather than hidden.
        let fallback = layout(side: roomier, height: floor)
        return AutoKeyboardPlacement(
            frame: fallback,
            side: roomier,
            displayBounds: displayBounds,
            isShrunk: floor < fullHeight,
            overlapsField: fallback.intersects(fieldFrame)
        )
    }

    /// Final width guard between the solver and the window: the panel keeps its
    /// fixed aspect ratio, so the height decides the width, and a display too
    /// narrow for even `shrinkFloorHeight` would push the right edge off-screen.
    ///
    /// **Width wins over the floor.** The order is deliberate: cap the height by
    /// the room actually left *before* raising it to the floor. Raising first and
    /// capping after cancels the cap — the floor lifts the height back to 180, the
    /// width follows to 360, and a 320 or 360 pt wide display overflows by 48 / 8
    /// pt. With width first the panel may be shorter than the floor, which is the
    /// lesser evil: a small keyboard is usable, one hanging off the display loses
    /// its right-hand column entirely.
    ///
    /// Never taller than the solver asked, never below the floor unless the width
    /// leaves no choice, never negative. A null/empty `bounds` (display unknown)
    /// keeps the old behaviour: floor the height, derive the width from it.
    public static func fittedToDisplay(
        frame: CGRect,
        aspectRatio: CGFloat,
        bounds: CGRect,
        floorHeight: CGFloat = shrinkFloorHeight
    ) -> CGRect {
        let hasBounds = !bounds.isNull && !bounds.isEmpty
        let availableWidth = hasBounds ? max(0, bounds.maxX - frame.minX) : .infinity
        let allowedHeight = aspectRatio > 0 ? availableWidth / aspectRatio : frame.height
        // `wanted` is what the height would be if the width were not binding; the
        // width cap is applied to it last (and wins) — see the note above.
        let wanted = max(floorHeight, frame.height)
        let height = max(0, min(wanted, allowedHeight))
        return CGRect(
            x: frame.minX,
            y: frame.minY,
            width: height * aspectRatio,
            height: height
        )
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
