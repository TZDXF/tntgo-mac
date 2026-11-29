import CoreGraphics

/// Frame math for the floating virtual panels. Frames are in Quartz global
/// display coordinates (y grows downwards), the space the touch mapper uses.
public enum VirtualPanelResize {
    /// Resizes a free-form panel from one edge, leaving the opposite edge fixed.
    /// Only left, right and bottom are offered: the top strip is the drag
    /// handle and must never also act as a resize grip.
    public static func fromEdge(
        frame: CGRect,
        edge: VirtualPanelEdge,
        delta: CGSize,
        minimumSize: CGSize
    ) -> CGRect {
        var frame = frame
        switch edge {
        case .left:
            // Dragging right (positive dx) shrinks the panel from the right edge.
            let width = max(minimumSize.width, frame.width - delta.width)
            frame.origin.x = frame.maxX - width
            frame.size.width = width
        case .right:
            frame.size.width = max(minimumSize.width, frame.width + delta.width)
        case .bottom:
            // Top edge stays put, the panel grows downwards.
            frame.size.height = max(minimumSize.height, frame.height + delta.height)
        }
        return frame
    }

    /// Resizes proportionally from the bottom edge: the top-left corner stays
    /// fixed, height follows the drag, and the width is derived from the aspect
    /// ratio so the key grid never distorts.
    public static func proportionalFromBottom(
        frame: CGRect,
        deltaHeight: CGFloat,
        aspectRatio: CGFloat,
        minimumHeight: CGFloat
    ) -> CGRect {
        let height = max(minimumHeight, frame.height + deltaHeight)
        return CGRect(x: frame.minX, y: frame.minY, width: height * aspectRatio, height: height)
    }

    /// Same resize, clamped so the panel stays inside `visibleBounds` — with the
    /// **width winning over the height floor**, the same invariant the auto-placement
    /// final guard follows (`AutoKeyboardPlacement.fittedToDisplay`).
    ///
    /// The order matters: clamping the bottom edge first and applying the floor
    /// afterwards cancels any width cap, because the floor lifts the height back
    /// up and the width follows it. On a display narrower than
    /// `minimumHeight * aspectRatio` that puts the right edge off-screen (a 320 pt
    /// wide display ends at 368 pt). The width cap is therefore applied last and
    /// may leave the panel shorter than `minimumHeight`: a small keyboard is usable,
    /// one hanging off the display is not.
    public static func proportionalFromBottomClamped(
        frame: CGRect,
        deltaHeight: CGFloat,
        aspectRatio: CGFloat,
        minimumHeight: CGFloat,
        visibleBounds: CGRect
    ) -> CGRect {
        let resized = proportionalFromBottom(
            frame: frame,
            deltaHeight: deltaHeight,
            aspectRatio: aspectRatio,
            minimumHeight: minimumHeight
        )
        var height = resized.height
        guard !visibleBounds.isNull, !visibleBounds.isEmpty else { return resized }
        // Bottom edge first: the top edge is pinned, so the room below is what is left.
        if resized.maxY > visibleBounds.maxY {
            height = min(height, visibleBounds.maxY - resized.minY)
        }
        // Then the width, which has the last word (see the note above).
        if aspectRatio > 0 {
            height = min(height, max(0, visibleBounds.maxX - resized.minX) / aspectRatio)
        }
        height = max(0, height)
        return CGRect(x: resized.minX, y: resized.minY, width: height * aspectRatio, height: height)
    }

    /// Grows a restored frame up to `minimumSize` without moving its origin.
    /// Used when a persisted frame was saved by an older version whose minimum
    /// was smaller, so the panel never comes back below the current minimum.
    public static func clampedToMinimum(frame: CGRect, minimumSize: CGSize) -> CGRect {
        CGRect(
            x: frame.minX,
            y: frame.minY,
            width: max(minimumSize.width, frame.width),
            height: max(minimumSize.height, frame.height)
        )
    }

