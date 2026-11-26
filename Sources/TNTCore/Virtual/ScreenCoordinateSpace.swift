import CoreGraphics

/// Quartz global display coordinates (used by `CGDisplayBounds`,
/// `CGEvent.location`, and the touch mapper) have their origin at the top-left
/// of the primary display with y growing downwards. AppKit window frames use
/// the bottom-left of the primary display with y growing upwards. Both spaces
/// share the same x origin, so the conversion is a mirror around the primary
/// display's height and is its own inverse.
public enum ScreenCoordinateSpace {
    public static func cocoaRect(fromQuartz rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func quartzRect(fromCocoa rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        // The transformation is an involution; keeping one implementation
        // prevents drift between the two directions.
        cocoaRect(fromQuartz: rect, primaryHeight: primaryHeight)
    }

    public static func cocoaPoint(fromQuartz point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    public static func quartzPoint(fromCocoa point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        cocoaPoint(fromQuartz: point, primaryHeight: primaryHeight)
    }
}
