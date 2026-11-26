import CoreGraphics
import Foundation

/// Regions of the on-screen virtual trackpad. Rectangles and points use the
/// view's flipped local coordinates, which match Quartz orientation (y down).
public enum VirtualPanelZone: Equatable, Sendable {
    case handle
    case move
    case leftButton
    case rightButton
    case resizeLeft
    case resizeRight
    case resizeBottom
    case none
}

public enum VirtualPointerButton: Equatable, Sendable {
    case left
    case right
}

public enum VirtualPointerAction: Equatable, Sendable {
    case movePointer(delta: CGPoint)
    case button(VirtualPointerButton, down: Bool)
}

/// Geometry for the virtual trackpad: a drag handle on top, a pointer surface
/// in the middle, a left/right button row at the bottom, and resize grips on
/// the left, right and bottom edges only.
///
/// The default is 2.25× the area of the previous 320×240 panel, because the
/// pointer surface is the part a finger actually aims at. The left/right
/// resize grips are invisible but still resize: only the bottom strip is
/// drawn as a resize hint.
public struct VirtualTrackpadLayout: Equatable, Sendable {
    public static let minimumSize = CGSize(width: 288, height: 216)
    public static let defaultSize = CGSize(width: 480, height: 360)
    public static let handleHeight: CGFloat = 26
    public static let buttonRowHeight: CGFloat = 52
    public static let resizeGrip: CGFloat = 10

    public let bounds: CGRect

    public init(bounds: CGRect) {
        self.bounds = bounds
    }

    public var handleRect: CGRect {
        let height = min(Self.handleHeight, bounds.height * 0.24)
        return CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height)
    }

    /// Drag handle drawn inside the handle strip, inset from the window edges.
    public var handleIndicatorRect: CGRect {
        let handle = handleRect
        let height = min(6, handle.height * 0.28)
        let width = handle.width * 0.6
        return CGRect(
            x: handle.midX - width / 2,
            y: handle.midY - height / 2,
            width: width,
            height: height
        )
    }

    /// Button row sits above the bottom resize grip so the two never overlap.
    public var buttonRowRect: CGRect {
        let height = min(Self.buttonRowHeight, max(0, bounds.height * 0.32))
        let maxY = bounds.maxY - min(Self.resizeGrip, bounds.height * 0.08)
        return CGRect(x: bounds.minX, y: maxY - height, width: bounds.width, height: height)
    }

    public var leftButtonRect: CGRect {
        buttonRect(half: 0)
    }

    public var rightButtonRect: CGRect {
        buttonRect(half: 1)
    }

    public var moveRect: CGRect {
        let top = handleRect.maxY
        let bottom = buttonRowRect.minY
        return CGRect(x: bounds.minX, y: top, width: bounds.width, height: max(0, bottom - top))
    }

    public var bottomGripRect: CGRect {
        CGRect(
            x: bounds.minX,
            y: bounds.maxY - Self.resizeGrip,
            width: bounds.width,
            height: Self.resizeGrip
        )
    }

    /// Hit test in flipped local coordinates.
    public func zone(at point: CGPoint) -> VirtualPanelZone {
        guard bounds.contains(point) else { return .none }
        if handleRect.contains(point) { return .handle }
        if point.y >= bounds.maxY - Self.resizeGrip { return .resizeBottom }
        if point.x <= bounds.minX + Self.resizeGrip, point.y > handleRect.maxY { return .resizeLeft }
        if point.x >= bounds.maxX - Self.resizeGrip, point.y > handleRect.maxY { return .resizeRight }
        if leftButtonRect.contains(point) { return .leftButton }
        if rightButtonRect.contains(point) { return .rightButton }
        return .move
    }

    private func buttonRect(half: Int) -> CGRect {
        let row = buttonRowRect
        let inset = min(Self.resizeGrip, row.width / 4)
        let spacing: CGFloat = 8
        let width = max(0, (row.width - inset * 2 - spacing) / 2)
        let x = row.minX + inset + (width + spacing) * CGFloat(half)
        return CGRect(x: x, y: row.minY, width: width, height: row.height)
    }
}

/// Single-contact state machine for the pointer surface. The handle and resize
/// grips produce no pointer actions; the owning view moves or resizes the
/// panel for those zones.
public struct VirtualTrackpadEngine: Sendable {
    private var zone: VirtualPanelZone = .none
    private var lastPoint: CGPoint = .zero

    public init() {}

    public var activeZone: VirtualPanelZone { zone }

    public mutating func begin(zone: VirtualPanelZone, at point: CGPoint) -> [VirtualPointerAction] {
        self.zone = zone
        lastPoint = point
        switch zone {
        case .leftButton: return [.button(.left, down: true)]
        case .rightButton: return [.button(.right, down: true)]
        default: return []
        }
    }

    public mutating func move(to point: CGPoint) -> [VirtualPointerAction] {
        let delta = CGPoint(x: point.x - lastPoint.x, y: point.y - lastPoint.y)
        lastPoint = point
        switch zone {
        case .move, .leftButton, .rightButton:
            // Pressing a button zone keeps the pointer draggable while held,
            // matching a physical trackpad's press-and-drag.
            return delta == .zero ? [] : [.movePointer(delta: delta)]
        case .handle, .resizeLeft, .resizeRight, .resizeBottom, .none:
            return []
        }
    }

    public mutating func end() -> [VirtualPointerAction] {
        let ended = zone
        zone = .none
        switch ended {
        case .leftButton: return [.button(.left, down: false)]
        case .rightButton: return [.button(.right, down: false)]
        default: return []
        }
    }

    public mutating func reset() {
        self = Self()
    }
}