    /// Restores a persisted frame safely: grows it to the current minimum (a
    /// frame saved while the panel was allowed to shrink is smaller than the
    /// manual minimum), then keeps the whole panel inside `visibleBounds`.
    ///
    /// Growing only the height while keeping the origin would push the bottom
    /// edge off-screen — on a 1080×720 display an auto-shrunk frame stored at
    /// y=490 becomes 520×260 and ends at 750. Clamping the origin afterwards is
    /// what keeps the bottom row reachable.
    public static func sanitizedForRestore(
        frame: CGRect,
        minimumSize: CGSize,
        visibleBounds: CGRect
    ) -> CGRect {
        var frame = clampedToMinimum(frame: frame, minimumSize: minimumSize)
        guard !visibleBounds.isNull, !visibleBounds.isEmpty else { return frame }
        // Wider/taller than the display: pin to the display's origin, matching
        // how a drag pins an oversized panel.
        let maxX = max(visibleBounds.minX, visibleBounds.maxX - frame.width)
        let maxY = max(visibleBounds.minY, visibleBounds.maxY - frame.height)
        frame.origin.x = min(max(frame.origin.x, visibleBounds.minX), maxX)
        frame.origin.y = min(max(frame.origin.y, visibleBounds.minY), maxY)
        return frame
    }

    /// Repositions a stray panel back into `visibleBounds` — the recovery path
    /// for a frame saved on a display that has since shrunk, rotated or
    /// disappeared. The origin is clamped to a `margin` inset from the left and
    /// top edges and kept fully inside the right and bottom edges, so every key
    /// and the drag handle stay reachable (the same containment invariant
    /// `sanitizedForRestore` and `dragged` enforce).
    ///
    /// Returns `nil` when the panel already fits, so callers can keep the
    /// stored frame untouched instead of re-writing it on every refresh.
    /// A panel larger than the display is pinned to the inset origin.
    public static func clampedToVisible(
        frame: CGRect,
        visibleBounds: CGRect,
        margin: CGFloat = 16
    ) -> CGRect? {
        guard !visibleBounds.isNull, !visibleBounds.isEmpty else { return nil }
        let fits = frame.minX >= visibleBounds.minX
            && frame.maxX <= visibleBounds.maxX
            && frame.minY >= visibleBounds.minY
            && frame.maxY <= visibleBounds.maxY
        guard !fits else { return nil }
        let x = min(
            max(frame.minX, visibleBounds.minX + margin),
            max(visibleBounds.minX + margin, visibleBounds.maxX - frame.width - margin)
        )
        let y = min(
            max(frame.minY, visibleBounds.minY + margin),
            max(visibleBounds.minY + margin, visibleBounds.maxY - frame.height)
        )
        return CGRect(origin: CGPoint(x: x, y: y), size: frame.size)
    }

    /// Moves the panel by a drag delta. The panel is kept fully inside
    /// `visibleBounds` so its drag handle can always be grabbed again; a panel
    /// larger than the display is pinned to the visible origin instead.
    public static func dragged(
        frame: CGRect,
        delta: CGSize,
        handleHeight: CGFloat,
        visibleBounds: CGRect
    ) -> CGRect {
        var frame = frame
        frame.origin.x += delta.width
        frame.origin.y += delta.height
        guard !visibleBounds.isNull, !visibleBounds.isEmpty else { return frame }
        let maxX = max(visibleBounds.minX, visibleBounds.maxX - frame.width)
        frame.origin.x = min(max(frame.origin.x, visibleBounds.minX), maxX)
        let maxY = max(visibleBounds.minY, visibleBounds.maxY - max(frame.height, handleHeight))
        frame.origin.y = min(max(frame.origin.y, visibleBounds.minY), maxY)
        return frame
    }
}

public enum VirtualPanelEdge: Equatable, Sendable {
    case left
    case right
    case bottom
}

/// Delta for a chrome drag/resize, computed from the contact's movement **on the
/// screen** rather than inside the panel window.
///
/// The distinction matters: dragging the handle moves the window itself, so a
/// delta re-based against the window's local coordinates every step is measured
/// against an origin that just moved, and the panel travels at half speed —
/// one step moving, the next not, because the second step's local position
/// equals the first step's (the window caught up). The finger's global movement
/// is the only reference that is not being moved by the gesture.
///
/// The pointer surface is different: `trackpadEngine.move(to:)` wants the contact
/// in the panel's local space, and the window does not move while the finger
/// slides on it, so that path keeps using local points.
public enum VirtualPanelDragDelta {
    /// Movement of one contact between two global positions. Push the same
    /// sequence through `dragged` / `proportionalFromBottomClamped` and the panel
    /// follows the finger one-to-one, including in the clamped direction.
    public static func between(_ previous: CGPoint, _ current: CGPoint) -> CGSize {
        CGSize(width: current.x - previous.x, height: current.y - previous.y)
    }

    /// Total movement of a global path, for callers that keep the whole stroke
    /// (tests and probes assert the panel's total against this).
    public static func total(of points: [CGPoint]) -> CGSize {
        guard let first = points.first, let last = points.last else { return .zero }
        return between(first, last)
    }
}
