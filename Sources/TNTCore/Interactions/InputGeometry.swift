import CoreGraphics
import Foundation

public struct InputPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(_ point: CGPoint) {
        self.init(x: point.x, y: point.y)
    }

    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }

    public static let zero = Self(x: 0, y: 0)

    public static func +(lhs: Self, rhs: Self) -> Self {
        Self(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func -(lhs: Self, rhs: Self) -> Self {
        Self(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public var length: Double { hypot(x, y) }
}

public enum GesturePhase: Equatable, Sendable {
    case began
    case changed
    case ended
}

public enum SwipeDirection: Equatable, Sendable {
    case left
    case right
    case up
    case down

    public static func from(_ delta: InputPoint, threshold: Double) -> Self? {
        if abs(delta.x) > abs(delta.y), abs(delta.x) >= threshold {
            return delta.x > 0 ? .right : .left
        }
        if abs(delta.y) >= threshold {
            return delta.y > 0 ? .down : .up
        }
        return nil
    }
}

public enum SystemAction: Equatable, Sendable {
    case missionControl
    /// App Exposé（当前应用的所有窗口），macOS 默认快捷键 Ctrl+↓。
    case appExpose
    case showDesktop
    case switchApplication(SwipeDirection)
    case switchDesktop(SwipeDirection)
    /// 启动台。没有键盘快捷键，通过打开 Launchpad.app 触发。
    case launchpad
    case spotlight
    case notificationCenter
}

public enum ScrollDirectionResolver {
    public static func sign(naturalScroll: Bool, reversed: Bool) -> Double {
        naturalScroll != reversed ? 1 : -1
    }
}

func centroid(_ points: [InputPoint]) -> InputPoint {
    guard !points.isEmpty else { return .zero }
    let total = points.reduce(InputPoint.zero, +)
    return InputPoint(x: total.x / Double(points.count), y: total.y / Double(points.count))
}
