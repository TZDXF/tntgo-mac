import CoreGraphics

/// Frame recovery for the floating touch origin. Frames are in Quartz global
/// display coordinates (y grows downwards), the space the touch mapper uses.
public enum VirtualPanelResize {
    /// Repositions a stray origin back into `visibleBounds` — the recovery path
    /// for a frame saved on a display that has since shrunk, rotated or
    /// disappeared. The origin is clamped to a `margin` inset from the left and
    /// top edges and kept fully inside the right and bottom edges, so it stays
    /// reachable.
    ///
    /// Returns `nil` when the origin already fits, so callers can keep the
    /// stored frame untouched instead of re-writing it on every refresh.
    /// A frame larger than the display is pinned to the inset origin.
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
}
