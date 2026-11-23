import CoreGraphics
import Foundation

/// Geometry shared by the accessibility hit tester and its unit tests.
/// Points and rectangles use Quartz's top-left global display coordinates.
public enum TouchHitTesting {
    public static let defaultHitSlop: Double = 12
    public static let windowResizeBorder: Double = 10
    public static let windowTitleBarHeight: Double = 28

    /// Returns the closest usable point when a touch falls just outside a control.
    /// A touch already inside the control is left unchanged.
    public static func snappedPoint(
        _ point: InputPoint,
        to frame: CGRect,
        hitSlop: Double = defaultHitSlop
    ) -> InputPoint? {
        guard !frame.isNull, !frame.isEmpty,
              frame.insetBy(dx: -hitSlop, dy: -hitSlop).contains(point.cgPoint) else { return nil }
        let insetX = min(1, frame.width / 4)
        let insetY = min(1, frame.height / 4)
        let usable = frame.insetBy(dx: insetX, dy: insetY)
        return InputPoint(
            x: min(max(point.x, usable.minX), usable.maxX),
            y: min(max(point.y, usable.minY), usable.maxY)
        )
    }

    /// Snaps title-bar and edge touches to locations AppKit already treats as
    /// window drags/resizes. Content in the middle of a window is not affected.
    public static func windowManipulationPoint(
        _ point: InputPoint,
        frame: CGRect,
        hitSlop: Double = defaultHitSlop,
        resizeBorder: Double = windowResizeBorder,
        titleBarHeight: Double = windowTitleBarHeight
    ) -> InputPoint? {
        guard let nearest = snappedPoint(point, to: frame, hitSlop: hitSlop) else { return nil }
        let distances = [
            (edge: Edge.left, value: abs(nearest.x - frame.minX)),
            (edge: .right, value: abs(frame.maxX - nearest.x)),
            (edge: .top, value: abs(nearest.y - frame.minY)),
            (edge: .bottom, value: abs(frame.maxY - nearest.y)),
        ]
        if let closest = distances.min(by: { $0.value < $1.value }), closest.value <= resizeBorder {
            let inset: Double = 1
            switch closest.edge {
            case .left: return InputPoint(x: frame.minX + inset, y: nearest.y)
            case .right: return InputPoint(x: frame.maxX - inset, y: nearest.y)
            case .top: return InputPoint(x: nearest.x, y: frame.minY + inset)
            case .bottom: return InputPoint(x: nearest.x, y: frame.maxY - inset)
            }
        }
        if nearest.y <= frame.minY + titleBarHeight {
            return nearest
        }
        return nil
    }

    private enum Edge {
        case left, right, top, bottom
    }
}

private extension InputPoint {
    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}
