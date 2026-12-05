import CoreGraphics

/// Where a floating panel goes when it has no stored frame. Frames are in
/// Quartz global display coordinates (y down), the space the touch mapper uses.
///
/// Keeping this in `TNTCore` lets the default placement be unit tested against
/// small displays, where the panel would otherwise hang off the screen.
public enum VirtualPanelPlacement {
    /// Gap kept between the panel and the display edge.
    public static let margin: CGFloat = 24
    public static let trackpadRightMargin: CGFloat = 48
    public static let trackpadBottomMargin: CGFloat = 88

    /// Shelf position for a panel: the touch origin hugs the bottom-right
    /// corner and the keyboard is centred horizontally. Both are shrunk, never
    /// moved outside the anchor, when the display is smaller than preferred.
    public static func defaultFrame(
        kind: VirtualPanelKind,
        anchor: CGRect,
        trackpadSize: CGSize = VirtualTrackpadLayout.defaultSize,
        keyboardSize: CGSize = SystemKeyboardMetrics.defaultSize,
        keyboardAspectRatio: CGFloat = SystemKeyboardMetrics.aspectRatio
    ) -> CGRect {
        switch kind {
        case .trackpad:
            let size = fitted(
                trackpadSize,
                in: anchor,
                minimum: VirtualTrackpadLayout.minimumSize,
                fixedAspect: nil
            )
            return CGRect(
                x: anchor.maxX - size.width - trackpadRightMargin,
                y: anchor.maxY - size.height - trackpadBottomMargin,
                width: size.width,
                height: size.height
            )
        case .keyboard:
            let size = fitted(
                keyboardSize,
                in: anchor,
                minimum: CGSize(
                    width: SystemKeyboardMetrics.minimumHeight * keyboardAspectRatio,
                    height: SystemKeyboardMetrics.minimumHeight
                ),
                fixedAspect: keyboardAspectRatio
            )
            return CGRect(
                x: anchor.midX - size.width / 2,
                y: anchor.maxY - size.height - margin,
                width: size.width,
                height: size.height
            )
        }
    }

    /// Largest size that fits inside the anchor with the margin on both sides,
    /// never below the panel's own minimum, and preserving the aspect ratio when
    /// one is given.
    public static func fitted(
        _ preferred: CGSize,
        in anchor: CGRect,
        minimum: CGSize,
        fixedAspect: CGFloat?
    ) -> CGSize {
        guard !anchor.isNull, !anchor.isEmpty else { return preferred }
        let availableWidth = max(minimum.width, anchor.width - margin * 2)
        let availableHeight = max(minimum.height, anchor.height - margin * 2)
        if let fixedAspect {
            let height = max(minimum.height, min(preferred.height, availableHeight, availableWidth / fixedAspect))
            return CGSize(width: height * fixedAspect, height: height)
        }
        return CGSize(
            width: max(minimum.width, min(preferred.width, availableWidth)),
            height: max(minimum.height, min(preferred.height, availableHeight))
        )
    }
}
